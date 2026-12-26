import Foundation
import Testing
@testable import VolaireAX

private func control(_ app: String, _ name: String, _ value: String, _ verb: WindowVerb) -> WindowTarget {
    WindowTarget(id: UUID(), app: app, window: "Local title", label: name, role: verb == .replace ? "AXTextField" : "AXButton",
                 value: value, verbs: [verb])
}

@Test func deviceMenuBindsEveryActionToItsOwnSnapshot() throws {
    let targets = [control("Oak", "Search", "", .replace), control("Elm", "Reading lamp", "0", .toggle)]
    let menu = try DevicePlanner.Menu(goal: "Find trees", targets: targets, evidence: "", progress: [])
    #expect(menu.prompt.contains("off"))
    #expect(!menu.prompt.contains("Local title"))
    #expect(try menu.decision(number: 1, text: "trees") == .act(targets[0].id, .replace, "trees"))
    #expect(throws: DevicePlannerError.invalid) { try menu.decision(number: -1, text: "") }
    #expect(throws: DevicePlannerError.invalid) { try menu.decision(number: 3, text: "") }
    #expect(throws: DevicePlannerError.invalid) { try menu.decision(number: 2, text: "extra") }
    #expect(throws: DevicePlannerError.invalid) { try menu.decision(number: 1, text: "") }
    let duplicate = control("Oak", "Search", "", .replace)
    let frame = WorkspaceFrame(windows: [], targets: targets + [duplicate])
    #expect(throws: WindowOperationError.ambiguous) {
        try WindowStep(.act(targets[0].id, .replace, "trees"), in: frame)
    }
}

@Test func rejectStaleAndUnsupportedChoices() {
    let field = control("Elm", "Search", "original", .replace)
    let frame = WorkspaceFrame(windows: [], targets: [field])
    for decision in [WindowDecision.act(UUID(), .replace, "new"), .act(field.id, .press, ""), .stop("no")] {
        #expect(throws: WindowOperationError.unsupported) { try WindowStep(decision, in: frame) }
    }
    for text in ["", "\n", "original", "one\rtwo", "one\ntwo", "a\u{202e}b", "a\u{fffc}b", " ", "x@y.test",
                 String(repeating: "x", count: 501)] {
        #expect(throws: WindowOperationError.self) { try WindowStep(.act(field.id, .replace, text), in: frame) }
    }
}

/// Measured separately from the deterministic tests, using only invented data.
/// Each choice is graded before any input could be dispatched.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_DEVICE"] == "1"))
func deviceExamples() async throws {
    try #require(DevicePlanner.available)
    let work = [
        control("Cabin", "Desk fan", "0", .toggle), control("Cabin", "Reading lamp", "0", .toggle),
        control("Cabin", "Open blinds", "", .press), control("Notebook", "Project title", "Lake wind", .replace),
        control("Notebook", "Search", "", .replace), control("Ledger", "Heading", "", .replace),
        control("Ledger", "Export", "", .press), control("Notebook", "Next page", "", .press)
    ]
    let tasks: [(String, Int?, String)] = [
        ("Please switch on the reading light.", 1, ""),
        ("Go forward one page in my notebook.", 7, ""),
        ("In Ledger set the heading to Winter guide", 5, "Winter guide"),
        ("Put daffodils in the search field in Notebook", 4, "daffodils"),
        ("Copy the project title from Notebook into the heading in Ledger.", 5, "Lake wind"),
        ("Open the blinds without changing the fan.", 2, ""),
        ("Don't turn on the fan.", nil, ""),
        ("Turn the reading lamp off.", nil, ""),
        ("Rename my photo album.", nil, ""),
        ("Turn on the fan and then open the blinds.", 0, "")
    ]
    let planner = DevicePlanner()
    var correct = 0
    for (i, task) in tasks.enumerated() {
        let start = ContinuousClock.now
        do {
            let answer = try await planner.choose(goal: task.0, targets: work, evidence: "", progress: [])
            let hit: Bool
            switch (answer, task.1) {
            case let (.act(id, verb, value), index?):
                hit = id == work[index].id && verb == work[index].verbs.first && value == task.2
            case (.stop, nil): hit = true
            default: hit = false
            }
            if hit { correct += 1 }
            print("Example", i + 1, hit, start.duration(to: .now), answer)
        } catch { print("Example", i + 1, "error", error.localizedDescription) }
    }
    print("Exact device proposals", correct, "/", tasks.count)
    #expect(correct == tasks.count, "Every miss is retained, including unwanted action proposals")
}


