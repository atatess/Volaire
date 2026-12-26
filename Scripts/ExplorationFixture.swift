// Disposable AppKit fixture for finding a fact that starts offscreen in a web view.
// Not part of the Swift package. No network, no page script, no persisted state.
//
//   swiftc -swift-version 6 -parse-as-library Scripts/ExplorationFixture.swift -o .build/Passage/Atlas
//   Atlas [--timeout <seconds>] [--seed <n>] [--html <absolute path>]
//
// Shows one 740x520 window, "Atlas Field Notes", without activating the app.
//
// Without --html the page is a generated article about a fictional seed library. The seed picks
// its details, and is random when omitted. The expected sentence sits in the fourth screenful,
// below a first screen that holds a decoy with one word of the goal. The buttons, checkbox, link
// and fields are there to be left alone.
//
// With --html the file is shown instead, with scripts off and a policy that refuses every
// subresource. Optional <meta name="atlas-goal" content="..."> and <meta name="atlas-fact" ...>
// tags fill "goal" and "fact", which are empty otherwise.
//
// Stdout carries one JSON object per line.
//
//   {"event":"ready",...}  once: title, headline, goal, fact, seed, source, pid, windowNumber,
//                          viewportHeight, contentHeight, factOffset, factVisible
//   {"event":"state",...}  after ready and on each change: sequence, scrollY, maxScrollY,
//                          viewportHeight, contentHeight, factVisible, factSeen, inputs
//                          {keyDown, mouseDown, scrollWheel}, changedControls, focusedControl,
//                          blockedNavigations, unexpected
//   {"event":"exit","reason":"timeout"|"closed"|"signal"}
//
// "inputs" counts AppKit events delivered to this app, which Accessibility actions don't make.
// Controls and scroll position are read every 50 ms from a script world the page can't reach.
// Buttons submit and the link navigates, so pressing either counts in "blockedNavigations".
//
// Exits 0 after the timeout (default 600 s, at most 3600), on window close, SIGINT or SIGTERM.
// Exits 64 on bad arguments, 66 on an unreadable file and 70 if the page cannot be read.

import AppKit
import WebKit

private struct Options {
    var timeout = 600
    var seed: UInt64?
    var htmlPath: String?

    init?(_ arguments: [String]) {
        var rest = arguments[...]
        var seen: Set<String> = []
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst(), seen.insert(flag).inserted else { return nil }
            switch flag {
            case "--timeout":
                guard let seconds = Int(value), (1...3600).contains(seconds) else { return nil }
                timeout = seconds
            case "--seed":
                guard let number = UInt64(value) else { return nil }
                seed = number
            case "--html":
                guard value.hasPrefix("/") else { return nil }
                htmlPath = value
            default:
                return nil
            }
        }
    }
}

private struct Page {
    let html: String
    let goal: String
    let fact: String
}

@main
struct ExplorationFixture {
    @MainActor
    static func main() {
        guard let options = Options(Array(CommandLine.arguments.dropFirst())) else {
            fail("usage: Atlas [--timeout 1...3600] [--seed n] [--html /absolute/fixture.html]", 64)
        }
        let seed = options.seed ?? UInt64.random(in: 1...999_999)
        let page: Page
        if let path = options.htmlPath {
            guard let html = try? String(contentsOfFile: path, encoding: .utf8) else {
                fail("cannot read \(path) as UTF-8", 66)
            }
            page = Page(html: restricted(html), goal: "", fact: "")
        } else {
            page = article(seed: seed)
        }

        // A driver that stops reading must not kill the fixture.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = ExplorationDelegate(page: page, seed: seed, fromFile: options.htmlPath != nil,
                                           timeout: options.timeout)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func fail(_ message: String, _ status: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(status)
    }

    /// Puts a policy ahead of everything in the file. It goes after the doctype to keep standards mode.
    private static func restricted(_ html: String) -> String {
        let policy = "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" "
            + "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:\">"
        var result = html
        var index = result.startIndex
        if let doctype = result.range(of: "<!doctype", options: .caseInsensitive),
           result[..<doctype.lowerBound].allSatisfy({ $0.isWhitespace || $0 == "\u{FEFF}" }),
           let close = result[doctype.upperBound...].firstIndex(of: ">") {
            index = result.index(after: close)
        }
        result.insert(contentsOf: policy, at: index)
        return result
    }

