import Foundation
import VolaireAuth
import VolaireTransport

/// The desktop UI never holds or displays the bearer credential.
@MainActor
protocol PlanConnecting: AnyObject, Sendable {
    var expiresAt: Date? { get }
    /// Whether access can come back without the browser.
    var renewable: Bool { get }
    /// Changes when the user signs out. Renewed access belongs to the same session.
    var session: Int { get }
    /// Called when OpenAI wants a new sign-in.
    var ended: (@MainActor () -> Void)? { get set }
    /// True while quitting would lose the way back to this sign-in.
    var settling: Bool { get }
    func settle() async
    /// Tries again to save a renewed sign-in that the Keychain refused. False once the user has said no to that.
    @discardableResult func save() async -> Bool
    func connect() async throws -> [PlanModel]
    /// Returns nil when the user has to sign in.
    func resume() async throws -> [PlanModel]?
    /// Returns the new expiry, or nil when the user has to sign in.
    func renew() async throws -> Date?
    /// The open connection for live work. Pass the one the server refused to get another.
    func live(after refused: LiveClient?) async throws -> LiveClient
    func complete(model: String, input: String) async throws -> String
    /// Ends the session at once. Throws when the saved sign-in could not be deleted.
    func disconnect() throws
    func forget() throws
    /// The service in use, if it is not ChatGPT.
    var provider: Provider? { get }
    /// The next `connect` uses this service, or ChatGPT if it is nil.
    func use(_ provider: Provider?, key: String) throws
}

extension PlanConnecting {
    var settling: Bool { false }
    func settle() async {}
    func save() async -> Bool { true }
    var provider: Provider? { nil }
    func use(_ provider: Provider?, key: String) throws {}
}

@MainActor
final class PlanConnection: PlanConnecting {
    private let auth: PlanSignIn
    private var access: String?
    private var allowed = Set<String>()
    private var client: (token: String, live: LiveClient)?
    /// Clients of earlier access that may still be finishing a reply.
    private var leaving: [LiveClient] = []
    private var renewing: (session: Int, task: Task<Date?, any Error>)?
    private(set) var session = 0
    var ended: (@MainActor () -> Void)?

    init(auth: PlanSignIn = PlanSignIn()) { self.auth = auth }

    var expiresAt: Date? { auth.expiresAt }
    var renewable: Bool { auth.renewable }

    private func lasts(_ seconds: TimeInterval) -> Bool {
        access != nil && (expiresAt ?? .distantPast) > Date().addingTimeInterval(seconds)
    }

    var settling: Bool { renewing != nil || auth.hasUnsavedRenewal }

    /// A renewal takes at most 30 seconds, and leaving before its answer is saved would end the sign-in.
    static let longestSettle = 32.0

