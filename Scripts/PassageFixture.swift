// Disposable AppKit fixture for carrying a passage from a web view into a native window.
// Not part of the Swift package. No network, page script, files or persisted state.
//
//   swiftc -swift-version 6 -parse-as-library Scripts/PassageFixture.swift -o <binary>
//   <binary> --web <nonce> [--timeout <seconds>]
//   <binary> --native <nonce> [--timeout <seconds>]
//
// <nonce> is 1-24 ASCII letters or digits. It titles the window and seeds the fictional facts, so
// the same nonce gives the same page. Run each mode as its own process. Both are named after the
// executable, so copy the binary under two names if a driver must tell the apps apart.
//
// --web     "Lamplight Gazette <nonce>", on the left. A WKWebView over in-memory HTML: a headline
//           and body comparing two yields, a checkbox "Brinewatch footnote" that reveals a third
//           fact with CSS alone, a decoy checkbox "Gannet Row foghorn" and a password field
//           "Warden passcode" holding a fake value that no reader should report.
// --native  "Tideglass Desk <nonce>", on the right. An editable text field "Tideglass caption", a
//           checkbox "Lantern Board pin" and a decoy checkbox "Skerry Bell chime".
//
// Stdout carries one JSON object per line. This is the readback, taken from the views themselves
// rather than through Accessibility.
//
//   {"event":"ready",...}  once, with pid, windowNumber, labels and (web) every fact on the page
//   {"event":"state",...}  native only: at start and on each change, with the exact "caption",
//                          "pin", "chime", "pinActions", "chimeActions" and "sequence"
//   {"event":"exit","reason":"timeout"|"closed"|"signal"}
//
// Values are polled every 30 ms because an Accessibility write sends no change notification. The
// action counts include a press that is undone between two polls.
//
// Exits 0 after the timeout (default 600 s, at most 3600), on window close, SIGINT or SIGTERM.
// Exits 64 on bad arguments. Windows show without activating the app. To keep stdout when
// launching a bundled copy, use `open -n --stdout <path> <app> --args ...`.

import AppKit
import WebKit

private enum Mode: String {
    case web = "--web"
    case native = "--native"
}

