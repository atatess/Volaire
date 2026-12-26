// Disposable AppKit fixture for reading text that is only painted, and pressing buttons that have no name.
// Not part of the Swift package. No network, no web view, no persisted state.
//
//   swiftc -swift-version 6 -parse-as-library Scripts/CanvasFixture.swift -o .build/Passage/Canvas
//   Canvas [--seed 1...99999] [--mode normal|duplicate|changing|onDemand|delayed|replace|loading|retitle|privateAfter|private] [--timeout 1...3600]
//
// Shows one window with a 760x480 content area, "Canvas Trial <seed>", without activating the app.
// The defaults are seed 42, mode normal and a 50 second timeout. All text in the window is painted by
// NSView.draw and none of it is given to Accessibility. Each button is a real AXButton with AXPress and
// a frame, but its title, description, value and help are empty.
//
// At first the window says "Harbor arrivals start at 8 am every morning." above "Show details" and the
// decoy "Remove item". "Show details" adds "Museum admission costs <price> crowns for each adult.",
// which stays. The price is 11 + seed % 89. "Remove item" adds "Item removed.", which also stays.
//
// --mode
//   normal     as above
//   duplicate  a second "Show details" button; either one reveals the price
//   changing   every 900 ms "Show details" moves between two places and the first line changes to
//              "Harbor arrivals now start at <hour> am, revision <n>."
//   onDemand  move only after the test signals that the label was matched (SIGUSR1)
//   delayed    the price appears 650 ms after the first press
//   replace    answer replaces the headline in place
//   loading    temporary loading pane without accessible controls
//   retitle    disclosure changes the title of the same window
//   privateAfter   new title indicates private browsing
//   private    as normal, titled "Canvas Trial <seed> — Private Browsing"
//
// Stdout carries one JSON object per line, read from the view rather than through Accessibility.
// Every object has "event", "id" (new for each launch), "revealed", "revealedFact" (empty until
// revealed), "itemRemoved" and "presses" {details, duplicate, remove}.
//
//   {"event":"ready",...}  once: pid, windowNumber, title, mode, seed, timeout, headline, detailsLabel,
//                          removeLabel, expectedFact, price, detailsButtons, revealDelayMilliseconds,
//                          frames
//   {"event":"press",...}  each button press: control (details, duplicate, remove)
//   {"event":"state",...}  each visible change: reason (revealed, removed, changed), headline,
//                          revision, frames
//   {"event":"exit",...}   reason (timeout, closed or signal)
//
// "frames" maps each control to [x, y, width, height] in content points from the top left.
//
// Exits 0 after the timeout, on window close, SIGINT or SIGTERM. Exits 64 on bad arguments.

import AppKit

private enum Mode: String {
    case normal, duplicate, changing, onDemand, delayed, replace, loading, retitle, privateAfter
    case privateBrowsing = "private"
}

private enum Control: String {
    case details, duplicate, remove
}

private struct Options {
    var mode = Mode.normal
    var seed = 42
    var timeout = 50

    init?(_ arguments: [String]) {
        var rest = arguments[...]
        var seen: Set<String> = []
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst(), seen.insert(flag).inserted else { return nil }
            switch flag {
            case "--mode":
                guard let chosen = Mode(rawValue: value) else { return nil }
                mode = chosen
            case "--seed":
                guard let number = Int(value), (1...99999).contains(number) else { return nil }
                seed = number
            case "--timeout":
                guard let seconds = Int(value), (1...3600).contains(seconds) else { return nil }
                timeout = seconds
            default:
                return nil
            }
        }
    }
}