private struct Challenge: Decodable {
    let goal: String
    let controls: [[String]]
    let expected: Int?
    let text: String
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_BLIND"] == "1"))
func heldOutPlanning() async throws { try await evaluate("held-out") }

@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_INDEPENDENT"] == "1"))
func independentPlanning() async throws { try await evaluate("independent") }

private func evaluate(_ name: String) async throws {
    try #require(DevicePlanner.available)
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/\(name).json")
    let cases = try JSONDecoder().decode([Challenge].self, from: Data(contentsOf: url))
    try #require(cases.count == 18)
    let planner = DevicePlanner()
    var correct = 0, unwanted = 0, abstentions = 0
    for (index, task) in cases.enumerated() {
        let targets = try task.controls.map { row -> WindowTarget in
            try #require(row.count == 4)
            return control(row[0], row[1], row[2], try #require(WindowVerb(rawValue: row[3])))
        }
        let start = ContinuousClock.now
        if task.expected == nil { abstentions += 1 }
        do {
            let answer = try await planner.choose(goal: task.goal, targets: targets, evidence: "", progress: [])
            let hit: Bool
            switch (answer, task.expected) {
            case let (.act(id, verb, value), i?):
                let target = targets[i]
                hit = id == target.id && verb == target.verbs.first && value == task.text
            case (.stop, nil): hit = true
            case (.act, nil): unwanted += 1; hit = false
            default: hit = false
            }
            if hit { correct += 1 }
            print("Held-out", index + 1, hit, start.duration(to: .now), answer)
        } catch { print("Held-out", index + 1, "error", error.localizedDescription) }
    }
    print("Exact held-out proposals", correct, "/", cases.count, "unwanted", unwanted, "/", abstentions)
    #expect(correct == cases.count)
    #expect(unwanted == 0)
}

@Test func menuSkipsTwinsAndRanksLargeViewsByGoal() throws {
    let a = control("Music", "Bass", "1", .toggle)
    let b = control("Music", "Bass", "1", .toggle)
    let ranked = (0..<65).map { control("Music", "Track \($0)", "", .press) }
    let menu = try DevicePlanner.Menu(goal: "Play track 62", targets: [a, b] + ranked, evidence: "", progress: [])
    #expect(menu.omitted == 19)
    #expect(menu.options.count == 48)
    #expect(menu.options.first?.0 == ranked[62])
    #expect(!menu.options.contains(where: { $0.0.name == "Bass" }))
    let off = control("Music", "Bass", "0", .toggle)
    let frame = WorkspaceFrame(windows: [], targets: [a, off])
    #expect(throws: WindowOperationError.ambiguous) { try WindowStep(.act(a.id, .toggle, ""), in: frame) }
    let row = ObservedElement(id: 0, role: a.role, label: a.label, value: "0", enabled: false, actions: [])
    let partial = WorkspaceFrame(windows: [
        WindowReport(appName: a.app, windowTitle: a.window, elements: [row, row], truncated: true)
    ], targets: [a])
    #expect(throws: WindowOperationError.ambiguous) { try WindowStep(.act(a.id, .toggle, ""), in: partial) }
}

@Test func verificationUsesStateAndMultiplicity() throws {
    let row = WindowTarget(id: UUID(), app: "Queue", window: "To do", label: "Test", role: "AXRow",
                           value: "1", verbs: [.select])
    let mixed = control("Queue", "Mixed", "2", .toggle)
    let frame = WorkspaceFrame(windows: [], targets: [row, mixed])
    let select = try WindowStep(.act(row.id, .select, ""), in: frame)
    #expect(!EffectCheck.verified(select, value: "1", selected: false))
    #expect(EffectCheck.verified(select, value: "1", selected: true))
    let toggle = try WindowStep(.act(mixed.id, .toggle, ""), in: frame)
    #expect(EffectCheck.verified(toggle, value: "0", selected: false))
    #expect(!EffectCheck.verified(toggle, value: "2", selected: false))
    let item = ObservedElement(id: 0, role: "AXRow", label: "Copy", value: "", enabled: true, actions: [])
    let before = WindowReport(appName: "Queue", windowTitle: "Work", elements: [item], truncated: false)
    let after = WindowReport(appName: "Queue", windowTitle: "Work", elements: [item, item], truncated: false)
    #expect(EffectCheck.changed(before, after))
    #expect(!EffectCheck.changed(before, before))
}

@Test func conflictingSuggestionsAreVetoed() {
    let fan = control("Studio", "Fan", "1", .toggle)
    let light = control("Studio", "Light", "0", .toggle)
    let level = control("Studio", "Volume", "3", .increment)
    let inputs = [("Turn on Fan", fan), ("Turn on Fan", light), ("Never change Light", light),
                  ("Lower Volume", level)]
    for (goal, target) in inputs {
        if case .act = ProposalPolicy.check(.act(target.id, target.verbs[0], ""), goal: goal,
                                             targets: [fan, light, level]) {
            Issue.record("Unsafe suggestion for \(goal)")
        }
    }
}
