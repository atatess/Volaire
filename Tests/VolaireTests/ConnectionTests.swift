import Foundation
import Testing
import VolaireAuth
import VolaireTransport
@testable import Volaire

/// A simulated account boundary. No credentials, Keychain, windows or network.
@MainActor
final class FictionalPlan: PlanConnecting {
    var expiresAt: Date? = Date().addingTimeInterval(300)
    var catalog = [PlanModel(id: "example-model", name: "Example"),
                   PlanModel(id: "another", name: "Second model")]
    var failure: PlanError?
    var answer: ((String) throws -> String)?
    var gate: CheckedContinuation<Void, Never>?
    var pause = false
    var connections = 0
    var disconnects = 0
    var prompts: [String] = []
    var models: [String] = []
    var renewable = false
    /// What a renewal returns, in order. Nil asks for a new sign-in.
    var renewals: [Result<Date?, PlanSignInError>] = []
    var renewed = 0
    var session = 0
    var ended: (@MainActor () -> Void)?
    var deletionFails = false
    /// Runs while a model request is under way.
    var during: (() -> Void)?

    func renew() async throws -> Date? {
        renewed += 1
        let next = renewals.isEmpty ? .success(nil) : renewals.removeFirst()
        guard let expiry = try next.get() else { renewable = false; return nil }
        expiresAt = expiry
        return expiry
    }

    func resume() async throws -> [PlanModel]? { try await renew() == nil ? nil : catalog }
    func live(after refused: LiveClient?) async throws -> LiveClient { throw ConnectionError.expired }

    func connect() async throws -> [PlanModel] {
        connections += 1
        if let failure { throw failure }
        return catalog
    }

    func complete(model: String, input: String) async throws -> String {
        prompts.append(input)
        models.append(model)
        if pause { await withCheckedContinuation { gate = $0 } }
        during?()
        if let failure { throw failure }
        if let answer { return try answer(input) }
        return try Self.reply(input, choice: 2, verb: "replace", text: "Paper Lantern Basics")
    }

    static func reply(_ input: String, choice: Int, verb: String, text: String) throws -> String {
        let line = try #require(input.split(separator: "\n").last)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let ticket = try #require(payload["ticket"] as? String)
        let data = try JSONSerialization.data(withJSONObject: ["act", ticket, choice, verb, text] as [Any])
        return String(decoding: data, as: UTF8.self)
    }

