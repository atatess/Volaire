import AppKit
import ApplicationServices
import Foundation
import Testing
import VolaireAX
@testable import Volaire

/// Live trials of discovery through a real `AppSession` and `WindowDriver`, against
/// `Tests/Fixtures/DiscoveryApp.swift` launched with random names. It writes only to those child processes.
///
///     swiftc -swift-version 6 -parse-as-library Tests/Fixtures/DiscoveryApp.swift -o <binary>
///     VOLAIRE_TEST_DISCOVERY=1 VOLAIRE_DISCOVERY_BINARY=<absolute binary> swift test --filter DiscoveryLiveTests
///
/// `VOLAIRE_DISCOVERY_BINARY` gets executed, so point it only at a binary you built yourself.
/// The test host needs Accessibility access.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_DISCOVERY"] == "1"))
@MainActor struct DiscoveryLiveTests {
    enum Scenario: String, CaseIterable, Sendable {
        /// The target appears a moment after the second revealer.
        case delayed
        /// The target appears after the first revealer, so the second must stay untouched.
        case early
        case find, missing, duplicate
        /// A second control with the target's name appears a moment after the first.
        case delayedTwin
        /// Revealing the target undoes the first change.
        case revert
        /// A radio button reveals a target radio button in another group.
        case radio
        /// An unrelated label appears just after the target.
        case lateStatus, replaced, context, siblings

        var variant: String? {
            switch self {
            case .delayed, .find: nil
            case .early, .missing, .duplicate, .delayedTwin, .revert, .radio, .lateStatus, .replaced, .context, .siblings: rawValue
            }
        }

        var verb: String {
            switch self {
            case .find: "Find"
            case .radio: "Select"
            case .delayed, .early, .missing, .duplicate, .delayedTwin, .revert, .lateStatus, .replaced, .context, .siblings: "Turn on"
            }
        }

        var fails: Bool { [.duplicate, .delayedTwin, .revert, .context, .replaced].contains(self) }
        var changesTarget: Bool { [.delayed, .early, .radio, .lateStatus, .context, .siblings].contains(self) }
        /// The first control reveals the target, so the second stays untouched.
        var stopsAtFirst: Bool { self == .early || self == .radio }
    }

    @Test(.timeLimit(.minutes(2)), arguments: Scenario.allCases, 1...2)
    func trial(_ scenario: Scenario, round: Int) async throws {
        let app = try Fixture(variant: scenario.variant)
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }

        let item = try await review(session, app, goal: "\(scenario.verb) \(app.target)",
                                    firstRole: [.radio, .siblings].contains(scenario) ? "AXRadioButton" : "AXCheckBox",
                                    secondRole: scenario == .siblings ? "AXRadioButton" : "AXCheckBox")
        let clock = ContinuousClock.now
        session.approve(item)
        try await idle(session)
        print("discovery · \(scenario.rawValue) \(round): idle in \(clock.duration(to: .now))")

        var boxes = [app.first: ["1"], app.second: ["1"], app.decoy: ["0"]]
        var writes = 2
        switch scenario {
        case .delayed, .lateStatus, .context:
            boxes[app.target] = ["1"]
            writes = 3
        case .early, .radio:
            boxes[app.second] = ["0"]
            boxes[app.target] = ["1"]
        case .find:
            boxes[app.target] = ["0"]
        case .missing:
            break
        case .duplicate, .delayedTwin:
            boxes[app.target] = ["0", "0"]
        case .siblings:
            boxes[app.first] = ["0"]
            boxes[app.target] = ["1"]
            writes = 3
        case .replaced:
            boxes[app.second] = ["0"]
            writes = 1
        case .revert:
            boxes[app.first] = ["0"]
            boxes[app.target] = ["0"]
        }
        let expected = Screen(writes: writes, boxes: boxes)
        try await settled(app, expected)

        let outcome = "error: \(session.error ?? "none"), notice: \(session.notice ?? "none")"
        #expect(session.review == nil)
        if scenario.fails {
            #expect(session.error != nil, "\(outcome)")
            #expect(session.frame == nil)
        } else {
            #expect(session.error == nil, "\(outcome)")
            #expect(session.notice != nil, "\(outcome)")
        }

