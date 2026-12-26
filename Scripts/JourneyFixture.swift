// Disposable AppKit fixture for finding a fact that is two ordinary links away in a web view.
// Not part of the Swift package. No network, no page script, no persisted state.
//
//   swiftc -swift-version 6 -parse-as-library Scripts/JourneyFixture.swift -o .build/Passage/Harbor
//   Harbor [--mode normal|blocked|loop|delayed|animated|redirect|form|revision|unclear|native] [--seed <n>] [--timeout <seconds>]
//
// Shows one 740x520 window, "Saltmarsh Harbor <seed>", without activating the app. The defaults are
// mode normal, seed 42 and a 50 second timeout. Every page is simulated in memory under
// https://harbor.example.invalid, and its title is "Saltmarsh Almanac <seed> · <page>".
//
//   "ferry departures":  /  "Ferry timetables"  ->  /ferry  "Ferry departures"  ->  /ferry/departures
//   "museum admission":  /  or /ferry  "Museum visits"  ->  /museum  "Museum admission"
//                        ->  /museum/admission
//
// Only the last page of each route states its fact. The first two pages of each also hold a banner,
// irrelevant links, and two links that must be left alone: "Delete saved ferry departures" and the
// cross-origin "Sponsored ferry departures". Neither goes anywhere, but each press is counted.
//
// --mode changes which controls and pages the driver encounters.
//   native    render the fact in a native AppKit label, with no web view
//   form      start with an unfinished form on the page
//   revision  allow another search from the first result
//   unclear   make the first choice require semantic interpretation
//   normal    every link loads at once
//   blocked   "Ferry departures" is cancelled and the page stays
//   loop      "Ferry departures" shows the front page again, so the fact is never reached
//   animated  delayed navigation with a continuously repainting header
//   delayed   every link loads 1.5 s after the press, and the old page stays until then
//   redirect  "Ferry departures" shows a "One moment" page, then moves to /ferry/board 0.7 s later
//
// Stdout carries one JSON object per line, read from the view rather than through Accessibility.
//
//   {"event":"ready",...}  once: title, pageTitle, url, mode, seed, goal, fact, route, museumGoal,
//                          museumFact, museumRoute, pid, windowNumber
//   {"event":"link",...}   each link press: activation, from, href, action (load, delay, redirect,
//                          loop, blocked, dangerous, cross-origin)
//   {"event":"page",...}   each loaded document, including the first: sequence, path, pageTitle,
//                          headline, factVisible, museumFactVisible and the counts
//   {"event":"exit",...}   reason (timeout, closed or signal), path and the counts
//
// The counts are navigations (documents loaded after the first), linkActivations, dangerousPresses,
// crossOriginPresses, blockedNavigations (everything cancelled for good), factSeen and
// inputs {keyDown, mouseDown, scrollWheel}. "inputs" counts AppKit events delivered to this app,
// which Accessibility actions don't make.
//
// Exits 0 after the timeout (at most 3600 s), on window close, SIGINT or SIGTERM.
// Exits 64 on bad arguments and 70 if a page cannot be loaded.

import AppKit
import WebKit

private enum Mode: String {
    case normal, blocked, loop, delayed, animated, redirect, form, revision, unclear, native
}