    func settle() async {
        for _ in 0..<Int(Self.longestSettle * 20) where renewing != nil { try? await Task.sleep(for: .milliseconds(50)) }
        await auth.saveRenewal()
        for _ in 0..<100 where auth.hasUnsavedRenewal { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func save() async -> Bool {
        await auth.saveRenewal()
        return !auth.saveDeclined
    }

    func renew() async throws -> Date? {
        let mine = session
        if let renewing, renewing.session == mine { return try await renewing.task.value }
        let task = Task { () -> Date? in
            guard let token = try await auth.renew() else { return nil }
            guard mine == session else { throw CancellationError() }
            access = token
            return auth.expiresAt
        }
        renewing = (mine, task)
        defer { if renewing?.task == task { renewing = nil } }
        return try await task.value
    }

    func resume() async throws -> [PlanModel]? {
        if !lasts(60) { guard try await renew() != nil else { return nil } }
        guard let token = access else { return nil }
        return try await models(token)
    }

    func live(after refused: LiveClient? = nil) async throws -> LiveClient {
        let rejected = refused != nil && refused === client?.live
        if rejected || !lasts(60) {
            let renewed = try await renew()
            guard renewed != nil || (!rejected && lasts(0)) else {
                ended?()
                throw ConnectionError.expired
            }
        }
        guard let token = access else { throw ConnectionError.expired }
        if let client, client.token == token { return client.live }
        let old = client?.live
        let live = LiveClient(token: token)
        client = (token, live)
        if let old {
            if rejected { await old.close() } else { letGo(old) }
        }
        return live
    }

    /// Earlier access works for a few more minutes, so a reply that is being written may finish.
    private func letGo(_ old: LiveClient) {
        leaving.append(old)
        Task {
            try? await Task.sleep(for: .seconds(90))
            await old.close()
            leaving.removeAll { $0 === old }
        }
    }

    func connect() async throws -> [PlanModel] {
        // A reconnect that is under way may succeed, and only one attempt can use the saved sign-in.
        // One from before a sign-out does not count.
        while let renewing, renewing.session == session { try await Task.sleep(for: .milliseconds(20)) }
        try Task.checkCancellation()
        let token: String
        if let access, lasts(0), allowed.isEmpty {
            token = access
        } else {
            // The saved sign-in stays until the new one succeeds.
            token = try await auth.signIn()
            session += 1
            allowed = []
            access = token
        }
        return try await models(token)
    }

    /// Loads the models. A refusal concerns the hourly access, so it is renewed once before anything else.
    private func models(_ token: String) async throws -> [PlanModel] {
        do { return try await catalog(token) } catch PlanError.rejected(let rejection) where rejection.status == 401 {
            guard try await renew() != nil, let next = access else {
                access = nil
                throw ConnectionError.expired
            }
            do { return try await catalog(next) } catch PlanError.rejected(let rejection) where rejection.status == 401 {
                // The next try opens the browser. The saved sign-in stays until that succeeds.
                access = nil
                throw ConnectionError.expired
            }
        } catch ConnectionError.noModels {
            access = nil
            throw ConnectionError.noModels
        }
    }

    private func catalog(_ token: String) async throws -> [PlanModel] {
        try Task.checkCancellation()
        let catalog = try await PlanClient.catalog(token: token)
        try Task.checkCancellation()
        guard !catalog.isEmpty else { throw ConnectionError.noModels }
        guard access == token, lasts(0) else { throw PlanSignInError.exchangeFailed }
        allowed = Set(catalog.map(\.id))
        return catalog
    }

    /// Whether reconnecting in the background is worth another try. A sign-in that is really over
    /// does not throw, so nearly every failure to renew it may pass: no network, a proxy page, a locked Keychain.
    static func canRetry(_ error: Error) -> Bool {
        if let error = error as? PlanSignInError { return ![.storageDeclined, .scopeRejected].contains(error) }
        return canRetryCatalog(error)
    }

    static func canRetryCatalog(_ error: Error) -> Bool {
        guard let error = error as? PlanError else { return false }
        switch error {
        case .network, .timedOut, .interrupted: return true
        case .rejected(let rejection): return [408, 429].contains(rejection.status) || (500...599).contains(rejection.status ?? 0)
        default: return false
        }
    }

    func complete(model: String, input: String) async throws -> String {
        if !lasts(0), renewable { _ = try await renew() }
        guard allowed.contains(model) else { throw PlanSignInError.planNotGranted }
        guard let token = access, lasts(0) else { throw ConnectionError.expired }
        let mine = session
        try Task.checkCancellation()
        let response: String
        do { response = try await PlanClient.complete(token: token, model: model, input: input) } catch PlanError.rejected(let rejection) where rejection.status == 401 {
            // OpenAI read nothing of a refused request, so it may be sent once more with new access.
            guard mine == session, try await renew() != nil, mine == session, let next = access else { throw ConnectionError.expired }
            response = try await PlanClient.complete(token: next, model: model, input: input)
        }
        try Task.checkCancellation()
        guard mine == session else { throw ConnectionError.expired }
        return response
    }

    func disconnect() throws {
        session += 1
        access = nil
        allowed.removeAll()
        let open = leaving + (client.map { [$0.live] } ?? [])
        Task { for live in open { await live.close() } }
        leaving = []
        client = nil
        try auth.disconnect()
    }

    func forget() throws {
        try disconnect()
        try auth.forgetRegistration()
    }
}

enum ConnectionError: LocalizedError, Equatable {
    case noModels, expired
    var errorDescription: String? {
        switch self {
        case .noModels: "ChatGPT accepted sign-in but returned no selectable models. Check plan sharing for this account and workspace."
        case .expired: "ChatGPT needs you to sign in again."
        }
    }
}
