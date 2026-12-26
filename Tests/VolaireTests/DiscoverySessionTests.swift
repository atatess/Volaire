import Foundation
import Testing
import VolaireAX
@testable import Volaire

/// One fictional window. A marked revealer shows "Grid", which can then be turned on.
private actor HiddenDriver: DiscoveryDriving, AutomaticRequestChecking {
    private enum Stage { case hidden, revealed, on }

    private var stage = Stage.hidden
    private var issued: WorkspaceFrame?
    private var stale = false
    private var failAt: Int?
    private var pauseAfterReveal = false
    private var gate: CheckedContinuation<Void, Never>?
    private var expanded = false
    /// The exact controls handed to each check before a request.
    private(set) var checks = [[WindowTarget]]()
    /// Every step that got past `.checking`, so every step that could have reached the app.
    private(set) var writes = [WindowStep]()
    private(set) var runs = 0

    var paused: Bool { gate != nil }
    func makeStale() { stale = true }
    func fail(at index: Int?) { failAt = index }
    func pause() { pauseAfterReveal = true }
    func resume() { gate?.resume(); gate = nil }
    func hideAgain() { stage = .hidden }
    func expandAdvanced() { expanded = true }

    private static let ids = (layout: UUID(), advanced: UUID(), diagnostics: UUID(), publish: UUID(), grid: UUID())

    private func issue() -> WorkspaceFrame {
        func target(_ id: UUID, _ label: String, _ role: String, _ value: String,
                    _ verbs: [WindowVerb]) -> WindowTarget {
            WindowTarget(id: id, app: "Atlas", window: "Private", label: label, role: role,
                         value: value, verbs: verbs)
        }
        var targets = [
            target(Self.ids.layout, "Layout", "AXCheckBox", stage == .hidden ? "0" : "1", [.toggle]),
            target(Self.ids.advanced, "Advanced", "AXDisclosureTriangle", expanded ? "1" : "0", [.press]),
            target(Self.ids.diagnostics, "Diagnostics", "AXCheckBox", "0", [.toggle]),
            target(Self.ids.publish, "Publish", "AXButton", "", [.press]),
        ]
        if stage != .hidden {
            targets.append(target(Self.ids.grid, "Grid", "AXCheckBox", stage == .on ? "1" : "0", [.toggle]))
        }
        let elements = targets.enumerated().map { index, row in
            ObservedElement(id: index, role: row.role, label: row.label, value: row.value,
                            enabled: true, actions: ["AXPress"])
        }
        let report = WindowReport(appName: "Atlas", windowTitle: "Private", elements: elements, truncated: false)
        let frame = WorkspaceFrame(windows: [report], targets: targets)
        issued = frame
        return frame
    }

    func clear() {}
    func read(_ apps: [AppChoice]) -> WorkspaceFrame { issue() }

    func perform(_ step: WindowStep) throws -> WindowReceipt {
        Issue.record("Unexpected single-step dispatch")
        throw WindowOperationError.unsupported
    }

    func checkAutomatic(_ targets: [WindowTarget], frameID: UUID) throws {
        try checkDiscovery(targets, frameID: frameID)
    }

    func checkDiscovery(_ targets: [WindowTarget], frameID: UUID) throws {
        checks.append(targets)
        guard !stale, let issued, frameID == issued.id, targets.allSatisfy(issued.targets.contains) else {
            throw WindowOperationError.stale
        }
    }

    func discover(_ plan: DiscoveryPlan,
                  progress: @MainActor @Sendable (DiscoveryEvent) throws -> Void) async throws -> DiscoveryResult {
        runs += 1
        guard let before = issued, plan.frameID == before.id, let first = plan.candidates.first else {
            throw WindowOperationError.stale
        }
        let reveal = try WindowStep(.act(first.id, first.verbs[0], ""), in: before)
        try await write(reveal, reaching: .revealed, progress: progress)
        if pauseAfterReveal {
            pauseAfterReveal = false
            await withCheckedContinuation { gate = $0 }
        }
        var frame = issue()
        if plan.goal.intent != .find {
            guard let grid = frame.targets.first(where: { $0.label == plan.goal.label }) else {
                throw WindowOperationError.stale
            }
            let change = try WindowStep(.act(grid.id, .toggle, ""), in: frame)
            try await write(change, reaching: .on, progress: progress)
            frame = issue()
        }
        return DiscoveryResult(frame: frame, found: frame.targets.first { $0.label == plan.goal.label })
    }

    private func write(_ step: WindowStep, reaching next: Stage,
                       progress: @MainActor @Sendable (DiscoveryEvent) throws -> Void) async throws {
        try Task.checkCancellation()
        try await progress(.checking(step))
        let index = writes.count
        writes.append(step)
        if index == failAt { throw WindowOperationError.uncertain }
        stage = next
        try await progress(.verified(step, .milliseconds(5)))
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiscoverySessionTests {
    private let request = "Please turn on Grid, it is probably under the advanced options"

    private func idle(_ session: AppSession) async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func setup(goal: String = "Turn on Grid") async throws -> (AppSession, HiddenDriver) {
        let driver = HiddenDriver()
        let session = AppSession(driver: driver)
        session.setScope([AppChoice(id: 1, name: "Atlas", bundleID: "test.a")])
        try await idle(session)
        mark(session)
        session.goal = goal
        return (session, driver)
    }

    private func mark(_ session: AppSession) {
        session.selected = Set(session.targets.filter { ["Layout", "Advanced"].contains($0.label) }.map(\.id))
    }

    private func plan(_ session: AppSession, model: String = "") async throws {
        session.planDiscovery(model: model)
        try await idle(session)
    }

    private func signedIn(_ provider: FictionalPlan) async throws -> Studio {
        let studio = Studio(connection: provider)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        return studio
    }

    /// A search for Grid that tries the revealers in the reverse of the order offered.
    private static func search(_ input: String, destination: String = "Grid",
                               intent: String = "turnOn") throws -> String {
        let line = try #require(input.split(separator: "\n").last)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let ticket = try #require(payload["ticket"] as? String)
        let rows = try #require(payload["revealers"] as? [[Any]])
        let numbers = rows.compactMap { $0.first as? Int }.reversed()
        let data = try JSONSerialization.data(
            withJSONObject: ["search", ticket, destination, intent, Array(numbers)] as [Any])
        return String(decoding: data, as: UTF8.self)
    }

    private func hostedReview(_ provider: FictionalPlan) async throws
        -> (AppSession, HiddenDriver, Studio, AppReview) {
        let (session, driver) = try await setup(goal: request)
        let studio = try await signedIn(provider)
        session.hosted = true
        try await plan(session, model: studio.model)
        return (session, driver, studio, try #require(session.review))
    }

    @Test func localReviewRunsOnce() async throws {
        let (session, driver) = try await setup()
        try await plan(session)
        let review = try #require(session.review)
        #expect(review.request == nil && !review.fromPlan)
        guard case let .discovery(search) = review.content else { throw WindowOperationError.unsupported }
        #expect(search.candidates.map(\.label) == ["Layout", "Advanced"])
        #expect(search.goal.label == "Grid" && search.goal.intent == .turnOn)
        #expect(await driver.writes.isEmpty)

        session.approve(review)
        session.approve(review)
        try await idle(session)
        session.approve(review)
        try await idle(session)
        #expect(await driver.runs == 1)
        #expect(await driver.writes.map(\.target.name) == ["Layout", "Grid"])
        #expect(session.log.count == 2 && session.log.allSatisfy { $0.verified && !$0.uncertain })
        #expect(session.review == nil && session.error == nil && session.notice != nil)
    }

    @Test(arguments: ["stale", "changed marks", "wrong number", "success"])
    func automaticOneStep(_ scenario: String) async throws {
        let (session, driver) = try await setup(goal: "Please turn on Layout")
        let provider = FictionalPlan()
        provider.answer = { try FictionalPlan.reply($0, choice: scenario == "wrong number" ? 2 : 1, verb: "toggle", text: "") }
        let studio = try await signedIn(provider)
        session.hosted = true
        session.selected = []
        session.suggest(model: studio.model)
        let request = try #require(session.review)
        #expect(request.offered.map(\.label) == ["Layout"] && request.automatic)
        #expect(request.request?.text.contains("Diagnostics") == false)
        if scenario == "stale" { await driver.makeStale() }
        if scenario == "changed marks" { session.selected = [try #require(request.offered.first?.id)] }
        session.send(request, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.writes.isEmpty)
        #expect(await driver.checks == (scenario == "changed marks" ? [] : [request.offered]))
        #expect(provider.prompts.count == (["success", "wrong number"].contains(scenario) ? 1 : 0))
        if scenario == "success" {
            guard case let .action(step, _) = session.review?.content else {
                Issue.record("Missing action review")
                return
            }
            #expect(step.target == request.offered.first)
        } else {
            #expect(session.review == nil)
        }
    }

    @Test(arguments: [true, false])
    func findFromAutopilot(visible: Bool) async throws {
        let (session, driver) = try await setup(goal: visible ? "Find Layout" : "Find Grid")
        session.selected = []
        session.hosted = visible
        session.planSequence(model: "")
        if visible {
            #expect(session.review == nil && session.found?.label == "Layout")
        } else {
            #expect(session.review?.offered.map(\.label) == ["Advanced"])
        }
        #expect(await driver.writes.isEmpty)
    }

    @Test(arguments: ["Where is the Layout in Atlas?", "Locate Layout?", "Can you find the Layout?"])
    func visibleFindSkipsTheRequest(goal: String) async throws {
        let (session, driver) = try await setup(goal: goal)
        session.selected = []
        session.hosted = true
        session.planSequence(model: "unused")
        #expect(session.found?.label == "Layout")
        #expect(session.review == nil && session.error == nil)
        #expect(await driver.writes.isEmpty)
    }

    @Test func oneStepFindNeverOffersAToggle() async throws {
        let (session, driver) = try await setup(goal: "Find the Layout")
        session.selected = []
        session.hosted = true
        session.suggest(model: "unused")
        #expect(session.found?.label == "Layout")
        #expect(session.review == nil && session.error == nil)
        #expect(await driver.writes.isEmpty)
    }

    @Test func singleStepAlreadyMatchesAndVisibleChangeUsesAutopilot() async throws {
        let (session, driver) = try await setup(goal: "Please turn off Layout")
        session.selected = []
        session.hosted = true
        session.suggest(model: "unused")
        #expect(session.review == nil && session.notice?.contains("Nothing was sent") == true)
        session.goal = "Can you find the Layout checkbox and turn it on?"
        session.planSequence(model: "unused")
        guard case .sequenceRequest = session.review?.content else {
            Issue.record("Visible change should not use Discover")
            return
        }
        #expect(session.review?.offered.map(\.label) == ["Layout"])
        #expect(await driver.writes.isEmpty)
    }

    @Test func noMarksOffersOnlyLocalClosedSections() async throws {
        let (session, _) = try await setup(goal: "Find Grid.")
        session.selected = []
        try await plan(session)
        let review = try #require(session.review)
        guard case let .discovery(search) = review.content else { throw WindowOperationError.unsupported }
        #expect(search.candidates.map(\.label) == ["Advanced"])
        #expect(search.goal.label == "Grid")
    }

    @Test func visibleDestinationRefusedBeforeRequest() async throws {
        let (session, driver) = try await setup(goal: "Find Diagnostics.")
        session.hosted = true
        try await plan(session, model: "example-model")
        #expect(session.review == nil && session.error != nil)
        #expect(await driver.writes.isEmpty)
    }

    @Test func findOnlyUsesTheRevealer() async throws {
        let (session, driver) = try await setup(goal: "Find Grid")
        try await plan(session)
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(await driver.writes.map(\.target.name) == ["Layout"])
        #expect(session.error == nil && session.notice != nil)
    }

    @Test func editedGoalRetiresTheLocalReview() async throws {
        let (session, driver) = try await setup()
        try await plan(session)
        let review = try #require(session.review)
        session.goal = "Find Grid"
        #expect(session.review == nil)
        session.approve(review)
        try await idle(session)
        #expect(await driver.runs == 0)
    }

    @Test func changedMarksRefuseTheReview() async throws {
        let (session, driver) = try await setup()
        try await plan(session)
        let review = try #require(session.review)
        session.selected = [session.targets[0].id]
        session.approve(review)
        try await idle(session)
        #expect(await driver.runs == 0)
        #expect(session.error != nil && session.review == nil)
    }

    @Test func oneReviewedRequestSharesOnlyMarkedControls() async throws {
        let provider = FictionalPlan()
        provider.answer = { try Self.search($0) }
        let (session, driver, studio, review) = try await hostedReview(provider)
        guard case let .discoveryRequest(prompt, model) = review.content else {
            throw WindowOperationError.unsupported
        }
        #expect(model == studio.model && review.request?.text == prompt.text)
        #expect(prompt.text.contains("Layout") && prompt.text.contains("Advanced"))
        for hidden in ["Diagnostics", "Publish", "Private"] { #expect(!prompt.text.contains(hidden)) }
        #expect(provider.prompts.isEmpty)

        session.send(review, usage: .pending, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review?.id == review.id)

        session.send(review, usage: .allowCredits, via: studio)
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(provider.prompts == [prompt.text])
        #expect(await driver.writes.isEmpty)

        let proposal = try #require(session.review)
        #expect(proposal.fromPlan && proposal.request == nil)
        guard case let .discovery(search) = proposal.content else { throw WindowOperationError.unsupported }
        #expect(search.candidates.map(\.label) == ["Advanced", "Layout"])
        session.send(review, usage: .allowCredits, via: studio)
        session.send(proposal, usage: .allowCredits, via: studio)
        #expect(session.review?.id == proposal.id)

        session.approve(proposal)
        session.approve(proposal)
        try await idle(session)
        session.approve(proposal)
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.runs == 1)
        #expect(await driver.writes.map(\.target.name) == ["Advanced", "Grid"])
        #expect(provider.prompts.count == 1)
    }

    @Test(arguments: ["run", "stale", "goal", "marks"])
    func unmarkedRequestFreezesOnlyTheNamedSection(outcome: String) async throws {
        let (session, driver) = try await setup(goal: "Could you find Grid under Advanced?")
        session.selected = []
        let provider = FictionalPlan()
        provider.answer = { try Self.search($0, intent: "find") }
        let studio = try await signedIn(provider)
        session.hosted = true
        try await plan(session, model: studio.model)

        let review = try #require(session.review)
        let advanced = try #require(session.targets.first { $0.label == "Advanced" })
        #expect(review.offered == [advanced])
        #expect(review.selection.isEmpty && session.selected.isEmpty)
        guard case let .discoveryRequest(prompt, model) = review.content else {
            throw WindowOperationError.unsupported
        }
        #expect(model == studio.model && review.request?.text == prompt.text)
        let line = try #require(prompt.text.split(separator: "\n").last)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let rows = try #require(payload["revealers"] as? [[Any]])
        #expect(rows.compactMap { $0[1] as? String } == ["Advanced"])
        for unrelated in ["Layout", "Diagnostics", "Publish", "Private"] { #expect(!prompt.text.contains(unrelated)) }
        session.send(review, usage: .pending, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review?.id == review.id)

        switch outcome {
        case "stale": await driver.makeStale()
        case "goal": session.goal = "Please find Grid under Advanced"
        case "marks": session.selected = [advanced.id]
        default: break
        }
        session.send(review, usage: .allowCredits, via: studio)
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.writes.isEmpty)
        guard outcome == "run" else {
            #expect(provider.prompts.isEmpty && session.review == nil)
            if outcome == "stale" {
                #expect(session.notice?.contains("Nothing was sent") == true)
                #expect(await driver.checks == [[advanced]])
            }
            if outcome == "marks" { #expect(session.error != nil) }
            return
        }
        #expect(provider.prompts == [prompt.text])
        #expect(await driver.checks == [[advanced]])
        #expect(session.selected.isEmpty)

        let proposal = try #require(session.review)
        #expect(proposal.fromPlan && proposal.request == nil && proposal.selection.isEmpty)
        guard case let .discovery(search) = proposal.content else { throw WindowOperationError.unsupported }
        #expect(search.candidates == [advanced])
        #expect(search.goal.label == "Grid" && search.goal.intent == .find)
        session.send(review, usage: .allowCredits, via: studio)
        session.send(proposal, usage: .allowCredits, via: studio)
        #expect(session.review?.id == proposal.id)

        session.approve(proposal)
        session.approve(proposal)
        try await idle(session)
        session.approve(proposal)
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.runs == 1)
        #expect(await driver.writes.map(\.target.name) == ["Advanced"])
        #expect(provider.prompts.count == 1)
        #expect(session.found?.label == "Grid" && session.error == nil)
    }

    @Test(arguments: ["no eligible", "stale mark", "partly stale mark", "evidence", "negated"])
    func refusesBeforeSending(reason: String) async throws {
        let (session, driver) = try await setup(goal: request)
        let provider = FictionalPlan()
        _ = try await signedIn(provider)
        session.hosted = true
        switch reason {
        case "no eligible":
            await driver.expandAdvanced()
            session.refresh()
            try await idle(session)
            session.selected = []
        case "stale mark": session.selected = [UUID()]
        case "partly stale mark":
            let advanced = try #require(session.targets.first { $0.label == "Advanced" })
            session.selected = [advanced.id, UUID()]
        case "evidence": session.evidence = "Private selection"
        default: session.goal = "Do not turn on Grid"
        }
        try await plan(session, model: "example-model")
        #expect(session.review == nil)
        #expect(session.error != nil || session.notice != nil)
        #expect(provider.prompts.isEmpty)
        #expect(await driver.writes.isEmpty)
    }

    @Test func staleControlsCostNothing() async throws {
        let provider = FictionalPlan()
        let (session, driver, studio, review) = try await hostedReview(provider)
        await driver.makeStale()
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review == nil)
        #expect(session.notice?.contains("Nothing was sent") == true)
        #expect(await driver.writes.isEmpty)
    }

    @Test func editedGoalRetiresTheRequest() async throws {
        let provider = FictionalPlan()
        let (session, _, studio, review) = try await hostedReview(provider)
        session.goal = "Please find Grid"
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review == nil)
    }

    @Test(arguments: ["stop", "edit"])
    func lateReplyIsDiscarded(interruption: String) async throws {
        let provider = FictionalPlan()
        provider.pause = true
        provider.answer = { try Self.search($0) }
        let (session, driver, studio, review) = try await hostedReview(provider)
        session.send(review, usage: .allowCredits, via: studio)
        while provider.gate == nil { try await Task.sleep(for: .milliseconds(1)) }
        if interruption == "stop" { session.stop() } else { session.goal = "Please find Grid" }
        provider.gate?.resume()
        provider.gate = nil
        try await idle(session)
        #expect(session.review == nil)
        #expect(provider.prompts.count == 1)
        #expect(await driver.writes.isEmpty)
    }

    @Test(arguments: ["stop", "unnamed", "other ticket", "prose"])
    func refusedReplyOffersNothing(kind: String) async throws {
        let provider = FictionalPlan()
        provider.answer = { input in
            let line = try #require(input.split(separator: "\n").last)
            let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let ticket = try #require(payload["ticket"] as? String)
            switch kind {
            case "stop": return #"["stop","\#(ticket)","No revealer fits"]"#
            case "unnamed": return try Self.search(input, destination: "Ruler")
            case "other ticket": return #"["stop","00000000x","No revealer fits"]"#
            default: return "Turn on Layout first."
            }
        }
        let (session, driver, studio, review) = try await hostedReview(provider)
        session.send(review, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(session.review == nil)
        if kind == "stop" {
            #expect(session.notice?.contains("No revealer fits") == true)
        } else {
            #expect(session.error != nil)
        }
        #expect(provider.prompts.count == 1)
        #expect(await driver.writes.isEmpty)
    }

    /// Index 0 is the revealer and index 1 the change to Grid. Neither may be sent a second time.
    @Test(arguments: [0, 1])
    func uncertainWriteIsNeverRepeated(index: Int) async throws {
        let (session, driver) = try await setup()
        await driver.fail(at: index)
        try await plan(session)
        session.approve(try #require(session.review))
        try await idle(session)
        let uncertain = index == 0 ? "Layout" : "Grid"
        #expect(session.frame == nil && session.error != nil)
        #expect(session.log.filter(\.uncertain).count == 1)
        #expect(session.log.count == index + 1)

        await driver.fail(at: nil)
        await driver.hideAgain()
        session.refresh()
        try await idle(session)
        mark(session)
        session.goal = "turn on Grid"
        try await plan(session)
        if let again = session.review {
            session.approve(again)
            try await idle(session)
        }
        #expect(await driver.writes.filter { $0.target.name == uncertain }.count == 1)
        #expect(await driver.writes.count == index + 1)
    }

    @Test func stopDuringRunPreventsTheChange() async throws {
        let (session, driver) = try await setup()
        await driver.pause()
        try await plan(session)
        session.approve(try #require(session.review))
        while !(await driver.paused) {
            try #require(session.busy, "The run ended early")
            try await Task.sleep(for: .milliseconds(1))
        }
        session.stop()
        await driver.resume()
        try await idle(session)
        #expect(await driver.writes.map(\.target.name) == ["Layout"])
        #expect(session.log.count == 1 && session.review == nil)
        #expect(session.log.first?.lostConfirmation == true)
        #expect(session.error != nil)
    }
}
