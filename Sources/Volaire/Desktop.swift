import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import VolaireAX
import VolaireLive
import VolaireVoice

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
    private(set) var recent = RecentApp()
    private(set) var workspaceOpen = false
    private(set) var trusted = true
    private(set) var screenAllowed = false
    private(set) var requestedScreen = false
    /// Changes whenever the text field should take focus.
    private(set) var summons = 0
    /// Whether the panel has the keyboard.
    private(set) var writing = false
    let studio: Studio
    /// Works without ChatGPT, on this Mac only.
    let session: DesktopSession
    /// Works on the whole desktop with ChatGPT.
    let live: LiveSession
    let voice: Voice
    let keys: HotKeys
    @ObservationIgnored private let place: PanelPlace
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var workspace: NSWindow?

    init(studio: Studio = Studio(), keys: HotKeys = HotKeys(), voice: Voice = Voice(), mind: Mind? = nil) {
        self.studio = studio
        self.keys = keys
        self.voice = voice
        session = DesktopSession(studio: studio)
        let place = PanelPlace(), door = PanelDoor()
        self.place = place
        self.door = door
        live = LiveSession(studio: studio, world: PanelDesk(place: place) { door.panel?.ignoresMouseEvents = $0 }, place: place, mind: mind)
        super.init()
        live.confirming = { [weak self] on in
            guard let self else { return }
            keys.enableAllow(on)
            // A question can wait for hours. The microphone does not.
            if on { voice.rest(after: 60) } else if live.running { voice.stay() }
        }
        live.stepAside = { [weak self] in await self?.stepAside() }
        live.returned = { [weak self] words in
            guard let self else { return }
            // Whatever was typed meanwhile stays, after the words that came back.
            goal = goal.isEmpty ? words : words + " " + goal
        }
        live.missed = { [weak self] in self?.summon() }
        live.yesKey = { [weak self] in self?.keys.name(.allow) }
        live.hasCompany = { [weak self] in self?.voice.hasCompany == true }
        // Speech goes to the app underneath as well as to Volaire, so that is where the keyboard belongs.
        // Words out of a video must not take it away from someone who is about to type here.
        live.spoken = { [weak self] sure in
            guard let self, sure || !voice.hasCompany else { return }
            panel?.giveBackKeys()
        }
        live.changed = { [weak self] in self?.worked($0) }
        voice.heard = { [weak self] in self?.hear($0) }
        voice.left = { [weak self] in self?.keep($0) }
        voice.expect = { [weak self] in self?.live.expectWords() }
        voice.judge = { [weak self] in self?.live.isAimed($0, sound: $1, before: $2) ?? Task { nil } }
        studio.signedOut = { [weak self] in
            // Without an account there is nobody to listen for, and nothing that would show it.
            self?.voice.drop()
            self?.voice.close()
            self?.live.signedOut()
        }
        studio.failedToResume = { [weak self] in self?.hush() }
    }

    /// Without an account the panel shows no microphone, so none may be on.
    private func hush() { if !usesLive { voice.close() } }

    /// Lets the live session reach a panel that is made later.
    @MainActor private final class PanelDoor { weak var panel: QuickPanel? }
    @ObservationIgnored private let door: PanelDoor

    var usesLive: Bool { studio.signedIn || studio.resuming || live.running }
    var working: Bool { live.running || session.running }

    /// `older` copies of Volaire are quitting and may still be saving a renewed sign-in.
    func start(after older: [NSRunningApplication] = []) {
        keys.pressed = { [weak self] key in
            switch key {
            case .summon: self?.summon()
            case .stop: self?.stop()
            case .allow: self?.decide(true)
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
        studio.resume {
            let turns = Int((PlanConnection.longestSettle + 3) * 20)
            for _ in 0..<turns where older.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(50)) }
        }
        // Nobody asked for the microphone by starting the app.
#if TRIAL
        if !Trial.isQuiet { summon(listening: false) }
#else
        summon(listening: false)
#endif
        voice.warm()
#if TRIAL
        Trial.start(self)
#endif
    }

    func registerKeys() {
        keys.register()
        if !keys.ready(.stop) {
            live.stop()
            session.stop()
        }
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

    private var canWork: Bool { keys.ready(.stop) && !workspaceOpen && (usesLive ? trusted && screenAllowed : !workspaceSettling) }
    var canSubmit: Bool {
        canWork && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func submit() -> Bool {
        refreshAccess()
        guard canSubmit else { return false }
        if usesLive {
            let text = goal
            goal = ""
            // The app underneath gets the keyboard back before anything is typed into it.
            panel?.giveBackKeys()
            live.submit(text)
            return true
        }
        session.submit(goal.trimmingCharacters(in: .whitespacesAndNewlines),
                       front: recent.current(among: WindowReader.applications()), hosted: false, screen: screenAllowed)
        return true
    }

    // MARK: Voice

    private func hear(_ heard: Heard) {
        if heard == .began { refreshAccess() }
        guard usesLive, canWork else {
            // What cannot run now waits in the field.
            if case .ended(let words) = heard { keep(words.text) }
            return
        }
        live.hear(heard, began: voice.began)
    }

    /// Leaves words in the field, so the user can send them or go on writing.
    private func keep(_ words: String) { goal = goal.isEmpty ? words : goal + " " + words }

    private func worked(_ on: Bool) {
        if on { return voice.stay() }
        // The rest of a sentence must not start again what has just ended. Words said into a question may be its answer.
        if live.phase != .finished, live.phase != .asking { voice.drop() }
        voice.workEnded(asking: live.phase == .asking, led: live.meter.actions > 0)
        hush()
    }

    /// Someone who types does not want to be listened to at the same time.
    func typed() {
        guard writing, voice.isOpen, !goal.isEmpty else { return }
        voice.drop()
        voice.close()
        live.unhear()
    }

    /// Says yes or no to the step that waits. The app underneath gets the keyboard back first.
    func decide(_ yes: Bool, id: Int? = nil) {
        panel?.giveBackKeys()
        live.decide(yes, id: id)
    }

    /// Volaire can be the front app, such as right after launch. Keys would then go to it.
    private func stepAside() async {
        guard NSApplication.shared.isActive else { return }
        let app = recent.current(among: WindowReader.applications()).flatMap { NSRunningApplication(processIdentifier: $0.id) }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        guard let app else { return }
        NSApplication.shared.yieldActivation(to: app)
        app.activate()
        for _ in 0..<40 where NSApplication.shared.isActive { try? await Task.sleep(for: .milliseconds(25)) }
    }

    func stop() {
        // Also what is being said right now, even if nothing has come of it yet.
        voice.drop()
        live.stop()
        session.stop()
        if workspaceOpen { studio.stop() }
    }

    // MARK: Panel

    var panelVisible: Bool { panel?.isVisible == true }

    func summon() { summon(listening: true) }

    private func summon(listening: Bool) {
        captureFront()
        refreshAccess()
        live.prepare()
        // Closing a busy workspace would cancel its work and dismiss its sheets.
        if workspaceOpen, studio.locked || workspace?.attachedSheet != nil { return openWorkspace() }
        workspace?.close()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        panel.place()
        // The panel takes the keyboard without making Volaire the front app.
        panel.makeKeyAndOrderFront(nil)
        summons += 1
        if listening, usesLive { voice.summon() }
        // Corrections can come at any time, until the work ends.
        if case .confirming = live.phase { voice.rest(after: 60) } else if live.running { voice.stay() }
    }

    /// Escape stops a running request first. The next press hides the panel.
    func escape() {
        if working { stop() } else { hidePanel() }
    }

    private func hidePanel() {
        voice.drop()
        voice.close()
        live.leave()
        session.leave()
        panel?.orderOut(nil)
        // Hiding returns the keyboard to the app the user came from.
        if NSApp.isActive { NSApp.hide(nil) }
    }

    private func makePanel() -> QuickPanel {
        let panel = QuickPanel(content: PanelRoot(desktop: self) { [weak self] size in
            self?.panel?.fit(size)
        })
        door.panel = panel
        panel.keys = { [weak self] on in
            guard let self else { return }
            writing = on
            updatePlace()
            live.hold(on)
            // The user may come straight from System Settings.
            if on { refreshAccess() }
        }
        panel.busy = { [weak self] in self?.live.running == true }
        panel.escape = { [weak self] in self?.escape() }
        panel.submit = { [weak self] in self?.submit() }
        panel.delegate = self
        return panel
    }

    private func updatePlace() {
        guard let panel, panel.isVisible, let main = NSScreen.screens.first else { return place.update(frame: .null, key: false) }
        let frame = panel.frame
        place.update(frame: CGRect(x: frame.minX, y: main.frame.maxY - frame.maxY, width: frame.width, height: frame.height),
                     key: panel.isKeyWindow)
    }

    func windowDidMove(_ notification: Notification) { updatePlace() }
    func windowDidResize(_ notification: Notification) { updatePlace() }

    // MARK: Workspace

    func openWorkspace() {
        if !workspaceOpen {
            voice.drop()
            voice.close()
            live.leave()
            session.leave()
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
        if working { stop() }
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
        voice.close()
        live.leave()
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

/// Shows the live panel, or the local one until ChatGPT is connected.
private struct PanelRoot: View {
    let desktop: Desktop
    let resized: (CGSize) -> Void

    var body: some View {
        Group {
            if desktop.usesLive { LivePanel(desktop: desktop) } else { DesktopPanel(desktop: desktop) }
        }
        .background(GeometryReader { area in
            Color.clear
                .onAppear { resized(area.size) }
                .onChange(of: area.size) { _, size in resized(size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
        .tint(.indigo)
        // macOS asks its last question about the screen at the first picture. Better now than during a task.
        .onChange(of: desktop.studio.signedIn) { _, on in if on { desktop.live.prepare() } }
    }
}

/// Buttons in the panel work on the first click, even while another app has the keyboard.
private final class PanelContent<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// While Volaire works in another app, a click on a button must not take the keyboard from it.
    override var needsPanelToBecomeKey: Bool { (window as? QuickPanel)?.busy?() != true }
}

/// A floating window that stays in view while Volaire works in other apps.
final class QuickPanel: NSPanel {
    static let width: CGFloat = 600
    var escape: (() -> Void)?
    var submit: (() -> Void)?
    /// Called when the panel gets or loses the keyboard.
    var keys: ((Bool) -> Void)?
    /// Whether Volaire is working in another app right now.
    var busy: (() -> Bool)?
    private var refusesKeys = false

    init(content: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                   styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Volaire"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        level = .floating
        hidesOnDeactivate = false
        // “Hide Others” in another app must not hide that Volaire works or listens.
        canHide = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isRestorable = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = PanelContent(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentView = host
    }

    override var canBecomeKey: Bool { !refusesKeys }

    override func becomeKey() {
        super.becomeKey()
        keys?(true)
    }

    override func resignKey() {
        super.resignKey()
        keys?(false)
    }

    /// Hands the keyboard to the app underneath and stays in view.
    func giveBackKeys() {
        guard isKeyWindow else { return }
        let animation = animationBehavior
        animationBehavior = .none
        refusesKeys = true
        orderOut(nil)
        orderFrontRegardless()
        refusesKeys = false
        animationBehavior = animation
    }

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
        // Keys that Volaire pressed for another app never belong in its own panel.
        if [.keyDown, .keyUp].contains(event.type), let source = event.cgEvent, UserWatch.isOwn(source) { return }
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

    /// Grows downward and stays centered, so the text stays under the user's eyes.
    func fit(_ size: CGSize) {
        let (width, height) = (size.width.rounded(.up), size.height.rounded(.up))
        guard width > 0, height > 0, CGSize(width: width, height: height) != frame.size else { return }
        var next = NSRect(x: (frame.midX - width / 2).rounded(), y: frame.maxY - height, width: width, height: height)
        if let area = screen?.visibleFrame, next.minY < area.minY { next.origin.y = min(area.minY, area.maxY - height) }
        setFrame(next, display: true)
    }
}