        // One log entry per write the fixture counted, all confirmed unless the run contradicted them.
        let log = session.log
        #expect(log.count == writes, "\(outcome), \(log.map(\.description))")
        #expect(log.allSatisfy { !$0.uncertain })
        if scenario.fails {
            #expect(log.allSatisfy { !$0.verified && $0.lostConfirmation }, "\(log.map(\.status))")
        } else if scenario == .siblings {
            #expect(log.last?.superseded == true)
            #expect(log.dropLast().allSatisfy { $0.verified && !$0.lostConfirmation })
        } else if !scenario.fails {
            #expect(log.allSatisfy { $0.verified && !$0.lostConfirmation }, "\(log.map(\.status))")
        }
        #expect(log.contains { $0.description.contains(app.target) } == scenario.changesTarget)
        #expect(!log.contains { $0.description.contains(app.decoy) })
        if scenario.stopsAtFirst { #expect(!log.contains { $0.description.contains(app.second) }) }

        // An approval is good for one run.
        session.approve(item)
        #expect(!session.busy)
        try await settled(app, expected)
    }

    /// Where the switch that reveals the target sits in the tree, relative to the one that reveals the decoy.
    enum RevealerOrder: String, CaseIterable, Sendable {
        case beforeDecoy, afterDecoy
    }

    /// Nothing is marked. The goal's own words must pick the switch, past an unrelated personal setting.
    @Test(.timeLimit(.minutes(2)), arguments: RevealerOrder.allCases, ["Turn on", "Find"])
    func unmarked(_ order: RevealerOrder, verb: String) async throws {
        let concept = word()
        var other = word()
        while other == concept { other = word() }
        let relevant = "Show \(concept) options"
        let irrelevant = "Show \(other) options"
        let bystander = "Send usage reports"
        let leads = order == .beforeDecoy
        let app = try Fixture(variant: leads ? "unmarkedLead" : "unmarked",
                              first: leads ? relevant : irrelevant, second: leads ? irrelevant : relevant,
                              target: "\(concept) Grid", decoy: "\(other) Grid", bystanders: [bystander])
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }

        try await read(session, app)
        #expect(session.selected.isEmpty)
        session.goal = "\(verb) \(app.target)"
        session.planDiscovery(model: "")
        try await idle(session)