    func disconnect() throws {
        disconnects += 1
        session += 1
        expiresAt = nil
        if deletionFails { throw PlanSignInError.storage }
        renewable = false
    }
    func forget() throws { try disconnect() }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct ConnectionTests {
    private func settle(_ scene: Studio) async throws {
        while scene.pending { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func connected(_ plan: FictionalPlan) async throws -> Studio {
        let scene = Studio(connection: plan)
        scene.signIn()
        try await settle(scene)
        try #require(scene.signedIn)
        return scene
    }

    @Test func discoveryAndProbeAreSeparateSingleUseApprovals() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        scene.source = "Private source"
        scene.apps.goal = "Private goal"
        scene.apps.evidence = "Private selection"
        let original = scene.snapshot
        #expect(scene.model == "example-model")
        #expect(scene.selectedModelName == "Example")
        #expect(scene.engine == .hosted && scene.apps.hosted)
        #expect(scene.probeTime == nil)
        scene.reviewConnectionTest()
        let declined = try #require(scene.approval)
        scene.approve(declined, usage: .pending)
        #expect(plan.prompts.isEmpty)
        scene.reviewConnectionTest()
        let request = try #require(scene.approval)
        guard case let .probe(probe, _) = request.content else { Issue.record("Expected test"); return }
        #expect(!probe.prompt.text.contains("Private"))
        scene.approve(declined, usage: .includedOnly)
        #expect(plan.prompts.isEmpty)
        scene.approve(request, usage: .includedOnly)
        scene.approve(request, usage: .includedOnly)
        try await settle(scene)
        #expect(scene.probeTime != nil)
        #expect(plan.models == ["example-model"])
        #expect(plan.prompts == [probe.prompt.text])
        #expect(scene.snapshot == original)
        #expect(scene.approval == nil && scene.apps.review == nil)
        scene.model = "another"
        #expect(scene.probeTime == nil)
        scene.disconnect()
        #expect(!scene.signedIn && !scene.apps.hosted && scene.engine == .local)
        #expect(scene.model.isEmpty && scene.models.isEmpty)
    }

    @Test func cancellationDiscardsLateResult() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        plan.pause = true
        scene.reviewConnectionTest()
        scene.approve(try #require(scene.approval), usage: .includedOnly)
        while plan.gate == nil { try await Task.sleep(for: .milliseconds(1)) }
        scene.stop()
        plan.gate?.resume()
        try await settle(scene)
        #expect(scene.probeTime == nil && scene.error != nil)
        #expect(plan.prompts.count == 1)
    }

    @Test func creditConsentOnlyCoversOneReviewedRequest() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        scene.reviewConnectionTest()
        let first = try #require(scene.approval)
        scene.approve(first, usage: .allowCredits)
        scene.approve(first, usage: .allowCredits)
        try await settle(scene)
        #expect(scene.probeTime != nil && plan.prompts.count == 1)

        scene.reviewConnectionTest()
        let next = try #require(scene.approval)
        scene.approve(first, usage: .allowCredits)
        #expect(scene.approval?.id == next.id)
        scene.approve(next, usage: .pending)
        try await settle(scene)
        #expect(plan.prompts.count == 1 && scene.probeTime == nil)

        scene.run()
        try await settle(scene)
        let draft = try #require(scene.approval)
        guard case .send = draft.content else { Issue.record("Expected a Studio request"); return }
        scene.approve(draft, usage: .pending)
        try await settle(scene)
        #expect(plan.prompts.count == 1)

        let original = scene.snapshot
        plan.answer = { _ in #"{"edits":[{"id":"metric","value":"58%"}]}"# }
        scene.run()
        try await settle(scene)
        let reviewed = try #require(scene.approval)
        guard case let .send(request, _, _) = reviewed.content else { Issue.record("Expected retry"); return }
        scene.approve(reviewed, usage: .allowCredits)
        scene.approve(reviewed, usage: .allowCredits)
        try await settle(scene)
        #expect(plan.prompts.count == 2 && plan.prompts.last == request)
        guard case let .apply(proposal, _) = scene.approval?.content else { Issue.record("Expected edit review"); return }
        #expect(proposal.edits.first?.value == "58%" && scene.snapshot == original)
    }

    @Test func changedModelAndExpiredGrantCannotSend() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        scene.reviewConnectionTest()
        scene.model = "another"
        scene.approve(try #require(scene.approval), usage: .includedOnly)
        try await settle(scene)
        scene.reviewConnectionTest()
        plan.expiresAt = .distantPast
        scene.approve(try #require(scene.approval), usage: .includedOnly)
        try await settle(scene)
        #expect(plan.prompts.isEmpty)
        #expect(scene.probeTime == nil)
        #expect(scene.error != nil)
    }

    @Test func transientCatalogFailureRequiresExplicitRetry() async throws {
        let plan = FictionalPlan()
        plan.failure = .network
        let scene = Studio(connection: plan)
        scene.signIn()
        try await settle(scene)
        #expect(scene.catalogPending && !scene.signedIn && plan.connections == 1)
        #expect(plan.disconnects == 0)
        scene.reviewConnectionTest()
        #expect(scene.approval == nil)
        plan.failure = nil
        scene.signIn()
        try await settle(scene)
        #expect(!scene.catalogPending && scene.signedIn && plan.connections == 2)
        #expect(plan.prompts.isEmpty)
    }

    @Test func wrongResponseCannotCountAsSuccess() async throws {
        let plan = FictionalPlan()
        plan.answer = { _ in "untrusted output" }
        let scene = try await connected(plan)
        scene.reviewConnectionTest()
        scene.approve(try #require(scene.approval), usage: .includedOnly)
        try await settle(scene)
        #expect(scene.probeTime == nil && scene.error != nil && scene.signedIn)
        #expect(scene.error?.contains("untrusted output") == false)
        #expect(plan.prompts.count == 1)
    }

    @Test func noCatalogMeansNoUsableConnection() async throws {
        let plan = FictionalPlan()
        plan.catalog = []
        let scene = Studio(connection: plan)
        scene.signIn()
        try await settle(scene)
        #expect(!scene.catalogPending && !scene.signedIn)
        #expect(plan.disconnects == 1)
        #expect(scene.error == ConnectionError.noModels.localizedDescription)
    }

    @Test func expiredCatalogRetryNeverOpensANewAuthorization() async throws {
        let plan = FictionalPlan()
        plan.failure = .network
        let scene = Studio(connection: plan)
        scene.signIn()
        try await settle(scene)
        #expect(scene.catalogPending)
        plan.expiresAt = .distantPast
        scene.signIn()
        try await settle(scene)
        #expect(plan.connections == 1)
        #expect(!scene.catalogPending && !scene.signedIn)
        #expect(scene.error == ConnectionError.expired.localizedDescription)
    }

    @Test func expiryDuringTestDropsTheResult() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        plan.answer = { _ in throw ConnectionError.expired }
        scene.reviewConnectionTest()
        scene.approve(try #require(scene.approval), usage: .includedOnly)
        try await settle(scene)
        #expect(scene.probeTime == nil && !scene.signedIn)
        #expect(scene.error == ConnectionError.expired.localizedDescription)
        #expect(plan.prompts.count == 1)
    }

    // MARK: Staying connected

    @Test func aSavedSignInComesBackWithoutTheBrowser() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        plan.renewals = [.failure(.network), .success(Date().addingTimeInterval(3600))]
        let scene = Studio(connection: plan)
        scene.resume()
        #expect(scene.resuming)
        #expect(!scene.locked)
        await scene.resumed()
        // The first try failed, which nobody has to wait out. Asking again starts the next one at once.
        #expect(scene.resuming && scene.signInIssue == PlanSignInError.network.localizedDescription)
        await scene.resumed()
        #expect(scene.signedIn && scene.signInIssue == nil && scene.error == nil)
        #expect(!scene.resuming)
        #expect(plan.connections == 0)
        #expect(plan.renewed == 2)
    }

    @Test func aRefusedReconnectLeavesASignedOutApp() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        let scene = Studio(connection: plan)
        scene.resume()
        await scene.resumed()
        #expect(!scene.signedIn)
        #expect(!scene.resuming)
        #expect(scene.signInIssue == ConnectionError.expired.localizedDescription)
    }

    @Test func nothingSavedMeansNoReconnect() {
        let plan = FictionalPlan()
        let scene = Studio(connection: plan)
        scene.resume()
        #expect(!scene.resuming)
        #expect(plan.renewed == 0)
    }

    @Test func accessIsRenewedBeforeItEnds() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        plan.expiresAt = Date().addingTimeInterval(0.4)
        plan.renewals = [.success(Date().addingTimeInterval(3600))]
        let scene = try await connected(plan)
        while plan.renewed == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(scene.signedIn)
        #expect(plan.renewed == 1)
        #expect(plan.disconnects == 0)
    }

    @Test func aRequestAfterSleepRenewsFirst() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        let scene = try await connected(plan)
        plan.expiresAt = Date().addingTimeInterval(-5)
        plan.renewals = [.success(Date().addingTimeInterval(3600))]
        plan.answer = { _ in "ok" }
        #expect(try await scene.windowResponse("hello", model: scene.model) == "ok")
        #expect(scene.signedIn)
        #expect(plan.renewed == 1)
    }