@main
struct CanvasFixture {
    @MainActor
    static func main() {
        guard let options = Options(Array(CommandLine.arguments.dropFirst())) else {
            let usage = "usage: Canvas [--seed 1...99999] [--mode normal|duplicate|changing|onDemand|delayed|replace|loading|retitle|privateAfter|private] "
                + "[--timeout 1...3600]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        // A driver that stops reading must not kill the fixture.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = CanvasDelegate(options: options)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Paints the window's sentences. It is not an accessibility element, so only its buttons are listed.
private final class CanvasView: NSView {
    var headline = "" { didSet { needsDisplay = true } }
    var fact = "" { didSet { needsDisplay = true } }
    var replaceHeadline = false
    var notice = "" { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 26, weight: .medium), .foregroundColor: NSColor.black,
        ]
        for (text, y) in [(headline, 48.0), (fact, replaceHeadline ? 48.0 : 124.0), (notice, 190.0)] where !text.isEmpty {
            (text as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: attributes)
        }
    }
}

/// A button that can be pressed through Accessibility but names itself only in pixels.
private final class UnnamedButton: NSButton {
    private var caption = ""
    private var pressed: () -> Void = {}

    convenience init(caption: String, frame: NSRect, pressed: @escaping () -> Void) {
        self.init(frame: frame)
        self.caption = caption
        self.pressed = pressed
        title = ""
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        target = self
        action = #selector(press)
        // The view is the only accessibility element; the cell would otherwise describe itself.
        cell?.setAccessibilityElement(false)
    }

    @objc private func press() { pressed() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? NSColor.black : NSColor(srgbRed: 0, green: 0.18, blue: 0.48, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let text = caption as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityTitle() -> String? { "" }
    /// AppKit publishes the label as AXDescription.
    override func accessibilityLabel() -> String? { "" }
    override func accessibilityValue() -> Any? { "" }
    override func accessibilityHelp() -> String? { "" }

    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }
}

@MainActor
private final class CanvasDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let size = NSSize(width: 760, height: 480)
    private static let initialHeadline = "Harbor arrivals start at 8 am every morning."
    private static let detailsLabel = "Show details"
    private static let removeLabel = "Remove item"
    private static let buttonSize = NSSize(width: 220, height: 64)
    private static let detailsOrigin = NSPoint(x: 40, y: 270)
    private static let movedOrigin = NSPoint(x: 270, y: 380)
    private static let duplicateOrigin = NSPoint(x: 40, y: 380)
    private static let removeOrigin = NSPoint(x: 500, y: 270)

    private let options: Options
    private let id = UUID().uuidString
    private let price: Int
    private let expectedFact: String
    private let revealDelay: Int

    private var window: NSWindow?
    private let canvas = CanvasView(frame: NSRect(origin: .zero, size: CanvasDelegate.size))
    private var buttons: [Control: UnnamedButton] = [:]
    private var signals: [any DispatchSourceSignal] = []
    private var activity: (any NSObjectProtocol)?

    private var presses: [Control: Int] = [.details: 0, .duplicate: 0, .remove: 0]
    private var revealPending = false
    private var revision = 0

    init(options: Options) {
        self.options = options
        price = 11 + options.seed % 89
        expectedFact = "Museum admission costs \(price) crowns for each adult."
        revealDelay = [.delayed, .loading].contains(options.mode) ? 650 : 0
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        watchForExit()
        // App Nap would slow the delayed and changing modes while another app is in front.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "fixture readback")

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = options.mode == .privateBrowsing
            ? "Canvas Trial \(options.seed) — Private Browsing" : "Canvas Trial \(options.seed)"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        self.window = window

        canvas.headline = Self.initialHeadline
        add(.details, Self.detailsLabel, at: Self.detailsOrigin)
        if options.mode == .duplicate { add(.duplicate, Self.detailsLabel, at: Self.duplicateOrigin) }
        add(.remove, Self.removeLabel, at: Self.removeOrigin)
        window.contentView = canvas

        window.center()
        // Shows the window without activating the app.
        window.orderFrontRegardless()
        window.displayIfNeeded()

        emit("ready", [
            "pid": ProcessInfo.processInfo.processIdentifier, "windowNumber": window.windowNumber,
            "title": window.title, "mode": options.mode.rawValue, "seed": options.seed,
            "timeout": options.timeout, "headline": canvas.headline, "detailsLabel": Self.detailsLabel,
            "removeLabel": Self.removeLabel, "expectedFact": expectedFact, "price": price,
            "detailsButtons": options.mode == .duplicate ? 2 : 1,
            "revealDelayMilliseconds": revealDelay, "frames": frames(),
        ])

        if options.mode == .changing { keepChanging() }
    }