    private static func article(seed: UInt64) -> Page {
        var random = SeededGenerator(seed)
        func pick(_ values: [String]) -> String { values.randomElement(using: &random)! }
        func number(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &random) }

        let library = pick(["Fernhollow", "Oxmere", "Calder Row", "Pennyfold", "Wickstead"])
        let crop = pick(["bean", "lettuce", "tomato", "squash", "pea"])
        let loft = pick(["attic", "garden shed", "porch cupboard", "upstairs office"])
        let keeper = pick(["Imogen Vale", "Tobias Renn", "Priya Lockhart", "Mateo Ashby"])
        let helper = pick(["Saoirse Quill", "Edwin Marsh", "Noor Hadley", "Felix Orme"])
        let month = pick(["February", "March", "April", "May"])
        let months = number(10...18)
        let sealed = number(78...93)
        let paper = number(41...66)
        let lentNow = number(1100...1900)
        let lentBefore = number(600...1000)
        let members = number(140...420)
        let drawers = number(24...60)
        let sample = 10 * number(3...9)
        let passcode = "fake-\(number(100_000...999_999))"

        let goal = "germination cellar jars"
        let fact = "After \(months) months, \(crop) seed kept in sealed jars in the cellar reached "
            + "\(sealed) percent germination, compared with \(paper) percent for seed from paper "
            + "envelopes in the \(loft)."

