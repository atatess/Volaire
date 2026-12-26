import Foundation
import Testing
import VolaireAX
@testable import Volaire

private actor RunDriver: SequenceDriving, AutomaticRequestChecking {
    let frame, after: WorkspaceFrame
    let failAt: Int?
    private(set) var writes = [WindowStep]()
    private(set) var reads = 0
    /// The exact controls handed to each check before a request.
    private(set) var checks = [[WindowTarget]]()

    init(_ frame: WorkspaceFrame, _ after: WorkspaceFrame, failAt: Int?) {
        self.frame = frame
        self.after = after
        self.failAt = failAt
    }

    func clear() {}
    func checkAutomatic(_ targets: [WindowTarget], frameID: UUID) throws {
        try check(targets, frameID: frameID)
    }
    func check(_ targets: [WindowTarget], frameID: UUID) throws {
        checks.append(targets)
        guard failAt != -1, frameID == frame.id, targets.allSatisfy(frame.targets.contains) else {
            throw WindowOperationError.stale
        }
    }
    func read(_ apps: [AppChoice]) throws -> WorkspaceFrame {
        reads += 1
        return reads == 1 ? frame : after
    }
    func perform(_ step: WindowStep) throws -> WindowReceipt {
        Issue.record("Unexpected single-step dispatch")
        throw WindowOperationError.unsupported
    }
    func execute(_ sequence: ControlSequence,
                 didVerify: @MainActor @Sendable (WindowStep, Duration) -> Void) async throws {
        for (index, step) in sequence.steps.enumerated() {
            try Task.checkCancellation()
            writes.append(step)
            if index == failAt { throw WindowOperationError.uncertain }
            await didVerify(step, .milliseconds(5))
        }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AutopilotTests {
    private let goal = "Select Map in Atlas, then turn on Grid in Paper"
    private func frame(map: Bool, grid: Bool, eligible: Bool = true, bystander: Bool = false) -> WorkspaceFrame {
        let radio = WindowTarget(id: UUID(), app: "Atlas", window: "Private", label: "Map",
                                 role: "AXRadioButton", value: map ? "1" : "0", verbs: map ? [] : [.select])
        let box = WindowTarget(id: UUID(), app: "Paper", window: "Draft", label: "Grid", role: "AXCheckBox",
                               value: grid ? "1" : "0", verbs: [.toggle], allowsSequence: eligible)
        let button = WindowTarget(id: UUID(), app: "Paper", window: "Draft", label: "Publish",
                                  role: "AXButton", value: "", verbs: [.press])
        var targets = map ? [box, button] : [radio, box, button]
        if bystander {
            targets.append(WindowTarget(id: UUID(), app: "Paper", window: "Draft", label: "Send usage reports",
                                        role: "AXCheckBox", value: "0", verbs: [.toggle]))
        }
        let selected = map ? [radio] : []
        let windows = [("Atlas", "Private"), ("Paper", "Draft")].map { app, title in
            let rows = (targets + selected).filter { $0.app == app }
            let elements = rows.enumerated().map { index, row in
                ObservedElement(id: index, role: row.role, label: row.label, value: row.value, enabled: true,
                                actions: row.verbs.isEmpty ? [] : ["AXPress"],
                                selected: row.role == "AXRadioButton" && row.value == "1")
            }
            return WindowReport(appName: app, windowTitle: title, elements: elements, truncated: false)
        }
        return WorkspaceFrame(windows: windows, targets: targets, selectedRadios: selected)
    }

    private func signedIn(_ provider: FictionalPlan) async throws -> Studio {
        let studio = Studio(connection: provider)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        return studio
    }

    private func idle(_ session: AppSession) async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func setup(_ before: WorkspaceFrame? = nil, after: WorkspaceFrame? = nil,
                       failAt: Int? = nil) async throws -> (AppSession, RunDriver) {
        let driver = RunDriver(before ?? frame(map: false, grid: false),
                               after ?? frame(map: true, grid: true), failAt: failAt)
        let session = AppSession(driver: driver)
        session.setScope([AppChoice(id: 1, name: "Atlas", bundleID: "test.a"),
                          AppChoice(id: 2, name: "Paper", bundleID: "test.b")])
        try await idle(session)
        session.goal = goal
        return (session, driver)
    }

    @Test func oneReviewTwoChangesOneRefresh() async throws {
        let (session, driver) = try await setup()
        session.hosted = true
        session.planSequence(model: "unused")
        let review = try #require(session.review)
        #expect(review.request == nil && !review.fromPlan)
        #expect(await driver.writes.isEmpty)
        session.approve(review)
        session.approve(review)
        try await idle(session)
        session.approve(review)
        #expect(await driver.writes.map(\.target.name) == ["Map", "Grid"])
        #expect(await driver.reads == 2)
        #expect(session.notice?.hasPrefix("Verified 2") == true)
        #expect(session.log.count == 2 && session.log.allSatisfy(\.verified))
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func skipSatisfiedControls(map: Bool, grid: Bool) async throws {
        let (session, driver) = try await setup(frame(map: map, grid: grid))
        session.hosted = true
        session.selected = Set(session.targets.map(\.id))
        session.planSequence(model: "unused")
        if map && grid {
            #expect(session.review == nil && session.notice?.contains("already") == true)
            return
        }
        let review = try #require(session.review)
        guard case let .sequence(plan) = review.content else { throw WindowOperationError.unsupported }
        #expect(plan.satisfied.map(\.label) == [map ? "Map" : "Grid"])
        #expect(plan.steps.map(\.target.name) == [map ? "Grid" : "Map"])
        session.approve(review)
        try await idle(session)
        #expect(await driver.writes.count == 1)
        #expect(session.notice?.hasPrefix("Verified 1") == true)
    }

    @Test func noPressOrStaleScopeOrUnknownControl() async throws {
        let (session, driver) = try await setup()
        session.planSequence(model: "")
        let review = try #require(session.review)
        session.selected = [session.targets[1].id]
        session.approve(review)
        #expect(session.error != nil)
        session.planSequence(model: "")
        #expect(session.review == nil)
        session.goal = "Do something in Paper"
        session.hosted = true
        session.selected = [session.targets[2].id]
        session.planSequence(model: "")
        #expect(session.review == nil)
        let button = session.targets[2]
        let current = try #require(session.frame)
        #expect(throws: WindowOperationError.unsupported) {
            try ControlSequence([.act(button.id, .press, "")], in: current, allowed: [button.id])
        }
        #expect(await driver.writes.isEmpty)
    }

    @Test func refusesUnsupportedContextBeforeSending() async throws {
        let (session, _) = try await setup(frame(map: false, grid: false, eligible: false))
        session.hosted = true
        session.goal = "Please make the grid visible"
        session.selected = [session.targets[1].id]
        session.planSequence(model: "unused")
        #expect(session.review == nil && session.error != nil)
    }

    @Test func snapsBackAfterInitialSuccess() async throws {
        let (session, _) = try await setup(after: frame(map: true, grid: false))
        session.planSequence(model: "")
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(session.notice?.contains("couldn’t confirm") == true)
        #expect(session.log.map(\.verified) == [false, true])
        #expect(session.log.first?.lostConfirmation == true)
    }

    @Test func uncertainDispatchBlocksRemainingActionsAndReproposal() async throws {
        let (session, driver) = try await setup(after: frame(map: false, grid: false), failAt: 0)
        session.planSequence(model: "")
        session.approve(try #require(session.review))
        try await idle(session)
        #expect(session.log.first?.uncertain == true && session.frame == nil)
        session.refresh()
        try await idle(session)
        session.goal = "Switch to Map in Atlas"
        session.planSequence(model: "")
        #expect(session.review == nil && session.notice?.contains("may already") == true)
        #expect(await driver.writes.count == 1)
    }

    @Test func staleBeforeSendCostsNothing() async throws {
        let (session, driver) = try await setup(failAt: -1)
        let provider = FictionalPlan()
        let studio = Studio(connection: provider)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.goal = "Please bring up the map and grid"
        session.selected = Set(session.targets.prefix(2).map(\.id))
        session.planSequence(model: studio.model)
        session.send(try #require(session.review), usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review == nil)
        #expect(session.notice?.contains("Nothing was sent") == true)
        #expect(await driver.writes.isEmpty)
    }

    @Test(arguments: ["run", "stop", "late", "wrong", "contradiction"])
    func oneHostedRequestAndSeparateRun(outcome: String) async throws {
        let (session, driver) = try await setup()
        let provider = FictionalPlan()
        provider.pause = outcome == "late"
        provider.answer = { text in
            let line = try #require(text.split(separator: "\n").last)
            let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let ticket = try #require(payload["ticket"] as? String)
            if outcome == "stop" { return #"["stop","\#(ticket)","Missing context"]"# }
            let action = outcome == "wrong" ? "turn off" : "turn on"
            return #"["plan","\#(ticket)",[[1,"select"],[2,"\#(action)"]]]"#
        }
        let studio = Studio(connection: provider)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        session.hosted = true
        session.selected = Set(session.targets.prefix(2).map(\.id))
        session.goal = "Could you open the map view and make the grid visible?"
        if outcome == "contradiction" {
            session.goal = "Please open the map view and turn off Grid in Paper"
        }
        session.planSequence(model: studio.model)
        let request = try #require(session.review)
        let body = try #require(request.request?.text)
        #expect(!body.contains("Publish") && !body.contains("Private") && !body.contains("Draft"))
        session.send(request, usage: .pending, via: studio)
        #expect(provider.prompts.isEmpty)
        session.send(request, usage: .allowCredits, via: studio)
        if provider.pause {
            while provider.gate == nil { try await Task.sleep(for: .milliseconds(1)) }
            session.stop()
            provider.gate?.resume()
            provider.gate = nil
        }
        try await idle(session)
        #expect(provider.prompts == [body])
        #expect(await driver.writes.isEmpty)
        if outcome == "run" {
            let review = try #require(session.review)
            #expect(review.fromPlan && review.request == nil)
            session.approve(review)
            try await idle(session)
            #expect(await driver.writes.map(\.target.name) == ["Map", "Grid"])
        } else {
            #expect(session.review == nil)
        }
        #expect(provider.prompts.count == 1)
    }

    @Test func unmarkedExactCommandStaysLocal() async throws {
        let (session, driver) = try await setup(frame(map: false, grid: false, bystander: true),
                                                after: frame(map: true, grid: true, bystander: true))
        let provider = FictionalPlan()
        let studio = try await signedIn(provider)
        session.hosted = true
        session.planSequence(model: studio.model)
        let review = try #require(session.review)
        #expect(review.request == nil && !review.fromPlan && session.selected.isEmpty)
        session.approve(review)
        try await idle(session)
        #expect(await driver.writes.map(\.target.name) == ["Map", "Grid"])
        #expect(provider.prompts.isEmpty)
    }

    @Test(arguments: ["run", "stale", "goal", "marks"])
    func unmarkedNaturalGoalSharesNamedControlsAcrossApps(outcome: String) async throws {
        let (session, driver) = try await setup(frame(map: false, grid: false, bystander: true),
                                                after: frame(map: true, grid: true, bystander: true),
                                                failAt: outcome == "stale" ? -1 : nil)
        let provider = FictionalPlan()
        provider.answer = { text in
            let line = try #require(text.split(separator: "\n").last)
            let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let ticket = try #require(payload["ticket"] as? String)
            let rows = try #require(payload["controls"] as? [[Any]])
            func number(_ label: String) throws -> Int {
                try #require(rows.first { $0[2] as? String == label }?.first as? Int)
            }
            let map = try number("Map"), grid = try number("Grid")
            return #"["plan","\#(ticket)",[[\#(map),"select"],[\#(grid),"turn on"]]]"#
        }
        let studio = try await signedIn(provider)
        session.hosted = true
        session.goal = "Could you open the map view and make the grid visible?"
        let named = session.targets.filter { ["Map", "Grid"].contains($0.label) }
        session.planSequence(model: studio.model)
        try await idle(session)

        let request = try #require(session.review)
        #expect(request.offered.count == 2 && request.offered.allSatisfy(named.contains))
        #expect(Set(request.offered.map(\.app)) == ["Atlas", "Paper"])
        #expect(request.selection.isEmpty && session.selected.isEmpty)
        let body = try #require(request.request?.text)
        for unrelated in ["Publish", "usage reports", "Private", "Draft"] { #expect(!body.contains(unrelated)) }
        session.send(request, usage: .pending, via: studio)
        try await idle(session)
        #expect(provider.prompts.isEmpty && session.review?.id == request.id)

        switch outcome {
        case "goal": session.goal = "Please bring up the map and grid"
        case "marks": session.selected = [named[0].id]
        default: break
        }
        session.send(request, usage: .allowCredits, via: studio)
        session.send(request, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.writes.isEmpty)
        guard outcome == "run" else {
            #expect(provider.prompts.isEmpty && session.review == nil)
            if outcome == "stale" {
                #expect(session.notice?.contains("Nothing was sent") == true)
                #expect(await driver.checks == [request.offered])
            }
            if outcome == "marks" { #expect(session.error != nil) }
            return
        }
        #expect(provider.prompts == [body])
        #expect(await driver.checks == [request.offered])
        #expect(session.selected.isEmpty)

        let proposal = try #require(session.review)
        #expect(proposal.fromPlan && proposal.request == nil && proposal.selection.isEmpty)
        guard case let .sequence(sequence) = proposal.content else { throw WindowOperationError.unsupported }
        #expect(sequence.steps.map(\.target.name) == ["Map", "Grid"])
        session.send(proposal, usage: .allowCredits, via: studio)
        #expect(session.review?.id == proposal.id)

        session.approve(proposal)
        session.approve(proposal)
        try await idle(session)
        session.approve(proposal)
        session.send(request, usage: .allowCredits, via: studio)
        try await idle(session)
        #expect(await driver.writes.map(\.target.name) == ["Map", "Grid"])
        #expect(provider.prompts.count == 1)
        #expect(session.log.count == 2 && session.log.allSatisfy(\.verified))
    }
}
