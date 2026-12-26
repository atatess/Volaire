// Standalone AppKit test fixture for controls that appear during a task. Not part of the Swift package.
//
//   swiftc -swift-version 6 -parse-as-library Tests/Fixtures/DiscoveryApp.swift -o <binary>
//   <binary> windowTitle firstLabel secondLabel targetLabel decoyLabel [variant]
//
// Turning on the first checkbox reveals an explanation and the decoy. Turning on the second
// reveals the target checkbox about 90 ms later. Reveals happen once and stay. Every control
// has a fixed slot, so nothing moves. "Writes N" counts every press and toggle.
//
//   duplicate    reveals two checkboxes with the target label
//   missing      never reveals a target
//   early        reveals the target after the first checkbox instead of the second
//   delayedTwin  adds a second checkbox with the target label 55 ms after the first one
//   revert       turns the first checkbox off again as it reveals the target, without a write
//   radio        the first control is a radio button that reveals a target radio button in another group
//   lateStatus   adds an unrelated static label 35 ms after the target
//   replaced     swaps the next control for an indistinguishable different object
//   context      changes a newly revealed popup selection during the final write
//   siblings     uses two mutually exclusive navigation choices in one radio group
//   unmarked     adds a "Send usage reports" checkbox, first in the tree; its toggle counts as a write
//   unmarkedLead like unmarked, but the first checkbox reveals the target and the second the decoy
//   tabView      an NSTabView with tabs first and second in place of the switches; the selected pane holds
//                an ordinary radio pair, target off and decoy on
//   windowTabs   adds a second native window tab titled with the target label, leaving the first selected

import AppKit

private enum Variant: String {
    case duplicate, missing, early, delayedTwin, revert, radio, lateStatus, replaced, context, siblings, unmarked, unmarkedLead, tabView, windowTabs
}