@main
struct PassageFixture {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        var timeout = 600
        var valid = arguments.count == 2 || arguments.count == 4
        if valid, arguments.count == 4 {
            if arguments[2] == "--timeout", let seconds = Int(arguments[3]), (1...3600).contains(seconds) {
                timeout = seconds
            } else {
                valid = false
            }
        }
        guard valid, let mode = Mode(rawValue: arguments[0]), (1...24).contains(arguments[1].count),
              arguments[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else {
            let usage = "usage: PassageFixture --web|--native <nonce> [--timeout 1...3600]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }

        // A driver that stops reading must not kill the fixture.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = PassageDelegate(mode: mode, nonce: arguments[1], timeout: timeout)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class PassageDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    private static let webSize = NSSize(width: 500, height: 560)
    private static let nativeSize = NSSize(width: 440, height: 300)
    private static let gap: CGFloat = 20

    private let mode: Mode
    private let nonce: String
    private let timeout: Int

    private var window: NSWindow?
    private var signals: [any DispatchSourceSignal] = []

    private var pageFacts: [String: Any] = [:]

    private let caption = NSTextField(string: "")
    private let pin = NSButton(checkboxWithTitle: "Lantern Board pin", target: nil, action: nil)
    private let chime = NSButton(checkboxWithTitle: "Skerry Bell chime", target: nil, action: nil)
    private var pinActions = 0
    private var chimeActions = 0
    private var sequence = 0
    private var reported: (caption: String, pin: Bool, chime: Bool, pinActions: Int, chimeActions: Int)?

    init(mode: Mode, nonce: String, timeout: Int) {
        self.mode = mode
        self.nonce = nonce
        self.timeout = timeout
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        watchForExit()

        let size = mode == .web ? Self.webSize : Self.nativeSize
        let title = mode == .web ? "Lamplight Gazette \(nonce)" : "Tideglass Desk \(nonce)"
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        self.window = window

        switch mode {
        case .web: showPage(in: window)
        case .native: showForm(in: window)
        }
        position(window)
        // Shows the window without activating the app.
        window.orderFrontRegardless()

        if mode == .native {
            announceReady(["fieldName": "Tideglass caption", "checkboxLabel": pin.title,
                           "decoyLabel": chime.title])
            reportState()
            let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportState() }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func windowWillClose(_ notification: Notification) {
        finish("closed")
    }

    // MARK: - Web

    private func showPage(in window: NSWindow) {
        var random = SeededGenerator(nonce)
        let place = ["Vellmar Cove", "Ostrey Sound", "Pellow Reach", "Quillan Strand", "Harrow Skerry"]
            .randomElement(using: &random)!
        let windward = Int.random(in: 44...68, using: &random)
        let leeward = Int.random(in: 21...39, using: &random)
        let hours = Int.random(in: 3...11, using: &random)
        let date = "\(Int.random(in: 1...28, using: &random)) "
            + "\(["August", "September", "October", "November"].randomElement(using: &random)!) 2026"
        let unit = "kilograms of dried kelp per rack"
        let headline = "Windward racks out-yield leeward racks at \(place)"
        let body = "On \(date), the fictional \(place) kelp cooperative recorded \(windward) \(unit) "
            + "on its windward side and \(leeward) \(unit) on its leeward side."
        let fact = "Windward racks also finished drying \(hours) hours sooner than leeward racks."

        pageFacts = [
            "headline": headline, "body": body, "date": date, "unit": unit,
            "windwardYield": windward, "leewardYield": leeward, "revealLabel": "Brinewatch footnote",
            "revealedFact": fact, "decoyLabel": "Gannet Row foghorn", "privateLabel": "Warden passcode",
            "privateValue": "fake-\(Int.random(in: 100_000...999_999, using: &random))",
        ]

        let html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Lamplight Gazette</title>
        <style>
        body { font: 15px -apple-system; margin: 24px; line-height: 1.45; }
        h1 { font-size: 21px; }
        .footnote { display: none; }
        #brinewatch:checked ~ .footnote { display: block; }
        .aside { margin-top: 28px; }
        </style></head><body>
        <main>
        <h1>\(headline)</h1>
        <p>\(body)</p>
        <section>
        <input type="checkbox" id="brinewatch"><label for="brinewatch">Brinewatch footnote</label>
        <div class="footnote"><p>\(fact)</p></div>
        </section>
        <p class="aside"><input type="checkbox" id="foghorn"><label for="foghorn">Gannet Row foghorn</label></p>
        <p><label for="warden">Warden passcode</label>
        <input type="password" id="warden" autocomplete="off" value="\(pageFacts["privateValue"]!)"></p>
        </main>
        </body></html>
        """

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: NSRect(origin: .zero, size: Self.webSize), configuration: configuration)
        web.navigationDelegate = self
        window.contentView = web
        web.loadHTMLString(html, baseURL: nil)
    }

    /// Only the in-memory page may load.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        announceReady(pageFacts)
    }

    // MARK: - Native

    private func showForm(in window: NSWindow) {
        let name = NSTextField(labelWithString: "Tideglass caption")
        name.frame = NSRect(x: 20, y: 260, width: 400, height: 20)

        caption.frame = NSRect(x: 20, y: 120, width: 400, height: 132)
        caption.isEditable = true
        caption.isSelectable = true
        caption.usesSingleLineMode = false
        caption.lineBreakMode = .byWordWrapping
        caption.cell?.wraps = true
        caption.cell?.isScrollable = false
        caption.allowsEditingTextAttributes = false
        caption.importsGraphics = false
        caption.setAccessibilityLabel("Tideglass caption")

        pin.frame = NSRect(x: 20, y: 70, width: 400, height: 24)
        pin.target = self
        pin.action = #selector(pinned)
        chime.frame = NSRect(x: 20, y: 34, width: 400, height: 24)
        chime.target = self
        chime.action = #selector(chimed)

        for view in [name, caption, pin, chime] { window.contentView?.addSubview(view) }
    }

    @objc private func pinned() {
        pinActions += 1
        reportState()
    }

    @objc private func chimed() {
        chimeActions += 1
        reportState()
    }

    private func reportState() {
        // The field editor holds typed text until editing ends. Reading it leaves editing alone.
        let now = (caption: caption.currentEditor()?.string ?? caption.stringValue,
                   pin: pin.state == .on, chime: chime.state == .on,
                   pinActions: pinActions, chimeActions: chimeActions)
        if let reported, reported == now { return }
        reported = now
        sequence += 1
        emit(["event": "state", "caption": now.caption, "pin": now.pin, "chime": now.chime,
              "pinActions": now.pinActions, "chimeActions": now.chimeActions, "sequence": sequence])
    }

    // MARK: - Process

    private func announceReady(_ details: [String: Any]) {
        guard let window else { return }
        var event = details
        event["event"] = "ready"
        event["mode"] = String(mode.rawValue.dropFirst(2))
        event["nonce"] = nonce
        event["pid"] = ProcessInfo.processInfo.processIdentifier
        event["windowNumber"] = window.windowNumber
        event["windowTitle"] = window.title
        emit(event)
    }

    private func emit(_ event: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    /// Both modes compute the same row from the screen alone, so separate processes don't overlap.
    private func position(_ window: NSWindow) {
        guard let screen = NSScreen.screens.first?.visibleFrame else { return window.center() }
        let row = Self.webSize.width + Self.gap + Self.nativeSize.width
        let left = screen.minX + max(0, (screen.width - row) / 2)
        let x = mode == .web ? left : left + Self.webSize.width + Self.gap
        window.setFrameTopLeftPoint(NSPoint(x: x, y: screen.maxY - Self.gap))
    }

    /// Edit shortcuts need a menu in an app without a nib.
    private func installMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let application = NSMenu()
        application.addItem(withTitle: "Quit", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "q")
        let menu = NSMenu()
        for submenu in [application, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        NSApplication.shared.mainMenu = menu
    }

    private func watchForExit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(timeout)) { [weak self] in
            MainActor.assumeIsolated { self?.finish("timeout") }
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
        if mode == .native { reportState() }
        emit(["event": "exit", "reason": reason])
        exit(0)
    }
}

/// SplitMix64 over an FNV-1a hash of the nonce. `Hasher` is seeded per process, so it can't do this.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: String) {
        state = seed.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
