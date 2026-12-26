import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import VolaireAX

/// The regular app the user was in before Volaire. Background helpers and
/// Volaire itself never replace it.
struct RecentApp {
    private(set) var choice: AppChoice?

    mutating func activated(_ pid: Int32, among running: [AppChoice]) {
        if let app = running.first(where: { $0.id == pid }) { choice = app }
    }

    func current(among running: [AppChoice]) -> AppChoice? {
        choice.flatMap { running.contains($0) ? $0 : nil }
    }
}

/// Owns the quick panel and the workspace window. Only one is open at a time,
/// and leaving either one stops its work, so there is never a second writer.
/// The global summon stays in a busy workspace.
@MainActor @Observable
final class Desktop: NSObject, NSWindowDelegate {
    var goal = ""
    /// Permission to use ChatGPT for the next request only.
    var allowsHosted = false
    /// Whether the latest request was given that permission.
    private(set) var usedHosted = false
    private(set) var recent = RecentApp()
    private(set) var workspaceOpen = false
    private(set) var trusted = true
    private(set) var screenAllowed = false
    private(set) var requestedScreen = false
    /// Changes whenever the text field should take focus.
    private(set) var summons = 0
    let studio: Studio
    let session: DesktopSession
    let keys: HotKeys
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var workspace: NSWindow?

    init(studio: Studio = Studio(), keys: HotKeys = HotKeys()) {
        self.studio = studio
        self.keys = keys
        session = DesktopSession(studio: studio)
        super.init()
    }

    func start() {
        keys.pressed = { [weak self] key in
            switch key {
            case .summon: self?.summon()
            case .stop: self?.stop()
            }
        }
        keys.register()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.recent.activated(pid, among: WindowReader.applications()) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerKeys() }
        }
        summon()
    }

    func registerKeys() {
        keys.register()
        if !keys.ready(.stop) { session.stop() }
    }

    func captureFront() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        recent.activated(app.processIdentifier, among: WindowReader.applications())
    }

    func refreshAccess() {
        trusted = WindowReader.trusted
        let granted = CGPreflightScreenCaptureAccess()
        if granted && !screenAllowed { WindowDriver.prepareScreenReader() }
        screenAllowed = granted
    }

    func enableScreen() {
        defer { refreshAccess() }
        guard !CGPreflightScreenCaptureAccess() else { return }
        if !requestedScreen {
            requestedScreen = true
            _ = CGRequestScreenCaptureAccess()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Requests

    /// Work left over from the workspace must settle before a request starts.
    var workspaceSettling: Bool { !session.running && studio.locked }

    var canSubmit: Bool {
        keys.ready(.stop) && !workspaceOpen && !workspaceSettling
            && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func submit() -> Bool {
        guard canSubmit else { return false }
        let hosted = allowsHosted && studio.signedIn
        allowsHosted = false
        usedHosted = hosted
        refreshAccess()
        session.submit(goal.trimmingCharacters(in: .whitespacesAndNewlines),
                       front: recent.current(among: WindowReader.applications()), hosted: hosted, screen: screenAllowed)
        return true
    }

    func stop() {
        session.stop()
        if workspaceOpen { studio.stop() }
    }

    // MARK: Panel

    var panelVisible: Bool { panel?.isVisible == true }

    func summon() {
        captureFront()
        refreshAccess()
        // Closing a busy workspace would cancel its work and dismiss its sheets.
        if workspaceOpen, studio.locked || workspace?.attachedSheet != nil { return openWorkspace() }
        workspace?.close()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if NSApp.isHidden { NSApp.unhide(nil) }
        panel.place()
        // The cooperative activate() can be refused when another app is in front.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        summons += 1
    }

    /// Escape stops a running request first. The next press hides the panel.
    func escape() {
        if session.running { session.stop() } else { hidePanel() }
    }

    private func hidePanel() {
        session.leave()
        allowsHosted = false
        panel?.orderOut(nil)
        // Hiding returns the keyboard to the app the user came from.
        if NSApp.isActive { NSApp.hide(nil) }
    }

    private func makePanel() -> QuickPanel {
        let panel = QuickPanel(content: DesktopPanel(desktop: self) { [weak self] height in
            self?.panel?.fit(height: height)
        })
        panel.escape = { [weak self] in self?.escape() }
        panel.submit = { [weak self] in self?.submit() }
        panel.delegate = self
        return panel
    }

    // MARK: Workspace

    func openWorkspace() {
        if !workspaceOpen {
            session.leave()
            allowsHosted = false
            panel?.orderOut(nil)
            workspace = makeWorkspace()
            workspaceOpen = true
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        workspace?.makeKeyAndOrderFront(nil)
    }

    private func makeWorkspace() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.title = "Volaire"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        let content = NSHostingController(rootView: WorkspaceRoot(desktop: self))
        content.sizingOptions = [.minSize]
        window.contentViewController = content
        window.setContentSize(NSSize(width: 1090, height: 760))
        window.center()
        window.setFrameUsingName("VolaireWorkspace")
        window.setFrameAutosaveName("VolaireWorkspace")
        window.delegate = self
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return true }
        if session.running { session.stop() }
        hidePanel()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === workspace else { return }
        for sheet in window.sheets { window.endSheet(sheet) }
        workspace = nil
        workspaceOpen = false
        // A panel request that is still settling uses the same Studio.
        if !session.running { studio.stop() }
    }

    func quit() {
        session.stop()
        studio.stop()
    }
}

private struct WorkspaceRoot: View {
    let desktop: Desktop

    var body: some View {
        VStack(spacing: 0) {
            if desktop.session.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Stopping the last request…").foregroundStyle(.secondary)
                }.padding(8)
            }
            Home(studio: desktop.studio).disabled(desktop.session.running)
        }
        .frame(minWidth: 960, minHeight: 704)
    }
}

