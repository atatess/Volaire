import Foundation
import Testing
import VolaireAuth
@testable import VolaireTransport
@testable import Volaire

/// Behaves like PlanConnection: disconnect() deletes the saved sign-in.
@MainActor final class SavedPlan: PlanConnecting {
    var expiresAt: Date?
    var saved = true
    var keychainFails = false
    var renewable: Bool { saved || keychainFails }
    var session = 0
    var ended: (@MainActor () -> Void)?
    var renewals: [Result<Date?, PlanSignInError>] = []
    var connectWith: () async throws -> [PlanModel] = { [PlanModel(id: "gpt-6.1-terra", name: "Terra")] }
    var resumeWith: (() async throws -> [PlanModel]?)?
    var connects = 0
    func renew() async throws -> Date? {
        let next = renewals.isEmpty ? .failure(.network) : renewals.removeFirst()
        guard let expiry = try next.get() else { saved = false; return nil }
        expiresAt = expiry
        return expiry
    }
    func resume() async throws -> [PlanModel]? {
        if let resumeWith { return try await resumeWith() }
        return try await renew() == nil ? nil : [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
    }
    func live(after refused: LiveClient?) async throws -> LiveClient { throw ConnectionError.expired }
    func connect() async throws -> [PlanModel] { connects += 1; return try await connectWith() }
    func complete(model: String, input: String) async throws -> String { "ok" }
    func disconnect() throws { session += 1; expiresAt = nil; saved = false }
    func forget() throws { try disconnect() }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SavedSignInTests {
    private func settle(_ scene: Studio) async throws { while scene.pending { try await Task.sleep(for: .milliseconds(1)) } }

    /// Launch: renewal worked, /v1/models is slow. User clicks Continue with ChatGPT, then Stop.
    @Test func stopWhileModelsLoadKeepsTheSavedSignIn() async throws {
        let plan = SavedPlan()
        plan.resumeWith = { plan.expiresAt = Date().addingTimeInterval(3600); throw PlanError.network }
        plan.connectWith = { try await Task.sleep(for: .seconds(30)); return [] }
        let studio = Studio(connection: plan)
        studio.resume()
        try await Task.sleep(for: .milliseconds(30))
        #expect(studio.resuming && plan.expiresAt != nil)
        studio.signIn()
        try await Task.sleep(for: .milliseconds(30))
        studio.stop()
        try await settle(studio)
        #expect(plan.saved, "Stop deleted the saved sign-in")
    }

    /// The same with an answer that says nothing about the sign-in, such as a 403 for the region behind a VPN.
    @Test func aRegionRefusalKeepsTheSavedSignIn() async throws {
        let plan = SavedPlan()
        let refusal = PlanError.rejected(.init(status: 403, code: "unsupported_country_region_territory", param: nil, requestID: nil))
        plan.resumeWith = { plan.expiresAt = Date().addingTimeInterval(3600); throw refusal }
        plan.connectWith = { throw refusal }
        let studio = Studio(connection: plan)
        studio.resume()
        await studio.resumed()
        #expect(plan.saved && !studio.signedIn && !studio.resuming)
        #expect(studio.error != nil, "Nothing tells the user why they look signed out")
        studio.signIn()
        try await settle(studio)
        #expect(plan.saved, "A 403 deleted the saved sign-in")
    }

    /// Signed in, models failed, lid closed for two hours, still offline or just back. User clicks Retry models.
    @Test func retryingModelsAfterSleepKeepsTheSavedSignIn() async throws {
        let plan = SavedPlan()
        plan.connectWith = { plan.expiresAt = Date().addingTimeInterval(3600); throw PlanError.network }
        let studio = Studio(connection: plan)
        studio.signIn()
        try await settle(studio)
        #expect(studio.catalogPending)
        plan.expiresAt = Date().addingTimeInterval(-3600)
        studio.signIn()
        try await settle(studio)
        #expect(plan.saved, "Retry models deleted a sign-in that lasts 30 days")
    }

    /// One failed look into the Keychain at the moment access ends.
    @Test func aKeychainErrorAtExpiryKeepsTheSavedSignIn() async throws {
        let plan = SavedPlan()
        plan.connectWith = { plan.expiresAt = Date().addingTimeInterval(0.3); return [PlanModel(id: "gpt-6.1-terra", name: "Terra")] }
        let studio = Studio(connection: plan)
        studio.signIn()
        try await settle(studio)
        #expect(studio.signedIn)
        plan.keychainFails = true
        try await Task.sleep(for: .milliseconds(600))
        plan.keychainFails = false
        #expect(plan.saved && studio.signedIn, "A Keychain error signed the user out and deleted the sign-in")
    }

    /// The words of a wrong-account refusal are wiped by the automatic reconnect to the old account.
    @Test func aWrongAccountIsStillReported() async throws {
        let plan = SavedPlan()
        plan.resumeWith = { throw PlanSignInError.network }
        plan.connectWith = { throw PlanSignInError.accountMismatch }
        let studio = Studio(connection: plan)
        studio.resume()
        try await Task.sleep(for: .milliseconds(20))
        plan.resumeWith = { plan.expiresAt = Date().addingTimeInterval(3600); return [PlanModel(id: "gpt-6.1-terra", name: "Terra")] }
        studio.signIn()
        try await settle(studio)
        await studio.resumed()
        #expect(studio.signedIn)
        #expect(studio.error == PlanSignInError.accountMismatch.localizedDescription)
    }

    /// The user said no to macOS. Asking again and again would only show the same prompt.
    @Test func aRefusedKeychainPromptIsNotRepeated() async throws {
        let plan = SavedPlan()
        var asked = 0
        plan.resumeWith = { asked += 1; throw PlanSignInError.storageDeclined }
        plan.connectWith = { asked += 1; throw PlanSignInError.storageDeclined }
        let studio = Studio(connection: plan)
        studio.resume()
        await studio.resumed()
        #expect(asked == 1 && plan.saved && studio.error == PlanSignInError.storageDeclined.localizedDescription)
        studio.signIn()
        try await settle(studio)
        await studio.resumed()
        #expect(asked == 2 && plan.saved)
    }

    @Test func wordsThatComeBackDoNotVanishBehindNewOnes() {
        let desktop = Desktop(studio: Studio(connection: SavedPlan()))
        desktop.goal = "newer words"
        desktop.live.returned?("Send the invoice to Mia")
        #expect(desktop.goal.contains("Send the invoice to Mia"))
    }
}
