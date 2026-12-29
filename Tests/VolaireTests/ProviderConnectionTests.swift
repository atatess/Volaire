import Foundation
import Testing
import VolaireAuth
import VolaireTransport
import os
@testable import Volaire

@MainActor @Suite(.timeLimit(.minutes(1))) struct ProviderConnectionTests {
    private final class Box: Sendable {
        let data = OSAllocatedUnfairLock<Data?>(initialState: nil)
        var vault: ProviderVault {
            let data = data
            return ProviderVault(exists: { data.withLock { $0 != nil } }, read: { data.withLock { $0 } },
                                 write: { new in data.withLock { $0 = new } }, delete: { data.withLock { $0 = nil } })
        }
    }
    private let provider = try! Provider(base: "https://models.test/v1", model: "eyes-1")

    private func settle(_ studio: Studio) async throws { while studio.pending || studio.resuming { try await Task.sleep(for: .milliseconds(1)) } }

    @Test func aProviderTakesThePlaceOfThePlan() async throws {
        let box = Box(), plan = FictionalPlan()
        plan.renewable = true
        let studio = Studio(connection: ProviderConnection(plan: plan, vault: box.vault) { _ in })
        #expect(studio.usesPlan)
        studio.connect(to: provider, key: "k")
        try await settle(studio)
        #expect(studio.signedIn && studio.service == "models.test" && !studio.usesPlan)
        #expect(studio.model == "eyes-1" && LiveModel.pick(from: studio.models)?.id == "eyes-1")
        #expect(plan.connections == 0 && plan.disconnects == 1)
        #expect(box.data.withLock { $0 } != nil)
        _ = try await studio.connection.live(after: nil)

        // After a restart it comes back by itself.
        let next = Studio(connection: ProviderConnection(plan: FictionalPlan(), vault: box.vault) { _ in })
        next.resume()
        try await settle(next)
        #expect(next.signedIn && next.service == "models.test")

        next.disconnect()
        #expect(!next.signedIn && next.usesPlan && box.data.withLock { $0 } == nil)
        await #expect(throws: ConnectionError.expired) { try await next.connection.live(after: nil) }
    }

    @Test func aRefusedKeyIsNotKeptAndLeavesThePlanAlone() async throws {
        let box = Box(), plan = FictionalPlan()
        plan.renewable = true
        let studio = Studio(connection: ProviderConnection(plan: plan, vault: box.vault) { _ in throw PlanError.unauthorized })
        studio.connect(to: provider, key: "wrong")
        try await settle(studio)
        #expect(!studio.signedIn && studio.error != nil && box.data.withLock { $0 } == nil)
        #expect(plan.disconnects == 0 && plan.renewable)
        studio.connect(to: nil)
        try await settle(studio)
        #expect(studio.signedIn && studio.usesPlan && plan.connections == 1)
    }
}