        let item = try #require(
            session.review, "no review. error: \(session.error ?? "none"), notice: \(session.notice ?? "none")")
        guard case let .discovery(plan) = item.content else {
            Issue.record("The review is not a discovery")
            return
        }
        if leads {
            let playback = try #require(session.frame?.windows.first?.elements.first { $0.role == "AXSlider" })
            try await eventually("the unrelated slider to move") {
                try app.sliderValue() != playback.value
            }
        }
        let proposed = plan.candidates.map(\.label)
        #expect(proposed.first == relevant, "\(proposed)")
        #expect(!proposed.contains(bystander), "\(proposed)")
        #expect(!proposed.contains("Publish"), "\(proposed)")
        // Proposing is not permission: nothing is written before the one approval.
        #expect(try app.screen() == app.untouched)
        #expect(session.log.isEmpty)

        session.approve(item)
        try await idle(session)

        let changes = verb != "Find"
        let writes = changes ? 2 : 1
        let expected = Screen(writes: writes, boxes: [
            relevant: ["1"], irrelevant: ["0"], bystander: ["0"], app.target: [changes ? "1" : "0"],
        ])
        try await settled(app, expected)

        let outcome = "error: \(session.error ?? "none"), notice: \(session.notice ?? "none")"
        #expect(session.review == nil, "\(outcome)")
        #expect(session.error == nil, "\(outcome)")
        #expect(session.found?.label == app.target, "\(outcome)")
        let log = session.log
        #expect(log.count == writes, "\(outcome), \(log.map(\.description))")
        #expect(log.allSatisfy { $0.verified && !$0.uncertain && !$0.lostConfirmation }, "\(log.map(\.status))")
        #expect(log.contains { $0.description.contains(relevant) })
        #expect(log.contains { $0.description.contains(app.target) } == changes)
        #expect(!log.contains { $0.description.contains(irrelevant) || $0.description.contains(bystander) })

        // An approval is good for one run.
        session.approve(item)
        #expect(!session.busy)
        try await settled(app, expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopBeforeDispatch() async throws {
        let app = try Fixture()
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }

        let item = try await review(session, app, goal: "Turn on \(app.target)")
        // No suspension between these, so the run is cancelled before its task starts.
        session.approve(item)
        session.stop()
        try await idle(session)

        try await settled(app, app.untouched)
        #expect(session.error != nil)
        #expect(session.log.isEmpty)
        #expect(session.review == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopAfterFirstWrite() async throws {
        let app = try Fixture()
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }

        let item = try await review(session, app, goal: "Turn on \(app.target)")
        session.approve(item)
        try await eventually("the first write") {
            if try app.screen().writes > 0 { return true }
            try #require(session.busy, "The run ended without writing: \(session.error ?? session.notice ?? "")")
            return false
        }
        session.stop()
        try await idle(session)
        try await Task.sleep(for: .milliseconds(400))

        // The second revealer may already have been dispatched. The target must not have been.
        let screen = try app.screen()
        #expect((1...2).contains(screen.writes), "\(screen)")
        #expect(screen.boxes[app.first] == ["1"])
        #expect(screen.boxes[app.decoy] == ["0"])
        #expect(screen.boxes[app.target, default: ["0"]] == ["0"], "\(screen)")
        #expect(session.error != nil)
    }

    // MARK: - Tabs, read only

    /// A preference inside a tab pane is not navigation just because a tab group holds it.
    @Test(.timeLimit(.minutes(1)))
    func tabPanePreference() async throws {
        let app = try Fixture(variant: "tabView")
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }
        try await open(session, app, waitingFor: app.target)

        // Read without the reader under test: two real tabs, and the pair nested in their tab group.
        let radios = try app.radios()
        for label in [app.first, app.second, app.target, app.decoy] {
            let matches = radios.filter { $0.label == label }
            try #require(matches.count == 1 && matches[0].inTabs, "\(radios)")
            #expect((matches[0].subrole == "AXTabButton") == [app.first, app.second].contains(label), "\(radios)")
        }

        let frame = try #require(session.frame)
        let pair = frame.controls.filter { [app.target, app.decoy].contains($0.label) && $0.role == "AXRadioButton" }
        try #require(pair.count == 2, "\(frame.controls.map(\.label))")
        #expect(pair.allSatisfy { !$0.navigationRadio })
        // Still an ordinary usable control, so leaving it out below is not a blanket exclusion.
        let preference = try #require(frame.targets.first { $0.label == app.target })
        #expect(preference.allowsAutomatic && preference.allowsSequence)

        let proposed = try proposals(.discover, goal: "Find \(word()) \(word())", in: frame)
        #expect(Set(proposed.map(\.id)).isDisjoint(with: pair.map(\.id)), "\(proposed.map(\.label))")

        #expect(session.selected.isEmpty)
        #expect(session.log.isEmpty)
        #expect(try app.screen() == app.untouched)
    }

    /// Native window tabs are documents. Naming one, however plainly, does not make it an automatic choice.
    @Test(.timeLimit(.minutes(1)))
    func documentTabs() async throws {
        let app = try Fixture(variant: "windowTabs")
        defer { app.stop() }
        let session = AppSession()
        defer { session.stop() }
        try await open(session, app, waitingFor: app.first)

        let radios = try app.radios()
        for label in [app.title, app.target] {
            let matches = radios.filter { $0.label == label }
            try #require(matches.count == 1 && matches[0].inTabs && matches[0].subrole == "AXTabButton",
                         "\(radios)")
        }

        let frame = try #require(session.frame)
        #expect(frame.windows.map(\.windowTitle) == [app.title])
        let tabs = frame.controls.filter { [app.title, app.target].contains($0.label) && $0.role == "AXRadioButton" }
        // The independent AX read above proves both titles exist. Some
        // AppKit versions omit these buttons from actionable bindings.
        try #require(frame.targets.contains { $0.label == app.first })
        #expect(tabs.allSatisfy { !$0.allowsAutomatic })
        let titles = frame.windows.flatMap(\.elements).filter { $0.role == "AXRadioButton" }
        #expect(Set(titles.map(\.label)) == [app.title, app.target])

        for label in [app.target, app.title] {
            let goals = ["Find \(word()) \(word())", "Find \(label)",
                         "Please select the \(label) tab", "Could you switch to \(label) for me?"]
            for purpose in [AutomaticControls.Purpose.discover, .sequence, .single] {
                for goal in goals {
                    if purpose == .discover && frame.windows.contains(where: { $0.truncated }) {
                        // Some system tab bars yield an incomplete AX read.
                        // That must block all searches before approval.
                        #expect(throws: (any Error).self) {
                            try AutomaticControls.propose(.discover, goal: goal, in: frame)
                        }
                        continue
                    }
                    let proposed = try proposals(purpose, goal: goal, in: frame)
                    #expect(Set(proposed.map(\.label)).isDisjoint(with: [app.title, app.target]),
                            "\(purpose) · \(goal): \(proposed.map(\.label))")
                }
            }
        }

        #expect(session.selected.isEmpty)
        #expect(session.log.isEmpty)
        #expect(try app.screen() == app.untouched)
    }

    /// The local shortlist with nothing marked. Having nothing to offer is an answer; other errors are not.
    private func proposals(_ purpose: AutomaticControls.Purpose, goal: String,
                           in frame: WorkspaceFrame) throws -> [WindowTarget] {
        do {
            return try AutomaticControls.propose(purpose, goal: goal, in: frame, hosted: false)
        } catch AutomaticControls.Problem.none, AutomaticControls.Problem.manual {
            return []
        }
    }

    // MARK: - Session

    /// Launches the fixture and reads it into a fresh session, with nothing marked.
    private func read(_ session: AppSession, _ app: Fixture) async throws {
        try await open(session, app, waitingFor: app.second)
        #expect(!session.targets.contains { $0.label == app.target || $0.label == app.decoy })
    }

    private func open(_ session: AppSession, _ app: Fixture, waitingFor label: String) async throws {
        try #require(WindowReader.trusted, "The test host needs Accessibility access")
        try app.process.run()
        var found: AppChoice?
        try await eventually("the fixture to start") {
            found = WindowReader.applications().first { $0.id == app.process.processIdentifier }
            return found != nil && (try? app.screen()) == app.untouched
        }
        let choice = try #require(found)

        // AppKit can expose the window during its opening animation. Start
        // the review only after launch has settled, never retry an approval.
        try await Task.sleep(for: .milliseconds(250))
        try #require(try app.screen() == app.untouched)
        session.setScope([choice])
        try await idle(session)
        for _ in 0..<20 where !session.targets.contains(where: { $0.label == label }) {
            try await Task.sleep(for: .milliseconds(100))
            session.refresh()
            try await idle(session)
        }
        try #require(session.error == nil, "\(session.error ?? "")")
    }

    /// Reads the fixture into a fresh session and returns its discovery review, having written nothing.
    private func review(_ session: AppSession, _ app: Fixture, goal: String,
                        firstRole: String = "AXCheckBox", secondRole: String = "AXCheckBox") async throws -> AppReview {
        try await read(session, app)

        let revealers = try [(app.first, firstRole), (app.second, secondRole)].map { label, role in
            let matches = session.targets.filter { $0.label == label && $0.role == role }
            try #require(matches.count == 1, "expected one \(role) named \(label)")
            return matches[0].id
        }
        session.selected = Set(revealers)
        session.goal = goal
        session.planDiscovery(model: "")
        try await idle(session)

        let item = try #require(
            session.review, "no review. error: \(session.error ?? "none"), notice: \(session.notice ?? "none")")
        guard case let .discovery(plan) = item.content else {
            Issue.record("The review is not a discovery")
            throw Failure(what: "a discovery review")
        }
        // Only the marked controls, in the window's order. The early trial depends on it.
        try #require(plan.candidates.map(\.id) == revealers, "\(plan.candidates.map(\.label))")
        #expect(try app.screen() == app.untouched)
        #expect(session.log.isEmpty)
        return item
    }

    private func idle(_ session: AppSession) async throws {
        try await eventually("the session to be idle") { !session.busy }
    }

    /// Waits past the fixture's delayed reveal, so a late write or control can't go unnoticed.
    private func settled(_ app: Fixture, _ expected: Screen) async throws {
        try await Task.sleep(for: .milliseconds(400))
        #expect(try app.screen() == expected)
    }

    private func eventually(_ what: String, _ condition: @MainActor () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private struct Failure: Error {
    let what: String
}

// MARK: - Fixture process and independent readback

private struct Screen: Equatable {
    var writes: Int
    /// Every checkbox and radio button by label. A list, so duplicates show up.
    var boxes: [String: [String]]
}

/// One copy of the fixture in its own minimal application bundle, with random identity and labels.
@MainActor private final class Fixture {
    let first, second, target, decoy: String
    let title = "Window \(word())"
    private let variant: String?
    /// Checkboxes the variant shows from the start besides the two switches.
    private let bystanders: [String]
    let process = Process()
    private let directory: URL

    var untouched: Screen {
        var boxes = Dictionary(uniqueKeysWithValues: ([first, second] + bystanders).map { ($0, ["0"]) })
        switch variant {
        case "tabView":
            // Two tabs and the selected pane's preference pair, with no switches.
            boxes = [first: ["1"], second: ["0"], target: ["0"], decoy: ["1"]]
        case "windowTabs":
            boxes[title] = ["1"]
            // An inactive native document tab has an absent AXValue here.
            boxes[target] = [""]
        default:
            break
        }
        return Screen(writes: 0, boxes: boxes)
    }

    init(variant: String? = nil, first: String = "Panel \(word())", second: String = "Layout \(word())",
         target: String = "Grid \(word())", decoy: String = "Ruler \(word())", bystanders: [String] = []) throws {
        self.variant = variant
        self.first = first
        self.second = second
        self.target = target
        self.decoy = decoy
        self.bystanders = bystanders
        let files = FileManager.default
        let path = ProcessInfo.processInfo.environment["VOLAIRE_DISCOVERY_BINARY"] ?? ""
        var isDirectory: ObjCBool = false
        let usable = path.hasPrefix("/") && files.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
        try #require(usable, "VOLAIRE_DISCOVERY_BINARY must be the absolute path of the compiled fixture")

        directory = files.temporaryDirectory.appendingPathComponent("volaire-discovery-\(UUID().uuidString)")
        let name = "Discovery \(word())"
        let executable = "discovery-\(word())"
        let contents = directory.appendingPathComponent("\(name).app/Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        try files.createDirectory(at: macOS, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let copy = macOS.appendingPathComponent(executable)
        try files.copyItem(at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), to: copy)
        let info: [String: Any] = [
            "CFBundleDisplayName": name, "CFBundleName": name, "CFBundleExecutable": executable,
            "CFBundleIdentifier": "dev.volaire.fixture.\(word())\(word())", "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0", "NSPrincipalClass": "NSApplication",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        process.executableURL = copy
        process.arguments = [title, first, second, target, decoy] + (variant.map { [$0] } ?? [])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    /// Signals only this child, then removes its bundle.
    func stop() {
        if process.isRunning {
            process.terminate()
            for _ in 0..<100 where process.isRunning { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Walks this child's one window without the reader or driver under test.
    func screen() throws -> Screen {
        var writes: Int?
        var boxes: [String: [String]] = [:]
        try walk { node, role, _ in
            switch role {
            case "AXCheckBox", "AXRadioButton":
                boxes[Self.text(node, kAXTitleAttribute), default: []].append(Self.text(node, kAXValueAttribute))
            case "AXStaticText":
                let value = Self.text(node, kAXValueAttribute)
                if value.hasPrefix("Writes ") { writes = Int(value.dropFirst(7)) }
            default:
                break
            }
        }
        guard let writes else { throw Failure(what: "the fixture's write count") }
        return Screen(writes: writes, boxes: boxes)
    }

    func sliderValue() throws -> String {
        var value: String?
        try walk { node, role, _ in
            if role == "AXSlider" { value = Self.text(node, kAXValueAttribute) }
        }
        return try #require(value)
    }

    /// Each radio button as the app exposes it, and whether a tab group holds it.
    func radios() throws -> [(label: String, subrole: String, inTabs: Bool)] {
        var found: [(label: String, subrole: String, inTabs: Bool)] = []
        try walk { node, role, inTabs in
            guard role == "AXRadioButton" else { return }
            found.append((Self.text(node, kAXTitleAttribute), Self.text(node, kAXSubroleAttribute), inTabs))
        }
        return found
    }

    private func walk(_ visit: (_ node: AXUIElement, _ role: String, _ inTabs: Bool) -> Void) throws {
        let app = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let windows = Self.copy(app, kAXWindowsAttribute) as? [AXUIElement], windows.count == 1 else {
            throw Failure(what: "the fixture's window")
        }
        var queue = windows.map { (node: $0, inTabs: false) }
        var index = 0
        while index < queue.count, index < 100 {
            let (node, inTabs) = queue[index]
            index += 1
            AXUIElementSetMessagingTimeout(node, 0.5)
            let role = Self.text(node, kAXRoleAttribute)
            visit(node, role, inTabs)
            let children = Self.copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            queue += children.map { (node: $0, inTabs: inTabs || role == "AXTabGroup") }
        }
    }

    private static func copy(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
    }

    private static func text(_ node: AXUIElement, _ key: String) -> String {
        switch copy(node, key) {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }
}

/// Vowel-free, so a random label can't spell a word that redaction or the goal check treats specially.
private func word() -> String {
    String((0..<6).map { _ in "bcdfghjkmnpqrstvwxz".randomElement()! })
}