/// A floating window that stays in view while Volaire works in other apps.
final class QuickPanel: NSPanel {
    static let width: CGFloat = 600
    var escape: (() -> Void)?
    var submit: (() -> Void)?

    init(content: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        title = "Volaire"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    enum KeyAction { case escape, submit, consume, forward }

    static func action(code: Int, plain: Bool, repeating: Bool, composing: Bool, editing: Bool) -> KeyAction {
        guard plain, !composing else { return .forward }
        if code == kVK_Escape { return repeating ? .consume : .escape }
        if editing && [kVK_Return, kVK_ANSI_KeypadEnter].contains(code) {
            return repeating ? .consume : .submit
        }
        return .forward
    }

    /// A wrapping text field can interpret Return as a line break. Route
    /// only a plain Return in its editor, respecting input method composition.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let composing = (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            switch Self.action(code: Int(event.keyCode), plain: plain, repeating: event.isARepeat,
                               composing: composing, editing: (firstResponder as? NSTextView)?.isEditable == true) {
            case .escape: escape?(); return
            case .submit: submit?(); return
            case .consume: return
            case .forward: break
            }
        }
        super.sendEvent(event)
    }

    /// Opens on the screen with the pointer. Keeps a position the user chose there.
    func place() {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? .main,
              !placed || !screen.visibleFrame.intersects(frame) else { return }
        placed = true
        let area = screen.visibleFrame
        setFrameTopLeftPoint(NSPoint(x: area.midX - frame.width / 2, y: area.maxY - area.height * 0.18))
    }
    private var placed = false

    /// Grows downward so the text field stays under the user's eyes.
    func fit(height: CGFloat) {
        let height = height.rounded(.up)
        guard height > 0, height != frame.height else { return }
        var next = NSRect(x: frame.minX, y: frame.maxY - height, width: Self.width, height: height)
        if let area = screen?.visibleFrame, next.minY < area.minY { next.origin.y = min(area.minY, area.maxY - height) }
        setFrame(next, display: true)
    }
}