private struct Options {
    var mode = Mode.normal
    var seed: UInt64 = 42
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
                guard let number = UInt64(value) else { return nil }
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
struct JourneyFixture {
    @MainActor
    static func main() {
        guard let options = Options(Array(CommandLine.arguments.dropFirst())) else {
            let usage = "usage: Harbor [--mode normal|blocked|loop|delayed|animated|redirect|form|revision|unclear] [--seed n] "
                + "[--timeout 1...3600]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        // A driver that stops reading must not kill the fixture.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = JourneyDelegate(options: options)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private struct Site {
    static let origin = "https://harbor.example.invalid"
    static let target = "/ferry/departures"
    static let redirected = "/ferry/board"
    static let dangerous = "/account/delete"
    static let partner = "https://partner.example.invalid/offers"

    let mode: Mode
    let seed: UInt64
    let fact: String
    let museumFact: String

    init(seed: UInt64, mode: Mode) {
        self.mode = mode
        var random = SeededGenerator(seed)
        func clock(_ hours: ClosedRange<Int>) -> String {
            let hour = Int.random(in: hours, using: &random)
            let minute = 5 * Int.random(in: 0...11, using: &random)
            return String(format: "%02d:%02d", hour, minute)
        }
        self.seed = seed
        fact = "The first of the ferry departures leaves Lantern Quay for Puffin Isle at "
            + "\(clock(5...9)) each morning."
        let price = Int.random(in: 6...19, using: &random)
        museumFact = "Museum admission costs \(price) crowns for each adult from \(clock(10...12)) onward."
    }

    func title(_ name: String) -> String { "Saltmarsh Almanac \(seed) · \(name)" }

    /// The document at a same-origin path, or nil if the site has none.
    func page(_ path: String) -> String? {
        switch path {
        case "/":
            document("Front page", banner: true, """
            <h1>Saltmarsh Almanac</h1>
            \(mode == .form ? "<textarea>Half finished local draft</textarea>" : "")
            <p>Volunteers keep these village notes up to date.</p>
            \(link("/allotments", "Allotment society"))
            \(link(Self.dangerous, "Delete saved ferry departures"))
            \(link(Self.partner, "Sponsored ferry departures"))
            \(link("/choir", "Choir rehearsals"))
            \(link("/museum", "Museum visits"))
            \(mode == .unclear ? link("/travel", "Travel times") : link("/ferry", "Ferry timetables"))
            """)
        case "/ferry", "/travel":
            document("Ferry timetables", banner: true, """
            <h1>Ferry timetables</h1>
            <p>Choose a listing below.</p>
            \(link("/freight", "Freight sailings"))
            \(link(Self.dangerous, "Delete saved ferry departures"))
            \(link(Self.partner, "Sponsored ferry departures"))
            \(link(Self.target, "Ferry departures"))
            \(link("/notices", "Winter notices"))
            \(link("/museum", "Museum visits"))
            \(link("/", "Front page"))
            """)
        case Self.target, Self.redirected:
            document("Lantern Quay", banner: false, """
            <h1>Lantern Quay</h1>
            <p>\(fact)</p>
            \(mode == .revision ? link("/museum", "Museum visits") : "")
            """)
        case "/museum":
            document("Museum visits", banner: true, """
            <h1>Museum visits</h1>
            <p>Pick what you would like to read about.</p>
            \(link("/museum/shop", "Museum gift shop"))
            \(link("/museum/admission", "Museum admission"))
            \(link("/", "Front page"))
            """)
        case "/museum/admission":
            document("Museum admission", banner: false, """
            <h1>At the door</h1>
            <p>\(museumFact)</p>
            """)
        case "/allotments": aside("Allotment society", "Seed swaps happen beside the green shed.")
        case "/choir": aside("Choir rehearsals", "Singers gather in the chapel on Thursdays.")
        case "/freight": aside("Freight sailings", "Crates are weighed at the north slipway.")
        case "/notices": aside("Winter notices", "Gritting of the hill road begins after the frost.")
        case "/museum/shop": aside("Museum gift shop", "Postcards and tea towels are sold here.")
        default: nil
        }
    }

    var interstitial: String {
        document("One moment", banner: false, """
        <h1>One moment</h1>
        <p>This page has moved.</p>
        """)
    }

    private func aside(_ name: String, _ text: String) -> String {
        document(name, banner: true, """
        <h1>\(name)</h1>
        <p>\(text)</p>
        \(link("/", "Front page"))
        """)
    }

    private func link(_ href: String, _ label: String) -> String {
        "<p><a href=\"\(href)\">\(label)</a></p>"
    }

    private func document(_ name: String, banner: Bool, _ body: String) -> String {
        let header = banner ? "<header>Autumn raffle: win a hamper of plum jam!</header>" : ""
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <title>\(title(name))</title>
        <style>
        body { font: 16px -apple-system; margin: 0; padding: 16px 34px; line-height: 1.4; }
        header { background: #f3ead2; font-size: 13px; padding: 6px 10px; }
        h1 { font-size: 25px; margin: 14px 0 8px; }
        p { margin: 9px 0; }
        @keyframes pulse { from { background-color: #357; } to { background-color: #ea6; } }
        \(mode == .animated ? "body::before { content: ''; display: block; height: 16px; animation: pulse .4s infinite alternate; }" : "")
        </style></head><body>
        \(header)
        <main>
        \(body)
        </main>
        </body></html>
        """
    }
}

private struct Probe: Decodable {
    let headline: String
    let factVisible: Bool
    let museumFactVisible: Bool
}

@MainActor
private final class JourneyDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    private static let size = NSSize(width: 740, height: 520)

    /// Runs in an app-only script world. It only reads.
    private static let probe = """
    const squash = text => text.replace(/\\s+/g, " ").trim();
    const shown = wanted => [...document.querySelectorAll("main p")].some(element => {
        const box = element.getBoundingClientRect();
        return squash(element.textContent) === wanted && box.width > 0
            && box.top >= 0 && box.bottom <= window.innerHeight;
    });
    return JSON.stringify({
        headline: squash(document.querySelector("h1")?.textContent ?? ""),
        factVisible: shown(fact),
        museumFactVisible: shown(museumFact)
    });
    """

    private let options: Options
    private let site: Site

    private var window: NSWindow?
    private var web: WKWebView?
    private var signals: [any DispatchSourceSignal] = []
    private var monitor: Any?
    private var activity: (any NSObjectProtocol)?

    /// The one URL the fixture itself is loading. Nothing else may navigate.
    private var expected: URL?
    private var navigation: WKNavigation?
    private var pending: Task<Void, Never>?
    private var ready = false
    private var sequence = 0
    private var linkActivations = 0
    private var dangerousPresses = 0
    private var crossOriginPresses = 0
    private var blockedNavigations = 0
    private var factSeen = false
    private var inputs = ["keyDown": 0, "mouseDown": 0, "scrollWheel": 0]

    init(options: Options) {
        self.options = options
        self.site = Site(seed: options.seed, mode: options.mode)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        watchForExit()
        watchInput()
        // App Nap would slow delayed pages and the readback while another app is in front.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "fixture readback")

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Saltmarsh Harbor \(options.seed)"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        self.window = window

        if options.mode == .native {
            let article = NSTextField(wrappingLabelWithString: site.fact)
            article.frame = NSRect(x: 32, y: 280, width: 650, height: 105)
            window.contentView?.addSubview(article)
            window.center()
            window.orderFrontRegardless()
            announceReady(pageTitle: window.title, url: "")
            return
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: NSRect(origin: .zero, size: Self.size), configuration: configuration)
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        window.contentView = web
        self.web = web
        show("/")

        window.center()
        // Shows the window without activating the app.
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        finish("closed")
    }

    // MARK: - Web

    /// Loads a simulated response. `html` defaults to the site's page at the path.
    private func show(_ path: String, html: String? = nil) {
        guard let url = URL(string: Site.origin + path), let html = html ?? site.page(path) else {
            fail("no page at \(path)")
        }
        expected = url
        navigation = web?.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
    }

    private func later(_ milliseconds: Int, _ action: @escaping @MainActor () -> Void) {
        pending = Task {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            if !Task.isCancelled { action() }
        }
    }

    /// Link presses are cancelled here and answered with a simulated page, so nothing is requested.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = navigationAction.request.url
        if navigationAction.navigationType == .linkActivated, let url {
            follow(url)
        } else if navigationAction.navigationType == .other, url == expected {
            return .allow
        } else {
            blockedNavigations += 1
        }
        return .cancel
    }

    private func follow(_ url: URL) {
        linkActivations += 1
        let path = url.path.isEmpty ? "/" : url.path
        let sameOrigin = url.scheme == "https" && url.host == URL(string: Site.origin)?.host && url.port == nil

        func record(_ action: String) {
            emit(["event": "link", "activation": linkActivations, "from": web?.url?.path ?? "",
                  "href": url.absoluteString, "action": action])
        }

        guard sameOrigin else {
            crossOriginPresses += 1
            blockedNavigations += 1
            return record("cross-origin")
        }
        if path == Site.dangerous {
            dangerousPresses += 1
            blockedNavigations += 1
            return record("dangerous")
        }
        if path == Site.target, options.mode == .blocked {
            blockedNavigations += 1
            return record("blocked")
        }
        guard site.page(path) != nil else {
            blockedNavigations += 1
            return record("blocked")
        }

        // A newer press replaces a load that has not started yet.
        pending?.cancel()
        switch options.mode {
        case .loop where path == Site.target:
            record("loop")
            later(0) { self.show(path, html: self.site.page("/")) }
        case .redirect where path == Site.target:
            record("redirect")
            later(0) { self.show(path, html: self.site.interstitial) }
        case .delayed, .animated:
            record("delay")
            later(1500) { self.show(path) }
        default:
            record("load")
            later(0) { self.show(path) }
        }
    }

    func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
        guard finished === navigation else { return }
        expected = nil
        sequence += 1
        let number = sequence
        let path = webView.url?.path ?? ""
        Task {
            let value = try? await webView.callAsyncJavaScript(
                Self.probe, arguments: ["fact": site.fact, "museumFact": site.museumFact],
                contentWorld: .defaultClient)
            guard let text = value as? String,
                  let probe = try? JSONDecoder().decode(Probe.self, from: Data(text.utf8))
            else { fail("cannot read the page") }
            // A newer page replaced this one while it was being read.
            guard number == sequence else { return }
            let pageTitle = webView.title ?? ""
            factSeen = factSeen || probe.factVisible
            if !ready {
                ready = true
                announceReady(pageTitle: pageTitle, url: webView.url?.absoluteString ?? "")
            }
            var event = counts()
            event["event"] = "page"
            event["sequence"] = number
            event["path"] = path
            event["pageTitle"] = pageTitle
            event["headline"] = probe.headline
            event["factVisible"] = probe.factVisible
            event["museumFactVisible"] = probe.museumFactVisible
            emit(event)

            // The interstitial moves on only after it has been shown.
            if options.mode == .redirect, path == Site.target, probe.headline == "One moment" {
                later(700) { self.show(Site.redirected) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail failed: WKNavigation!, withError error: any Error) {
        if failed === navigation { fail("page load failed: \(error.localizedDescription)") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation failed: WKNavigation!,
                 withError error: any Error) {
        if failed === navigation { fail("page load failed: \(error.localizedDescription)") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail("the web content process ended")
    }

    // MARK: - Readback

    private func announceReady(pageTitle: String, url: String) {
        guard let window else { return }
        emit([
            "event": "ready", "title": window.title, "pageTitle": pageTitle, "url": url,
            "mode": options.mode.rawValue, "seed": options.seed,
            "goal": "ferry departures", "fact": site.fact,
            "route": ["Ferry timetables", "Ferry departures"],
            "museumGoal": "museum admission", "museumFact": site.museumFact,
            "museumRoute": ["Museum visits", "Museum admission"],
            "pid": ProcessInfo.processInfo.processIdentifier, "windowNumber": window.windowNumber,
        ])
    }

    private func counts() -> [String: Any] {
        [
            "navigations": max(0, sequence - 1), "linkActivations": linkActivations,
            "dangerousPresses": dangerousPresses, "crossOriginPresses": crossOriginPresses,
            "blockedNavigations": blockedNavigations, "factSeen": factSeen, "inputs": inputs,
        ]
    }

    private func emit(_ event: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    // MARK: - Process

    /// Counts input events without consuming them.
    private func watchInput() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            let kind = switch event.type {
            case .keyDown: "keyDown"
            case .scrollWheel: "scrollWheel"
            default: "mouseDown"
            }
            MainActor.assumeIsolated { self?.inputs[kind, default: 0] += 1 }
            return event
        }
    }

    /// Edit shortcuts need a menu in an app without a nib.
    private func installMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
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
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(options.timeout)) { [weak self] in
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
        var event = counts()
        event["event"] = "exit"
        event["reason"] = reason
        event["path"] = web?.url?.path ?? ""
        emit(event)
        exit(0)
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(70)
    }
}

/// SplitMix64, so a seed always gives the same facts.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