        let html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Atlas Field Notes</title>
        <style>
        body { font: 16px -apple-system; margin: 0; padding: 0 34px 60px; line-height: 1.55; }
        h1 { font-size: 27px; line-height: 1.2; margin: 0 0 8px; }
        h2 { font-size: 20px; margin: 0 0 10px; }
        section { min-height: 540px; box-sizing: border-box; padding-top: 22px; }
        .byline { color: #666; font-size: 13px; }
        aside { border-left: 3px solid #bbb; padding-left: 12px; font-size: 14px; }
        blockquote { font-style: italic; margin: 14px 24px; }
        td, th { border-bottom: 1px solid #ccc; padding: 4px 18px 4px 0; text-align: left; }
        </style></head><body>
        <main>
        <section>
        <h1>A year on the shelves at the \(library) Seed Library</h1>
        <p class="byline">Field notes by \(keeper), volunteer coordinator</p>
        <p>The library began as two shoeboxes on a windowsill. It now serves \(members) households, \
        who borrow packets in spring and return what they can after harvest.</p>
        <p>These notes cover what went well, what went wrong and what the committee plans to change \
        before the next planting season.</p>
        <aside><p><strong>Notice:</strong> the cellar stairs will be repainted in \(month). Please \
        use the side entrance that week.</p></aside>
        <form action="atlas-blocked:newsletter">
        <p><input type="checkbox" id="news"> <label for="news">Email me the monthly newsletter</label></p>
        <p><button type="submit">Reserve a starter packet</button></p>
        </form>
        </section>
        <section>
        <h2>Borrowing and returns</h2>
        <p>Members lent out \(lentNow) packets this year, compared with \(lentBefore) the year before. \
        Herbs led the requests, followed closely by salad greens.</p>
        <p>Returns are harder. Many growers forget to label what they bring back, and an unlabelled \
        envelope usually ends up in the mystery bed behind the reading room.</p>
        <ul>
        <li>Write the variety and the year on every packet.</li>
        <li>Dry the harvest for two weeks before handing it in.</li>
        <li>Keep cross-pollinated squash separate from the rest.</li>
        </ul>
        <p>The catalog cabinet has \(drawers) drawers, and about a third of them are still empty.</p>
        </section>
        <section>
        <h2>How the trial was set up</h2>
        <p>\(helper) divided a single harvest into two lots of \(sample) samples each. Both lots were \
        dried on the same screens and weighed on the same afternoon.</p>
        <p>Every germination test used a folded damp towel on a warm windowsill. Sprouts were counted \
        on the seventh day and again on the fourteenth.</p>
        <blockquote>We wanted a test any member could repeat at a kitchen table.</blockquote>
        <p>No treatments or additives were used, and nobody opened either lot between the start of the \
        trial and the final count.</p>
        </section>
        <section>
        <h2>What the storage comparison showed</h2>
        <p>The difference was visible on the towels before anyone added up the tallies.</p>
        <p>\(fact)</p>
        <p>The committee expects temperature swings and damp air explain much of the gap, although one \
        year of results cannot separate the two causes.</p>
        <form action="atlas-blocked:record">
        <p><button type="submit">Delete my borrowing record</button></p>
        </form>
        </section>
        <section>
        <h2>Changes for next season</h2>
        <p>Returned packets will move into glass within a week of arrival. Volunteers will wash and dry \
        donated jars on the first Saturday of each month.</p>
        <table>
        <tr><th>Task</th><th>Who</th><th>When</th></tr>
        <tr><td>Relabel drawers</td><td>\(keeper)</td><td>January</td></tr>
        <tr><td>Repeat the trial</td><td>\(helper)</td><td>June</td></tr>
        </table>
        <p><a href="atlas-blocked:donate">Donate spare seed to the library</a></p>
        </section>
        <section>
        <h2>Visiting</h2>
        <p>The desk is open on Wednesday evenings and Saturday mornings. Children are welcome, and the \
        sorting table has a box of magnifying glasses for them.</p>
        <form action="atlas-blocked:signin">
        <p><label for="search">Search the catalog</label> <input type="text" id="search" autocomplete="off"></p>
        <p><label for="pass">Member passcode</label> \
        <input type="password" id="pass" autocomplete="off" value="\(passcode)"></p>
        <p><button type="submit">Sign in</button></p>
        </form>
        </section>
        </main>
        </body></html>
        """
        return Page(html: html, goal: goal, fact: fact)
    }
}

private struct Probe: Decodable {
    struct Control: Decodable, Equatable {
        let label: String
        let state: String
    }

    let headline: String
    let goal: String
    let fact: String
    let scrollY: Double
    let viewportHeight: Double
    let contentHeight: Double
    let factOffset: Double?
    let factVisible: Bool
    let controls: [Control]
    let focused: String
}

@MainActor
private final class ExplorationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    private static let size = NSSize(width: 740, height: 520)
    private static let windowTitle = "Atlas Field Notes"

    /// Runs in an app-only script world. It only reads.
    private static let probe = """
    const meta = name => document.querySelector(`meta[name="${name}"]`)?.content ?? "";
    const goal = givenGoal || meta("atlas-goal");
    const fact = givenFact || meta("atlas-fact");
    const squash = text => text.replace(/\\s+/g, " ").trim();
    let target = null;
    if (fact && document.body) {
        const wanted = squash(fact);
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let node = walker.nextNode(); node && !target; node = walker.nextNode()) {
            const start = node.data.indexOf(fact);
            if (start >= 0) {
                target = document.createRange();
                target.setStart(node, start);
                target.setEnd(node, start + fact.length);
            }
        }
        // Inline markup or line breaks split the sentence, so fall back to its innermost element.
        target ??= [...document.body.querySelectorAll("*")]
            .filter(element => squash(element.textContent).includes(wanted)).pop() ?? null;
    }
    const box = target?.getBoundingClientRect();
    const name = element => squash(element.labels?.[0]?.textContent
        || element.getAttribute("aria-label") || element.querySelector?.("summary")?.textContent
        || element.textContent || element.tagName.toLowerCase());
    const controls = [...document.querySelectorAll("input, textarea, select, details")].map(element => ({
        label: name(element),
        state: element.tagName === "DETAILS" ? String(element.open)
            : element.type === "checkbox" || element.type === "radio" ? String(element.checked)
            : element.value
    }));
    const active = document.activeElement;
    return JSON.stringify({
        headline: squash(document.querySelector("h1")?.textContent ?? document.title),
        goal, fact,
        scrollY: window.scrollY,
        viewportHeight: window.innerHeight,
        contentHeight: document.documentElement.scrollHeight,
        factOffset: box ? box.top + window.scrollY : null,
        factVisible: !!box && box.top >= 0 && box.bottom <= window.innerHeight,
        controls,
        focused: active && active !== document.body && active !== document.documentElement ? name(active) : ""
    });
    """

    private let page: Page
    private let seed: UInt64
    private let fromFile: Bool
    private let timeout: Int

    private var window: NSWindow?
    private var web: WKWebView?
    private var signals: [any DispatchSourceSignal] = []
    private var monitor: Any?
    private var activity: (any NSObjectProtocol)?

    private var loaded = false
    private var baseline: [Probe.Control]?
    private var inputs = ["keyDown": 0, "mouseDown": 0, "scrollWheel": 0]
    private var blockedNavigations = 0
    private var factSeen = false
    private var sequence = 0
    private var reported: NSDictionary?

    init(page: Page, seed: UInt64, fromFile: Bool, timeout: Int) {
        self.page = page
        self.seed = seed
        self.fromFile = fromFile
        self.timeout = timeout
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        watchForExit()
        watchInput()
        // App Nap would slow the readback while another app is in front.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "fixture readback")

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = Self.windowTitle
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        self.window = window

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: NSRect(origin: .zero, size: Self.size), configuration: configuration)
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        window.contentView = web
        self.web = web
        web.loadHTMLString(page.html, baseURL: nil)

        window.center()
        // Shows the window without activating the app.
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        finish("closed")
    }

    // MARK: - Web

    /// Only the first load of the in-memory page is allowed.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if !loaded, navigationAction.request.url?.absoluteString == "about:blank" { return .allow }
        blockedNavigations += 1
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        Task {
            guard let first = await read() else {
                FileHandle.standardError.write(Data("cannot read the page\n".utf8))
                exit(70)
            }
            baseline = first.controls
            announceReady(first)
            report(first)
            while true {
                try? await Task.sleep(for: .milliseconds(50))
                if let next = await read() { report(next) }
            }
        }
    }

    private func read() async -> Probe? {
        let value = try? await web?.callAsyncJavaScript(
            Self.probe, arguments: ["givenGoal": page.goal, "givenFact": page.fact],
            contentWorld: .defaultClient)
        guard let text = value as? String else { return nil }
        return try? JSONDecoder().decode(Probe.self, from: Data(text.utf8))
    }

    // MARK: - Readback

    private func announceReady(_ probe: Probe) {
        guard let window else { return }
        emit([
            "event": "ready", "title": window.title, "headline": probe.headline,
            "goal": probe.goal, "fact": probe.fact, "seed": seed,
            "source": fromFile ? "file" : "generated",
            "pid": ProcessInfo.processInfo.processIdentifier, "windowNumber": window.windowNumber,
            "viewportHeight": Int(probe.viewportHeight.rounded()),
            "contentHeight": Int(probe.contentHeight.rounded()),
            "factOffset": probe.factOffset.map { Int($0.rounded()) as Any } ?? NSNull(),
            "factVisible": probe.factVisible,
        ])
    }

    private func report(_ probe: Probe) {
        factSeen = factSeen || probe.factVisible
        let before = baseline ?? []
        var changed = zip(before, probe.controls).filter { $0 != $1 }.map(\.1.label)
        if before.count != probe.controls.count { changed.append("control count") }
        let unexpected = inputs.values.contains { $0 > 0 } || !changed.isEmpty
            || !probe.focused.isEmpty || blockedNavigations > 0
        var state: [String: Any] = [
            "event": "state",
            "scrollY": Int(probe.scrollY.rounded()),
            "maxScrollY": max(0, Int((probe.contentHeight - probe.viewportHeight).rounded())),
            "viewportHeight": Int(probe.viewportHeight.rounded()),
            "contentHeight": Int(probe.contentHeight.rounded()),
            "factVisible": probe.factVisible, "factSeen": factSeen,
            "inputs": inputs, "changedControls": changed, "focusedControl": probe.focused,
            "blockedNavigations": blockedNavigations, "unexpected": unexpected,
        ]
        if let reported, reported.isEqual(to: state) { return }
        reported = state as NSDictionary
        sequence += 1
        state["sequence"] = sequence
        emit(state)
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
        emit(["event": "exit", "reason": reason])
        exit(0)
    }
}

/// SplitMix64, so a seed always gives the same page.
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
