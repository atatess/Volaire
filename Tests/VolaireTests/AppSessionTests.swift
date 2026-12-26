import Foundation
import Testing
import VolaireAX

@testable import Volaire

private let apps = [
    AppChoice(id: 1, name: "Alpha", bundleID: "test.alpha"),
    AppChoice(id: 2, name: "Beta", bundleID: "test.beta"),
]

private func button(_ label: String, in app: String) -> WindowTarget {
    WindowTarget(id: UUID(), app: app, window: "\(app) window", label: label, role: "AXButton",
                 value: "", verbs: [.press])
}

private func workspace(_ targets: WindowTarget...) -> WorkspaceFrame {
    let windows = apps.map {
        WindowReport(appName: $0.name, windowTitle: "\($0.name) window", elements: [], truncated: false)
    }
    return WorkspaceFrame(windows: windows, targets: targets)
}

/// Reads return the current frame. Each performed step advances to the next one.
private actor FakeDriver: WindowDriving {
    private var frames: [WorkspaceFrame]
    private let effect: WindowEffect
    private let uncertain: Bool
    private(set) var performed: [WindowStep] = []

    init(_ frames: [WorkspaceFrame], effect: WindowEffect, uncertain: Bool = false) {
        self.uncertain = uncertain
        self.frames = frames
        self.effect = effect
    }

    func read(_ apps: [AppChoice]) throws -> WorkspaceFrame { frames[0] }

    func perform(_ step: WindowStep) throws -> WindowReceipt {
        performed.append(step)
        if frames.count > 1 { frames.removeFirst() }
        if uncertain { throw WindowOperationError.uncertain }
        return WindowReceipt(frame: frames[0], effect: effect)
    }

    func clear() {}
}