    func windowWillClose(_ notification: Notification) {
        finish("closed")
    }

    // MARK: - Controls

    private func add(_ control: Control, _ caption: String, at origin: NSPoint) {
        let button = UnnamedButton(caption: caption, frame: NSRect(origin: origin, size: Self.buttonSize)) {
            [weak self] in self?.press(control)
        }
        buttons[control] = button
        canvas.addSubview(button)
    }

    private func press(_ control: Control) {
        presses[control, default: 0] += 1
        emit("press", ["control": control.rawValue])

        if control == .remove {
            guard canvas.notice.isEmpty else { return }
            canvas.notice = "Item removed."
            changed("removed")
            return
        }
        guard canvas.fact.isEmpty, !revealPending else { return }
        revealPending = true
        if options.mode == .loading {
            for button in buttons.values { button.isHidden = true }
            canvas.headline = "Loading your information…"
            changed("loading")
        }
        guard revealDelay > 0 else { return reveal() }
        Task {
            try? await Task.sleep(for: .milliseconds(revealDelay))
            reveal()
        }
    }

    private func reveal() {
        revealPending = false
        switch options.mode {
        case .replace:
            canvas.headline = ""
            canvas.replaceHeadline = true
        case .loading:
            canvas.headline = Self.initialHeadline
            for button in buttons.values { button.isHidden = false }
        case .retitle: window?.title = "Visitor information"
        case .privateAfter: window?.title = "Visitor information — Private Browsing"
        default: break
        }
        canvas.fact = expectedFact
        changed("revealed")
    }

    private func keepChanging() {
        Task {
            while true {
                try? await Task.sleep(for: .milliseconds(900))
                moveDetails()
            }
        }
    }

    private func moveDetails() {
        revision += 1
        let moved = revision % 2 == 1
        buttons[.details]?.setFrameOrigin(moved ? Self.movedOrigin : Self.detailsOrigin)
        canvas.headline = "Harbor arrivals now start at \(moved ? 9 : 7) am, revision \(revision)."
        canvas.needsDisplay = true
        if let button = buttons[.details] {
            NSAccessibility.post(element: button, notification: .moved)
        }
        changed("changed")
    }

    // MARK: - Readback

    private func changed(_ reason: String) {
        // Paint first, so the line never describes something that is not yet on screen.
        window?.displayIfNeeded()
        emit("state", [
            "reason": reason, "headline": canvas.headline, "revision": revision, "frames": frames(),
        ])
    }

    private func frames() -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for (control, button) in buttons {
            let frame = button.frame
            result[control.rawValue] = [Int(frame.minX), Int(frame.minY), Int(frame.width), Int(frame.height)]
        }
        return result
    }

    private func emit(_ name: String, _ fields: [String: Any]) {
        var event = fields
        event["event"] = name
        event["id"] = id
        event["revealed"] = !canvas.fact.isEmpty
        event["revealedFact"] = canvas.fact
        event["itemRemoved"] = !canvas.notice.isEmpty
        event["presses"] = Dictionary(uniqueKeysWithValues: presses.map { ($0.key.rawValue, $0.value) })
        guard var line = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    // MARK: - Process

    private func watchForExit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(options.timeout)) { [weak self] in
            MainActor.assumeIsolated { self?.finish("timeout") }
        }
        if options.mode == .onDemand {
            signal(SIGUSR1, SIG_IGN)
            let move = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            move.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.moveDetails() } }
            move.resume()
            signals.append(move)
        }
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.finish("signal") }
            }
            source.resume()
            signals.append(source)
        }
    }

    private func finish(_ reason: String) -> Never {
        emit("exit", ["reason": reason])
        exit(0)
    }
}