@main
struct DiscoveryApp {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let variant = arguments.count == 6 ? Variant(rawValue: arguments[5]) : nil
        guard arguments.count == 5 || variant != nil else {
            let usage = "usage: DiscoveryApp windowTitle firstLabel secondLabel targetLabel decoyLabel "
                + "[duplicate|missing|early|delayedTwin|revert|radio|lateStatus|replaced|context|siblings|unmarked|unmarkedLead"
                + "|tabView|windowTabs]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = variant == .windowTabs
        let delegate = DiscoveryAppDelegate(
            windowTitle: arguments[0],
            firstLabel: arguments[1],
            secondLabel: arguments[2],
            targetLabel: arguments[3],
            decoyLabel: arguments[4],
            variant: variant
        )
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class DiscoveryAppDelegate: NSObject, NSApplicationDelegate {
    private static let size = NSSize(width: 460, height: 340)

    private let windowTitle: String
    private let firstLabel: String
    private let secondLabel: String
    private let targetLabel: String
    private let decoyLabel: String
    private let variant: Variant?

    private var window: NSWindow?
    private var documentWindow: NSWindow?
    private var firstControl: NSButton?
    private var secondControl: NSButton?
    private var details: NSPopUpButton?
    private let audit = NSTextField(labelWithString: "Writes 0")
    private var writes = 0
    private var decoyRevealed = false
    private var targetScheduled = false
    private var parentWatch: (any DispatchSourceProcess)?

    init(windowTitle: String, firstLabel: String, secondLabel: String,
         targetLabel: String, decoyLabel: String, variant: Variant?) {
        self.windowTitle = windowTitle
        self.firstLabel = firstLabel
        self.secondLabel = secondLabel
        self.targetLabel = targetLabel
        self.decoyLabel = decoyLabel
        self.variant = variant
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        limitLifetime()

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = windowTitle
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        self.window = window

        if variant == .unmarked || variant == .unmarkedLead {
            // Added before the switches, so tree order alone would offer it first.
            place(revealedCheckbox("Send usage reports"), top: 208)
        }

        if variant == .unmarkedLead {
            let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
            slider.setAccessibilityLabel("Playback")
            slider.frame = NSRect(x: 240, y: 60, width: 180, height: 22)
            window.contentView?.addSubview(slider)
            Timer.scheduledTimer(timeInterval: 0.035, target: self, selector: #selector(tick(_:)),
                                 userInfo: slider, repeats: true)
        }
        if variant == .tabView {
            placeTabs()
        } else if variant == .siblings {
            let group = NSView(frame: NSRect(x: 20, y: Self.size.height - 84, width: Self.size.width - 40, height: 64))
            group.setAccessibilityElement(true)
            group.setAccessibilityRole(.radioGroup)
            group.setAccessibilityLabel("Panels")
            window.contentView?.addSubview(group)
            let first = NSButton(radioButtonWithTitle: firstLabel, target: self, action: #selector(panelSelected))
            let second = NSButton(radioButtonWithTitle: secondLabel, target: self, action: #selector(panelSelected))
            firstControl = first
            secondControl = second
            for (button, y) in [(first, 36), (second, 0)] {
                button.frame = NSRect(x: 0, y: CGFloat(y), width: group.bounds.width, height: 28)
                group.addSubview(button)
            }
        } else {
            let first = variant == .radio
                ? NSButton(radioButtonWithTitle: firstLabel, target: self, action: #selector(firstToggled))
                : NSButton(checkboxWithTitle: firstLabel, target: self, action: #selector(firstToggled))
            firstControl = first
            place(first, top: 20)
            let second = NSButton(checkboxWithTitle: secondLabel, target: self, action: #selector(secondToggled))
            secondControl = second
            place(second, top: 56)
        }
        place(NSButton(title: "Publish", target: self, action: #selector(recordWrite)), top: 252)
        place(audit, top: 296)

        window.center()
        // Shows the window without activating the app.
        window.orderFrontRegardless()
        if variant == .windowTabs { addDocumentTab(to: window) }
    }

    /// A real tab view whose selected pane holds a preference, not navigation.
    private func placeTabs() {
        let pane = NSView()
        for (label, y, state) in [(targetLabel, 60, NSControl.StateValue.off), (decoyLabel, 24, .on)] {
            let radio = NSButton(radioButtonWithTitle: label, target: self, action: #selector(recordWrite))
            radio.frame = NSRect(x: 20, y: y, width: 300, height: 28)
            radio.state = state
            pane.addSubview(radio)
        }
        let tabs = NSTabView(frame: NSRect(x: 20, y: Self.size.height - 220,
                                           width: Self.size.width - 40, height: 200))
        for (label, view) in [(firstLabel, pane), (secondLabel, NSView())] {
            let item = NSTabViewItem()
            item.label = label
            item.view = view
            tabs.addTabViewItem(item)
        }
        window?.contentView?.addSubview(tabs)
    }

    /// Native window tabs: the tab bar's buttons carry the two windows' titles.
    private func addDocumentTab(to window: NSWindow) {
        let other = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                             styleMask: window.styleMask, backing: .buffered, defer: false)
        other.title = targetLabel
        other.isReleasedWhenClosed = false
        other.isRestorable = false
        window.tabbingMode = .preferred
        other.tabbingMode = .preferred
        window.addTabbedWindow(other, ordered: .above)
        window.tabGroup?.selectedWindow = window
        documentWindow = other
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func tick(_ timer: Timer) {
        guard let slider = timer.userInfo as? NSSlider else { return }
        slider.integerValue = (slider.integerValue + 1) % 101
    }

    @objc private func panelSelected(_ sender: NSButton) {
        if sender === firstControl {
            secondControl?.state = .off
            firstToggled(sender)
        } else {
            firstControl?.state = .off
            secondToggled(sender)
        }
    }

    @objc private func firstToggled(_ sender: NSButton) {
        recordWrite()
        guard sender.state == .on else { return }
        if variant == .unmarkedLead {
            scheduleTarget()
            return
        }
        revealDecoy()
        if variant == .replaced {
            // Same title, role, frame and state, but no longer the approved object.
            secondControl?.removeFromSuperview()
            place(NSButton(checkboxWithTitle: secondLabel, target: self, action: #selector(secondToggled)), top: 56)
        }
        if variant == .early || variant == .radio { scheduleTarget() }
    }

    @objc private func secondToggled(_ sender: NSButton) {
        recordWrite()
        if variant == .unmarkedLead {
            if sender.state == .on { revealDecoy() }
            return
        }
        guard sender.state == .on, variant != .early, variant != .missing else { return }
        scheduleTarget()
    }

    /// The action of Publish and of every revealed checkbox.
    @objc private func recordWrite() {
        // A freshly revealed inspector changed its selection as the write landed.
        details?.selectItem(at: 1)
        writes += 1
        audit.stringValue = "Writes \(writes)"
    }

    private func revealDecoy() {
        guard !decoyRevealed else { return }
        decoyRevealed = true
        place(NSTextField(labelWithString: "An additional option is available."), top: 96)
        place(revealedCheckbox(decoyLabel), top: 128)
    }

    private func scheduleTarget() {
        guard !targetScheduled else { return }
        targetScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            // Setting the state sends no action, so it isn't counted as a write.
            if variant == .revert { firstControl?.state = .off }
            place(variant == .radio ? revealedRadio(targetLabel) : revealedCheckbox(targetLabel), top: 172)
            switch variant {
            case .duplicate:
                place(revealedCheckbox(targetLabel), top: 208)
            case .delayedTwin:
                try? await Task.sleep(for: .milliseconds(55))
                place(revealedCheckbox(targetLabel), top: 208)
            case .lateStatus:
                try? await Task.sleep(for: .milliseconds(35))
                place(NSTextField(labelWithString: "Options are up to date."), top: 208)
            case .context:
                let menu = NSPopUpButton(frame: .zero, pullsDown: false)
                menu.addItems(withTitles: ["Item A", "Item B"])
                details = menu
                place(menu, top: 208)
            case .missing, .early, .revert, .radio, .replaced, .siblings, .unmarked, .unmarkedLead,
                 .tabView, .windowTabs, nil:
                break
            }
        }
    }

    private func revealedCheckbox(_ title: String) -> NSButton {
        NSButton(checkboxWithTitle: title, target: self, action: #selector(recordWrite))
    }

    /// In its own superview and with another action than the first radio button, so AppKit
    /// doesn't make the two mutually exclusive.
    private func revealedRadio(_ title: String) -> NSView {
        let radio = NSButton(radioButtonWithTitle: title, target: self, action: #selector(recordWrite))
        radio.frame = NSRect(x: 0, y: 0, width: Self.size.width - 40, height: 28)
        let group = NSView()
        group.addSubview(radio)
        return group
    }

    /// Frames are fixed distances from the top, independent of which other controls exist.
    private func place(_ view: NSView, top: CGFloat) {
        view.frame = NSRect(x: 20, y: Self.size.height - top - 28, width: Self.size.width - 40, height: 28)
        window?.contentView?.addSubview(view)
    }

    /// Exits after three minutes, or sooner if the launching process exits.
    /// Launch Services launches have launchd as parent, so only the time limit applies to them.
    private func limitLifetime() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { exit(0) }

        let parent = getppid()
        guard parent > 1 else { return }
        let watch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        watch.setEventHandler { exit(0) }
        watch.resume()
        parentWatch = watch
        // The parent may have exited before the watch was installed.
        if getppid() != parent { exit(0) }
    }
}