/// Presses the offered control with the next scripted label, and stops once the script is empty.
private actor FakePlanner: NextActionPlanning {
    private var labels: [String]
    private let blocks: Bool
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var offered: [[WindowTarget]] = []
    private(set) var goals: [String] = []
    private(set) var progress: [[String]] = []
    /// A response naming this target is returned even when it was not offered.
    private let forced: UUID?

    init(_ labels: [String] = [], blocks: Bool = false, forced: UUID? = nil) {
        self.labels = labels
        self.blocks = blocks
        self.forced = forced
    }

    var blocked: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }

    func choose(goal: String, targets: [WindowTarget], evidence: String,
                progress: [String]) async throws -> WindowDecision {
        offered.append(targets)
        goals.append(goal)
        self.progress.append(progress)
        // Deliberately ignores cancellation, so the session must discard the late reply itself.
        if blocks { await withCheckedContinuation { gate = $0 } }
        if let forced { return .act(forced, .press, "") }
        guard !labels.isEmpty else { return .stop("Done") }
        let label = labels.removeFirst()
        guard let target = targets.first(where: { $0.label == label }) else { return .stop("Missing") }
        return .act(target.id, .press, "")
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AppSessionTests {
    private let open = button("Open", in: "Alpha")
    private let share = button("Share", in: "Beta")

    private func idle(_ session: AppSession) async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func makeSession(
        _ planner: FakePlanner, frames: [WorkspaceFrame]? = nil, effect: WindowEffect = .verified("Done")
    ) async throws -> (AppSession, FakeDriver) {
        let driver = FakeDriver(frames ?? [workspace(open, share)], effect: effect)
        let session = AppSession(driver: driver, planner: planner)
        session.setScope(apps)
        try await idle(session)
        session.goal = "Open in Alpha, then share in Beta"
        return (session, driver)
    }

    private func suggest(_ session: AppSession) async throws -> AppReview {
        session.suggest(model: "unused")
        try await idle(session)
        return try #require(session.review)
    }

    private func step(_ review: AppReview) throws -> WindowStep {
        guard case let .action(step, _) = review.content else {
            throw WindowOperationError.unsupported
        }
        return step
    }

    @Test(arguments: [false, true])
    func mixedWorkspacesKeepWebControlsOutOfLocalSuggestions(followUp: Bool) async throws {
        let planner = FakePlanner(["Open", "Place order"])
        let page = WindowReport(appName: "Beta", windowTitle: "Beta window", elements: [
            ObservedElement(id: 0, role: "AXWebArea", label: "Checkout", value: "", enabled: true, actions: [])
        ], truncated: false)
        let risky = WindowTarget(id: UUID(), app: "Beta", window: page.windowTitle, label: "Place order",
                                 role: "AXButton", value: "", verbs: [.press], allowsSequence: false)
        let mixed = WorkspaceFrame(windows: [workspace(open).windows[0], page], targets: [open, risky])
        let (session, driver) = try await makeSession(planner, frames: [followUp ? workspace(open) : mixed, mixed])
        let first = try await suggest(session)
        #expect(await planner.offered.first == [open])
        session.approve(first)
        try await idle(session)
        #expect(await planner.offered.last == [open])
        #expect(session.review == nil)
        #expect(await driver.performed.map(\.target) == [open])
    }

    @Test func eachStepOfAMultiAppGoalNeedsItsOwnApproval() async throws {
        let confirm = button("Confirm", in: "Beta")
        let planner = FakePlanner(["Open", "Confirm"])
        let (session, driver) = try await makeSession(planner, frames: [workspace(open, share), workspace(confirm)])
        #expect(Set(session.targets.map(\.app)) == ["Alpha", "Beta"])

        let first = try await suggest(session)
        #expect(try step(first).target == open)
        #expect(await driver.performed.isEmpty)

        session.approve(first)
        session.approve(first)
        try await idle(session)
        let second = try #require(session.review)
        #expect(try step(second).target == confirm)
        #expect(await driver.performed.map(\.target) == [open])
        #expect(await planner.offered.last == [confirm])
        #expect(await planner.progress.last == ["Alpha • press Open"])
        #expect(session.log.first?.verified == true)

        session.approve(first)
        #expect(!session.busy)
        #expect(session.review?.id == second.id)
        session.approve(second)
        try await idle(session)
        #expect(await driver.performed.map(\.target) == [open, confirm])
    }

    @Test func stoppingBlockedPlanningDiscardsTheLateProposal() async throws {
        let planner = FakePlanner(["Open"], blocks: true)
        let (session, driver) = try await makeSession(planner)
        session.suggest(model: "unused")
        while !(await planner.blocked) { try await Task.sleep(for: .milliseconds(1)) }
        session.stop()
        await planner.release()
        try await idle(session)
        #expect(session.review == nil)
        #expect(session.error?.hasPrefix("Stopped.") == true)
        #expect(await driver.performed.isEmpty)
    }

    @Test func aRepeatedStepIsNotOfferedAgain() async throws {
        let (session, driver) = try await makeSession(
            FakePlanner(["Open", "Open"]),
            frames: [workspace(open, share), workspace(button("Open", in: "Alpha"), share)], effect: .changed)
        session.approve(try await suggest(session))
        try await idle(session)
        #expect(session.review == nil)
        #expect(session.notice?.contains("repeated") == true)
        #expect(session.log.first?.verified == false)
        #expect(await driver.performed.count == 1)
    }

    @Test func changingTheGoalOrScopeRetiresAReview() async throws {
        let (session, driver) = try await makeSession(FakePlanner(["Open", "Open"]))
        let old = try await suggest(session)
        session.goal = "A different goal"
        #expect(session.review == nil)
        session.approve(old)

        let current = try await suggest(session)
        session.approve(old)
        #expect(session.review?.id == current.id)
        // Scope is locked while a review is open. Dismiss it before narrowing the scope.
        session.setScope([apps[1]])
        #expect(session.scope == apps)
        session.review = nil
        session.setScope([apps[1]])
        try await idle(session)
        session.approve(current)
        try await idle(session)
        #expect(await driver.performed.isEmpty)
    }

    @Test func changingTheSelectionMakesAReviewStale() async throws {
        let (session, driver) = try await makeSession(FakePlanner(["Open"]))
        let review = try await suggest(session)
        session.selected = [share.id]
        session.approve(review)
        #expect(session.error == WindowOperationError.stale.localizedDescription)
        #expect(!session.busy)
        #expect(await driver.performed.isEmpty)
    }

    @Test func aManualChoiceIsReviewedAndNeverFollowedUp() async throws {
        let planner = FakePlanner(["Open"])
        let (session, driver) = try await makeSession(planner)
        session.manual(button("Unknown", in: "Alpha"), verb: .press)
        #expect(session.review == nil)
        session.manual(share, verb: .toggle)
        #expect(session.error == WindowOperationError.unsupported.localizedDescription)

        session.manual(share, verb: .press)
        let review = try #require(session.review)
        #expect(await driver.performed.isEmpty)
        session.approve(review)
        try await idle(session)
        #expect(await driver.performed.map(\.target) == [share])
        #expect(await planner.offered.isEmpty)
        #expect(session.review == nil)
    }

    @Test func aReplyOutsideTheSelectedControlsIsDenied() async throws {
        let planner = FakePlanner(forced: share.id)
        let (session, driver) = try await makeSession(planner)
        session.selected = [open.id]
        session.suggest(model: "unused")
        try await idle(session)
        #expect(await planner.offered == [[open]])
        #expect(session.review == nil)
        #expect(session.error == WindowOperationError.unsupported.localizedDescription)
        #expect(await driver.performed.isEmpty)
    }

    @Test func anUnverifiedPressSurvivesARefreshAndATitleChange() async throws {
        let old = button("Send", in: "Alpha")
        let new = WindowTarget(id: UUID(), app: "Alpha", window: "Inbox (2)", label: "Send",
                               role: "AXButton", value: "", verbs: [.press])
        let driver = FakeDriver([workspace(old), workspace(new)], effect: .changed, uncertain: true)
        let planner = FakePlanner(["Send", "Send", "Send", "Send"])
        let session = AppSession(driver: driver, planner: planner)
        session.followUp = false
        session.setScope(apps)
        try await idle(session)
        session.goal = "Send the draft"
        session.approve(try await suggest(session))
        try await idle(session)
        #expect(session.log.first?.uncertain == true)
        #expect(session.error == WindowOperationError.uncertain.localizedDescription)
        session.refresh()
        try await idle(session)
        session.suggest(model: "local")
        try await idle(session)
        #expect(session.review == nil)
        #expect(session.notice?.contains("repeated") == true)
        #expect(await planner.progress.last?.first?.contains("Possibly performed") == true)
        session.selected = [new.id]
        session.suggest(model: "local")
        try await idle(session)
        #expect(session.review == nil)
        #expect(await planner.progress.last == [])
        session.goal = "Send from Alpha"
        session.evidence = "Updated draft"
        session.setScope([apps[0]])
        try await idle(session)
        session.suggest(model: "local")
        try await idle(session)
        #expect(session.review == nil)
        #expect(session.notice?.contains("may already have run") == true)
        session.manual(new, verb: .press)
        let action = try step(#require(session.review))
        #expect(session.mayHaveRun(action))
        #expect(session.log.first?.uncertain == true)
        #expect(await driver.performed.count == 1)
    }

    @Test func hostedRequestNeedsSeparateConsentAndDoesNotWrite() async throws {
        let (session, driver) = try await makeSession(FakePlanner())
        session.hosted = true
        session.selected = [open.id]
        let request = try await suggest(session)
        guard case let .request(prompt, _) = request.content else { throw WindowOperationError.unsupported }
        #expect(!prompt.text.contains("Alpha window"))
        let studio = Studio()
        session.send(request, usage: .pending, via: studio)
        #expect(session.review?.id == request.id)
        session.approve(request)
        #expect(!session.busy)
        session.selected = [share.id]
        session.send(request, usage: .includedOnly, via: studio)
        #expect(session.error == WindowOperationError.stale.localizedDescription)
        #expect(session.review == nil)
        #expect(await driver.performed.isEmpty)
    }

    @Test func noPartOfAnOrderedRequestIsDiscarded() async throws {
        let edit = button("Rename", in: "Alpha")
        let planner = FakePlanner(["Open", "Rename", "Share"])
        let (session, _) = try await makeSession(planner, frames: [workspace(open, edit, share)])
        let original = "Open and Rename in Alpha, then Share in Beta"
        session.goal = original
        session.approve(try await suggest(session))
        try await idle(session)
        let next = try #require(session.review)
        #expect(try step(next).target == edit)
        session.approve(next)
        try await idle(session)
        #expect(await planner.goals == [original, original, original])
        #expect(try step(#require(session.review)).target == share)
    }

    @Test func onlyExactAbsoluteCommandsAdvance() throws {
        let fan = WindowTarget(id: UUID(), app: "Cabin", window: "Lights", label: "Fan",
                               role: "AXCheckBox", value: "0", verbs: [.toggle])
        let volume = WindowTarget(id: UUID(), app: "Player", window: "Sound", label: "Volume",
                                  role: "AXSlider", value: "3", verbs: [.increment])
        let on = try WindowStep(.act(fan.id, .toggle, ""), in: workspace(fan))
        let up = try WindowStep(.act(volume.id, .increment, ""), in: workspace(volume))
        let full = "Turn on Fan and Lamp in Cabin, then open Blinds in Cabin"
        let reverse = "Turn off Fan in Cabin, then stop"
        let amount = "Increment Volume in Player, then repeat"
        #expect(AppSession.outstanding(full, after: [on]) == full)
        #expect(AppSession.outstanding(reverse, after: [on]) == reverse)
        #expect(AppSession.outstanding(amount, after: [up]) == amount)
        #expect(AppSession.outstanding("Turn on Fan in Cabin, then make tea", after: [on]) == "make tea")
    }

    @Test(arguments: [PlanUsage.includedOnly, .allowCredits])
    func hostedAnswerStaysBehindTheSecondApproval(_ usage: PlanUsage) async throws {
        let (session, driver) = try await makeSession(FakePlanner())
        let plan = FictionalPlan()
        plan.answer = { try FictionalPlan.reply($0, choice: 1, verb: "press", text: "") }
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.selected = [open.id]
        session.goal = "Don't open Alpha"
        session.suggest(model: studio.model)
        #expect(session.review == nil && session.notice?.contains("Nothing was sent") == true)
        session.goal = "Press Open in Alpha"
        session.suggest(model: studio.model)
        let request = try #require(session.review)
        guard case let .request(prompt, _) = request.content else { throw WindowOperationError.unsupported }
        #expect(!prompt.text.contains("Share"))
        #expect(plan.prompts.isEmpty)
        session.send(request, usage: .pending, via: studio)
        #expect(plan.prompts.isEmpty && session.review?.id == request.id)
        session.send(request, usage: usage, via: studio)
        try await idle(session)
        let action = try #require(session.review)
        #expect(plan.prompts == [prompt.text])
        #expect(try step(action).target == open)
        #expect(await driver.performed.isEmpty)
        session.send(request, usage: .includedOnly, via: studio)
        session.approve(action)
        try await idle(session)
        #expect(await driver.performed.map(\.target) == [open])
        #expect(plan.prompts.count == 1)
        #expect(session.review == nil)
    }

    @Test func verifiedHostedStepsAreOptInForExactlyOneMoreRequest() async throws {
        let title = WindowTarget(id: UUID(), app: "Alpha", window: "Alpha window", label: "Headline",
                                 role: "AXTextField", value: "Old private value", verbs: [.replace])
        let (session, driver) = try await makeSession(FakePlanner(), frames: [workspace(title), workspace(share)])
        let plan = FictionalPlan()
        plan.answer = { try FictionalPlan.reply($0, choice: 1, verb: "replace", text: "New private value") }
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.goal = "Rewrite Headline in Alpha, then press Share in Beta"
        session.selected = [title.id]
        session.suggest(model: studio.model)
        session.send(try #require(session.review), usage: .includedOnly, via: studio)
        try await idle(session)
        session.approve(try #require(session.review))
        try await idle(session)
        let event = try #require(session.log.first)
        #expect(event.progress == "Alpha • replace Headline")
        #expect(session.selected.isEmpty && session.progressSelection.isEmpty)
        session.selected = [share.id]
        session.suggest(model: studio.model)
        let first = try #require(session.review)
        guard case let .request(empty, _) = first.content else { throw WindowOperationError.unsupported }
        #expect(empty.text.contains("\"progress\":[]"))
        session.progressSelection = [event.id]
        session.send(first, usage: .includedOnly, via: studio)
        #expect(session.error == WindowOperationError.stale.localizedDescription)
        #expect(plan.prompts.count == 1)

        plan.answer = { try FictionalPlan.reply($0, choice: 1, verb: "press", text: "") }
        session.suggest(model: studio.model)
        let second = try #require(session.review)
        guard case let .request(next, _) = second.content else { throw WindowOperationError.unsupported }
        #expect(next.text.contains("\"progress\":[\"Alpha • replace Headline\"]"))
        #expect(!next.text.contains("private value") && !next.text.contains("Alpha window"))
        session.send(second, usage: .includedOnly, via: studio)
        try await idle(session)
        #expect(session.progressSelection.isEmpty)
        #expect(!plan.prompts.contains(empty.text))
        #expect(plan.prompts.count == 2 && plan.prompts.last == next.text)
        #expect(try step(#require(session.review)).target == share)
        #expect(await driver.performed.map(\.target) == [title])
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(await driver.performed.map(\.target) == [title, share])
        #expect(plan.prompts.count == 2)
        session.progressSelection = [event.id]
        session.hosted = false
        session.hosted = true
        #expect(session.progressSelection.isEmpty && session.log.allSatisfy { $0.progress == nil })
    }

    @Test func manualAndUnverifiedActionsCannotBecomeHostedProgress() async throws {
        let (session, _) = try await makeSession(FakePlanner(), effect: .changed)
        let plan = FictionalPlan()
        plan.answer = { try FictionalPlan.reply($0, choice: 1, verb: "press", text: "") }
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.selected = [open.id]
        session.suggest(model: studio.model)
        session.send(try #require(session.review), usage: .includedOnly, via: studio)
        try await idle(session)
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(try #require(session.log.first).progress == nil)
        #expect(session.notice?.contains("remaining task") == true)
        let (manual, _) = try await makeSession(FakePlanner())
        manual.hosted = true
        manual.manual(open, verb: .press)
        manual.approve(try #require(manual.review))
        try await idle(manual)
        #expect(try #require(manual.log.first).progress == nil)
    }

    @Test func manualReversalRetiresPreviousProgress() async throws {
        func fan(_ state: String) -> WindowTarget {
            WindowTarget(id: UUID(), app: "Alpha", window: "Alpha window", label: "Fan", role: "AXCheckBox",
                         value: state, verbs: [.toggle])
        }
        let off = fan("0"), on = fan("1")
        let (session, _) = try await makeSession(FakePlanner(), frames: [workspace(off), workspace(on), workspace(off)])
        let plan = FictionalPlan()
        plan.answer = { try FictionalPlan.reply($0, choice: 1, verb: "toggle", text: "") }
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.goal = "Turn on Fan in Alpha"
        session.selected = [off.id]
        session.suggest(model: studio.model)
        session.send(try #require(session.review), usage: .includedOnly, via: studio)
        try await idle(session)
        session.approve(try #require(session.review))
        try await idle(session)
        let event = try #require(session.log.first)
        #expect(event.progress == "Alpha • turn on Fan")
        session.progressSelection = [event.id]
        session.manual(on, verb: .toggle)
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(session.log.count == 2 && session.log.allSatisfy { $0.progress == nil })
        #expect(session.progressSelection.isEmpty && plan.prompts.count == 1)
    }
}
