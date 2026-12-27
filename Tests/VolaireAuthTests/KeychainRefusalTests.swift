import Foundation
import Testing
@testable import VolaireAuth

private final class OddStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretItem: Data]
    private(set) var writes: [Bool] = []
    var refuseWrites = false, refuseDeletes = false, refuseReads = false
    init(_ values: [SecretItem: Data]) { self.values = values }
    var items: [SecretItem: Data] { lock.withLock { values } }
    func put(_ text: String, _ item: SecretItem) { lock.withLock { values[item] = Data(text.utf8) } }
    func contains(_ item: SecretItem) throws -> Bool { lock.withLock { values[item] != nil } }
    func read(_ item: SecretItem) throws -> Data? {
        if refuseReads { throw PlanSignInError.storage }
        return lock.withLock { values[item] }
    }
    func write(_ data: Data, _ item: SecretItem) throws {
        lock.withLock { writes.append(Thread.isMainThread) }
        if refuseWrites { throw PlanSignInError.storageDeclined }
        lock.withLock { values[item] = data }
    }
    func delete(_ item: SecretItem) throws {
        if refuseDeletes { throw PlanSignInError.storage }
        lock.withLock { values[item] = nil }
    }
}

private let registration = Data(#"{"clientID":"oaiapp_x","subject":"user","planGranted":true,"scope":"\#(OpenAI.requestedScope)"}"#.utf8)
private let good = Data(#"{"access_token":"access-2","refresh_token":"renewal-2","token_type":"Bearer","expires_in":3600}"#.utf8)

@MainActor @Suite(.timeLimit(.minutes(1))) struct KeychainRefusalTests {
    @MainActor private final class Mark { var signedOut = false }
    private let mark = Mark()

    private func auth(_ store: OddStore, _ send: @escaping Transport) -> PlanSignIn {
        PlanSignIn(.init(store: store, open: { _ in false }, send: send,
                         departure: .init(pending: { [mark] in mark.signedOut }, set: { [mark] in mark.signedOut = $0 })))
    }
    private func saved() -> OddStore { OddStore([.registration: registration, .renewal: Data("renewal-1".utf8)]) }

    @Test func aRefusedSaveIsNotRepeatedAndStaysOffTheMainThread() async throws {
        let store = saved(); store.refuseWrites = true
        let signIn = auth(store) { _ in (good, 200) }
        _ = try await signIn.renew()
        for _ in 0..<3 { await signIn.saveRenewal() }
        #expect(store.writes.count == 1, "asked again after the user said no")
        #expect(signIn.saveDeclined && !signIn.hasUnsavedRenewal)
        #expect(!store.writes.contains(true), "write blocks the main thread")
    }

    @Test func aSignOutThatCouldNotDeleteLasts() async throws {
        let store = saved()
        let signIn = auth(store) { _ in (good, 200) }
        _ = try await signIn.renew()
        store.refuseDeletes = true
        #expect(throws: PlanSignInError.storage) { try signIn.disconnect() }
        #expect(!signIn.renewable, "still counts as signed in")
        let same = try? await signIn.renew()
        let relaunched = try? await auth(store) { _ in (good, 200) }.renew()
        #expect(same == nil && relaunched == nil)
        #expect(mark.signedOut)
        store.refuseDeletes = false
        _ = auth(store) { _ in (good, 200) }
        #expect(store.items[.renewal] == nil && !mark.signedOut, "the next launch did not finish the sign-out")
    }

    /// Another copy saved a newer token and one read of the Keychain fails.
    @Test func anUnreadableKeychainKeepsANewerSignIn() async throws {
        let store = saved()
        let signIn = auth(store) { _ in
            store.put("newer", .renewal); store.refuseReads = true
            return (Data(#"{"error":"invalid_grant"}"#.utf8), 400)
        }
        let result: Result<String?, any Error>
        do { result = .success(try await signIn.renew()) } catch { result = .failure(error) }
        // nil makes Studio call disconnect(), which deletes `newer`.
        if case .success(nil) = result { Issue.record("reported as refused although a newer token is saved") }
    }

    @Test func unknownRefusalAndBrokenRegistrationThrow() async throws {
        await #expect(throws: PlanSignInError.exchangeFailed) {
            try await auth(saved()) { _ in (Data(#"{"error":"invalid_request"}"#.utf8), 400) }.renew()
        }
        await #expect(throws: PlanSignInError.exchangeFailed) {
            try await auth(saved()) { _ in (Data(#"{"error":"unauthorized_client"}"#.utf8), 400) }.renew()
        }
        let broken = OddStore([.registration: Data("{}".utf8), .renewal: Data("renewal-1".utf8)])
        await #expect(throws: PlanSignInError.storage) { try await auth(broken) { _ in (good, 200) }.renew() }
    }
}