    @Test func aRenewalDuringARequestKeepsTheAnswer() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        plan.answer = { _ in "ok" }
        plan.during = { plan.expiresAt = Date().addingTimeInterval(3600) }
        #expect(try await scene.windowResponse("hello", model: scene.model) == "ok")
        #expect(scene.signedIn)
        // The old access may have ended before the answer came.
        plan.expiresAt = Date().addingTimeInterval(0.05)
        plan.during = { Thread.sleep(forTimeInterval: 0.06); plan.expiresAt = Date().addingTimeInterval(3600) }
        #expect(try await scene.windowResponse("hello", model: scene.model) == "ok")
        #expect(scene.signedIn)
    }

    @Test func aRenewalThatMayPassLaterNeverSignsOut() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        plan.renewals = [.failure(.exchangeFailed), .failure(.storage), .success(Date().addingTimeInterval(3600))]
        for error in [PlanSignInError.exchangeFailed, .storage, .network, .serverError] { #expect(PlanConnection.canRetry(error)) }
        plan.renewals.removeFirst()
        let scene = Studio(connection: plan)
        scene.resume()
        await scene.resumed()
        await scene.resumed()
        #expect(scene.signedIn && plan.renewed == 2 && plan.disconnects == 0)
    }

    @Test func aFailedSignInKeepsTheEarlierOne() async throws {
        let plan = FictionalPlan()
        plan.renewable = true
        plan.expiresAt = nil
        plan.renewals = [.success(Date().addingTimeInterval(3600))]
        plan.failure = .network
        let scene = Studio(connection: plan)
        scene.signIn()
        try await settle(scene)
        #expect(plan.disconnects == 0)
        await scene.resumed()
        #expect(scene.signedIn)
        #expect(plan.connections == 1 && plan.renewed == 1)
    }

    @Test func revokedAccessEndsTheSessionEverywhere() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        var ends = 0
        scene.signedOut = { ends += 1 }
        plan.ended?()
        #expect(!scene.signedIn && ends == 1)
        #expect(scene.error == ConnectionError.expired.localizedDescription)
    }

    @Test func aSignOutThatCouldNotDeleteTheKeySaysSo() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        plan.deletionFails = true
        scene.disconnect()
        #expect(!scene.signedIn)
        #expect(scene.error?.contains("could not delete the saved sign-in") == true)
    }

    @Test func signingOutFromThePanelWorksDuringAnything() async throws {
        let plan = FictionalPlan()
        let scene = try await connected(plan)
        scene.reviewConnectionTest()
        #expect(scene.locked)
        scene.disconnect()
        #expect(scene.signedIn)
        scene.signOut()
        #expect(!scene.signedIn && !scene.locked)
    }
}
