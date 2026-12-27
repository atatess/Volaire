import AppKit
import Foundation

/// Failures carry fixed text only. Server messages, URLs and tokens never reach them.
public enum PlanSignInError: Error, Equatable, LocalizedError {
    case alreadyInProgress
    case browserUnavailable
    case callbackUnavailable
    case timedOut
    case declined
    case scopeRejected
    case rateLimited
    case serverError
    case temporarilyUnavailable
    case invalidCallback
    case network
    case exchangeFailed
    case invalidGrant
    case invalidClient
    case invalidIdentity
    case accountMismatch
    case planNotGranted
    case storage
    /// The user refused Volaire access to its own Keychain item. Asking again would only show the same prompt.
    case storageDeclined

    public var errorDescription: String? {
        switch self {
        case .alreadyInProgress: "A sign-in is already in progress."
        case .browserUnavailable: "The browser could not be opened."
        case .callbackUnavailable: "Volaire could not listen for the sign-in response."
        case .timedOut: "Sign-in timed out."
        case .declined: "Sign-in was declined."
        case .scopeRejected: "OpenAI did not accept the permissions Volaire asked for."
        case .rateLimited: "OpenAI is limiting sign-in requests. Wait before trying again."
        case .serverError: "OpenAI had a server error during sign-in. Try again later."
        case .temporarilyUnavailable: "OpenAI sign-in is temporarily unavailable. Try again later."
        case .invalidCallback: "The sign-in response was not valid."
        case .network: "OpenAI could not be reached."
        case .invalidGrant: "This sign-in code could not be used. Start a new sign-in."
        case .invalidClient: "OpenAI rejected the registration. Check the connected account. If the registration is no longer valid, use Forget registration and review the new app’s limit after signing in."
        case .exchangeFailed: "OpenAI did not complete the sign-in."
        case .invalidIdentity: "The signed-in identity could not be verified."
        case .accountMismatch:
            "That is not the ChatGPT account saved for Volaire. Forget Volaire's registration to switch accounts."
        case .planNotGranted: "ChatGPT plan usage was not allowed."
        case .storageDeclined: "Volaire was not allowed to read its saved sign-in in the Keychain. Sign in again, and choose Always Allow if macOS asks."
        case .storage: "Volaire could not use the Keychain. After a rebuild, macOS may ask again for access to the saved registration."
        }
    }
}

/// Volaire's own Sign in with ChatGPT registration on this Mac.
///
/// The access token is handed to the caller, who should keep it in memory only. The renewal
/// token stays in the Keychain, is replaced at every use, and is deleted by `disconnect()`.
@MainActor
public final class PlanSignIn {
    struct Dependencies {
        var store: any SecretStore
        var open: @MainActor (URL) -> Bool
        var send: Transport
        var now: @Sendable () -> Date = { Date() }
        var browserTimeout: Duration = .seconds(300)
        var departure: Departure = Departure()
    }

    /// Remembers a sign-out whose saved token the Keychain would not delete, so it is never used again.
    struct Departure {
        var pending: @MainActor () -> Bool = { false }
        var set: @MainActor (Bool) -> Void = { _ in }

        static let saved: Departure = {
            let key = "app.volaire.signed-out"
            return Departure(pending: { UserDefaults.standard.bool(forKey: key) }, set: {
                if $0 { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            })
        }()
    }

    private struct Grant {
        let accessToken: String
        let expiresAt: Date
    }

    private struct Registration: Codable {
        var clientID: String
        var subject: String
        var planGranted: Bool
        /// What the client was registered to ask for. OpenAI refuses anything beyond it.
        /// Missing in registrations from before 0.10.
        var scope: String?
    }

    private let dependencies: Dependencies
    private var attempt: Task<Grant, any Error>?
    /// Issued by a callback whose code exchange has not succeeded yet. Reusing it for the
    /// next try avoids registering a second client.
    private var unfinishedClientID: String?
    private var knownRegistered: Bool?
    /// The newest renewal token while the Keychain refuses it. OpenAI has already ended the one before.
    private var unsaved: String?
    /// Kept after the first look, so macOS asks for the Keychain at most once per launch.
    private var knownRegistration: Registration?
    private var knownRenewal: String?
    /// Counts sign-outs.
    private var departures = 0
    /// Writes to the Keychain that are under way.
    private var writes = 0
    /// The user refused to let Volaire save its sign-in. Asking again would only show the same prompt.
    public private(set) var saveDeclined = false

    /// When the token from the last successful `signIn()` expires, from the server's
    /// `expires_in`. `nil` before the first success and after `disconnect()`.
    public private(set) var expiresAt: Date?

    public convenience init() {
        self.init(Dependencies(
            store: KeychainStore(),
            open: { NSWorkspace.shared.open($0) },
            send: liveTransport(),
            departure: .saved
        ))
    }

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        if dependencies.departure.pending(), (try? dependencies.store.delete(.renewal)) != nil { dependencies.departure.set(false) }
    }

    /// Whether a client registration is saved. It does not mean a token is available or
    /// that plan usage was allowed.
    public var registered: Bool {
        if let knownRegistered { return knownRegistered }
        guard let saved = try? dependencies.store.contains(.registration) else { return false }
        knownRegistered = saved
        return saved
    }

    /// Opens the system browser and returns a freshly authorized plan access token.
    /// Call only in response to a user action. Cancel the calling task to stop.
    /// Throws `PlanSignInError` or `CancellationError`.
    public func signIn() async throws -> String {
        // A renewal that signing out has cancelled is only winding down.
        while let old = attempt, old.isCancelled {
            try Task.checkCancellation()
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard attempt == nil else { throw PlanSignInError.alreadyInProgress }
        let task = Task { try await authorize() }
        attempt = task
        defer { attempt = nil }
        let grant = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        // A disconnect can land after the attempt finished but before this resumes.
        guard !task.isCancelled else { throw CancellationError() }
        expiresAt = grant.expiresAt
        return grant.accessToken
    }

    /// Whether access can be renewed without the browser.
    /// A Keychain that does not answer says nothing about it, so the sign-in then still counts.
    public var renewable: Bool {
        unsaved != nil || knownRenewal != nil || !dependencies.departure.pending() && (try? dependencies.store.contains(.renewal)) ?? true
    }

    /// True while quitting would lose the way back to this sign-in.
    public var hasUnsavedRenewal: Bool { unsaved != nil && !saveDeclined || writes > 0 }

    /// Tries again to save a renewal token that the Keychain refused.
    public func saveRenewal() async {
        guard let unsaved, !saveDeclined, writes == 0 else { return }
        await keep(unsaved)
    }

    /// Saves a renewal token. A Keychain that is asking the user holds nobody up for longer than a moment.
    private func keep(_ token: String) async {
        knownRenewal = token
        unsaved = token
        guard !saveDeclined else { return }
        let mine = departures
        writes += 1
        Task {
            defer { writes -= 1 }
            do {
                try await write(Data(token.utf8), .renewal)
                if mine == departures, unsaved == token { unsaved = nil }
            } catch { if mine == departures { saveDeclined = error as? PlanSignInError == .storageDeclined } }
            // Signing out while macOS was asking wins over what was saved.
            if mine != departures, knownRenewal == nil { try? dependencies.store.delete(.renewal) }
        }
        for _ in 0..<100 where writes > 0 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Returns new access without opening the browser, or nil when the user has to sign in.
    /// A temporary failure throws and keeps the saved token.
    public func renew() async throws -> String? {
        guard attempt == nil else { throw PlanSignInError.alreadyInProgress }
        guard let registration = try await loadRegistration(), registration.planGranted else { return nil }
        if knownRenewal == nil, dependencies.departure.pending() { return nil }
        if knownRenewal == nil { knownRenewal = try await savedRenewal() }
        guard attempt == nil else { throw PlanSignInError.alreadyInProgress }
        guard var token = knownRenewal else { return nil }
        var tries = 0
        while true {
            tries += 1
            let used = token
            let task = Task { try await renewal(used, registration) }
            attempt = task
            defer { attempt = nil }
            do {
                // Not tied to the caller: the server has replaced the token once the request arrives,
                // so the answer must be saved even if nobody waits for it.
                let grant = try await task.value
                guard !task.isCancelled else { throw CancellationError() }
                expiresAt = grant.expiresAt
                return grant.accessToken
            } catch let error as PlanSignInError where [.invalidGrant, .invalidClient, .planNotGranted, .accountMismatch].contains(error) {
                guard !task.isCancelled else { throw CancellationError() }
                // A Keychain that does not answer may hold a newer token, so this is no refusal yet.
                let now = try await savedRenewal()
                guard !task.isCancelled else { throw CancellationError() }
                // Another running copy of Volaire may have used the token first and saved its replacement.
                if let now, now != used, unsaved == nil, tries == 1 {
                    token = now
                    knownRenewal = now
                    continue
                }
                unsaved = nil
                knownRenewal = nil
                if now == used { try? dependencies.store.delete(.renewal) }
                return nil
            }
        }
    }

    private func savedRenewal() async throws -> String? {
        try await read(.renewal).map { String(decoding: $0, as: UTF8.self) }
    }

    /// macOS may show a prompt and hold the caller until it is answered, so this never runs on the main thread.
    private func read(_ item: SecretItem) async throws -> Data? {
        let store = dependencies.store, mine = departures
        let data = try await Self.away(on: .global(qos: .userInitiated)) { try store.read(item) }
        // Signing out while macOS was asking wins over what was read.
        guard mine == departures else { throw CancellationError() }
        return data
    }

    /// Saves in order, for the same reason away from the main thread.
    private func write(_ data: Data, _ item: SecretItem) async throws {
        let store = dependencies.store
        try await Self.away(on: writer) { try store.write(data, item) }
    }
    private let writer = DispatchQueue(label: "app.volaire.keychain", qos: .userInitiated)

    /// Runs `work` on `queue`. Cancelling stops the wait at once, though not the work.
    private nonisolated static func away<T: Sendable>(on queue: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let (answers, sink) = AsyncThrowingStream<T, any Error>.makeStream()
        queue.async {
            do { sink.yield(try work()); sink.finish() } catch { sink.finish(throwing: error) }
        }
        for try await answer in answers { return answer }
        throw CancellationError()
    }

    private func renewal(_ token: String, _ registration: Registration) async throws -> Grant {
        // A Mac that sleeps or quits between the request and the save would lose the new token.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .suddenTerminationDisabled, .automaticTerminationDisabled], reason: "Renewing the ChatGPT sign-in")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let requestedAt = dependencies.now()
        let tokens = try await exchange(OpenAI.renewalRequest(token: token, clientID: registration.clientID))
        if let id = tokens.id_token, Self.unverifiedSubject(id) != registration.subject { throw PlanSignInError.accountMismatch }
        // A renewal that says nothing about permissions keeps the ones already granted.
        guard tokens.scope == nil || tokens.grantsPlanUsage else { throw PlanSignInError.planNotGranted }
        // A sign-out that arrived meanwhile wins over the new token.
        try Task.checkCancellation()
        if let next = tokens.refresh_token { await keep(next) }
        let expiry = requestedAt.addingTimeInterval(tokens.expires_in)
        guard tokens.isUsableBearer, dependencies.now() < expiry else { throw PlanSignInError.exchangeFailed }
        return Grant(accessToken: tokens.access_token, expiresAt: expiry)
    }

    /// The token came straight from OpenAI over TLS, so this only guards against a mixed-up account.
    private static func unverifiedSubject(_ token: String) -> String? {
        struct Claims: Decodable { let sub: String }
        let parts = token.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URL: parts[1]) else { return nil }
        return try? JSONDecoder().decode(Claims.self, from: data).sub
    }

    /// Signs out locally: stops any sign-in, deletes the renewal token and clears `expiresAt`.
    /// The caller must discard its token. The account and client registration stay, so the next
    /// sign-in reuses the same client and the spending settings chosen for it in ChatGPT. Access
    /// already granted remains until the token expires or the user disconnects Volaire in ChatGPT
    /// Settings.
    public func disconnect() throws {
        attempt?.cancel()
        departures += 1
        expiresAt = nil
        unsaved = nil
        knownRenewal = nil
        dependencies.departure.set(true)
        try dependencies.store.delete(.renewal)
        dependencies.departure.set(false)
    }

    /// Signs out and also deletes the saved registration, so the next sign-in registers a
    /// new client, possibly for another account. Spending settings chosen for the old client
    /// may not carry over. The host ID stays because it identifies this Mac, not the account.
    public func forgetRegistration() throws {
        try disconnect()
        unfinishedClientID = nil
        knownRegistered = nil
        knownRegistration = nil
        try dependencies.store.delete(.registration)
        knownRegistered = false
    }

    private func authorize() async throws -> Grant {
        try Task.checkCancellation()
        // A client registered for other permissions cannot get new ones, so a new one is registered.
        // The old one stays saved until that succeeds.
        let saved = try await loadRegistration().flatMap { $0.scope == OpenAI.requestedScope ? $0 : nil }
        let hostID = try await loadHostID()
        let knownClientID = saved?.clientID ?? unfinishedClientID
        let secrets = try AttemptSecrets()

        let receiver = try await LoopbackReceiver.start { secrets.interpret(query: $0) }
        defer { receiver.stop() }
        try Task.checkCancellation()

        let url = secrets.authorizationURL(
            clientID: knownClientID,
            hostID: hostID,
            redirectURI: receiver.redirectURI,
            // A returning sign-in shows no consent screen, so ask again after a refusal.
            forceConsent: saved?.planGranted == false
        )
        guard dependencies.open(url) else { throw PlanSignInError.browserUnavailable }

        let callback = try await receiver.callback(within: dependencies.browserTimeout)
        receiver.stop()
        try Task.checkCancellation()

        let code: String
        let clientID: String
        switch callback {
        case .declined: throw PlanSignInError.declined
        case let .failed(error): throw error
        case .invalid: throw PlanSignInError.invalidCallback
        case let .code(value, issuedClientID):
            code = value
            clientID = try Self.resolveClientID(known: knownClientID, issued: issuedClientID)
        }
        if saved == nil { unfinishedClientID = clientID }

        // Fetch public keys before consuming the one-time code.
        let (jwks, keyStatus) = try await dependencies.send(URLRequest(url: OpenAI.jwks))
        guard keyStatus == 200 else { throw Self.failure(status: keyStatus) }
        try Task.checkCancellation()
        let requestedAt = dependencies.now()
        let tokens = try await exchange(secrets.tokenRequest(
            code: code, clientID: clientID, redirectURI: receiver.redirectURI))
        let subject: String
        do {
            subject = try IDTokenValidator(
                clientID: clientID, nonce: secrets.nonce, accessToken: tokens.access_token, now: dependencies.now()
            ).subject(of: tokens.id_token ?? "", jwks: jwks)
        } catch PlanSignInError.invalidIdentity {
            unfinishedClientID = nil
            throw PlanSignInError.invalidIdentity
        }
        if let saved, saved.subject != subject { throw PlanSignInError.accountMismatch }

        try Task.checkCancellation()
        let granted = tokens.grantsPlanUsage, mine = departures
        try await save(Registration(clientID: clientID, subject: subject, planGranted: granted, scope: OpenAI.requestedScope))
        guard mine == departures else {
            // Forgetting the registration meanwhile wins over the one just saved.
            if knownRegistered == false { try? dependencies.store.delete(.registration) }
            throw CancellationError()
        }
        // Until here an earlier sign-in stayed usable. This one takes its place.
        unsaved = nil
        knownRenewal = nil
        saveDeclined = false
        if granted, let renewal = tokens.refresh_token {
            await keep(renewal)
            guard mine == departures else { throw CancellationError() }
        } else { try? dependencies.store.delete(.renewal) }
        dependencies.departure.set(false)
        unfinishedClientID = nil

        guard granted else { throw PlanSignInError.planNotGranted }
        let expiry = requestedAt.addingTimeInterval(tokens.expires_in)
        guard tokens.isUsableBearer, dependencies.now() < expiry
        else { throw PlanSignInError.exchangeFailed }
        return Grant(accessToken: tokens.access_token, expiresAt: expiry)
    }

    static func resolveClientID(known: String?, issued: String?) throws -> String {
        if let known {
            guard issued == nil || issued == known else { throw PlanSignInError.invalidCallback }
            return known
        }
        guard let issued, issued != OpenAI.registrationClientID, (1...256).contains(issued.utf8.count),
              issued.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { throw PlanSignInError.invalidCallback }
        return issued
    }

    // MARK: Network

    private func exchange(_ request: URLRequest) async throws -> TokenResponse {
        let (data, status) = try await dependencies.send(request)
        if status == 400 || status == 401 {
            struct Denial: Decodable {
                struct Detail: Decodable { let code: String? }
                let code: String?
                enum Key: CodingKey { case error }
                init(from decoder: any Decoder) throws {
                    let values = try decoder.container(keyedBy: Key.self)
                    code = try (try? values.decode(String.self, forKey: .error)) ?? values.decode(Detail.self, forKey: .error).code
                }
            }
            switch (try? JSONDecoder().decode(Denial.self, from: data))?.code {
            case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                 "refresh_token_invalidated", "refresh_token_reused": throw PlanSignInError.invalidGrant
            case "invalid_client": throw PlanSignInError.invalidClient
            case "invalid_scope": throw PlanSignInError.scopeRejected
            default: break
            }
        }
        guard status == 200 else { throw Self.failure(status: status) }
        guard let tokens = try? JSONDecoder().decode(TokenResponse.self, from: data)
        else { throw PlanSignInError.exchangeFailed }
        return tokens
    }

    private static func failure(status: Int) -> PlanSignInError {
        switch status {
        case 429: .rateLimited
        case 503: .temporarilyUnavailable
        case 500...599: .serverError
        default: .exchangeFailed
        }
    }

    // MARK: Storage

    private func loadRegistration() async throws -> Registration? {
        if let knownRegistration { return knownRegistration }
        guard let data = try await read(.registration) else { return nil }
        guard let saved = try? JSONDecoder().decode(Registration.self, from: data)
        else { throw PlanSignInError.storage }
        knownRegistration = saved
        return saved
    }

    private func save(_ registration: Registration) async throws {
        guard let data = try? JSONEncoder().encode(registration) else { throw PlanSignInError.storage }
        let mine = departures
        try await write(data, .registration)
        guard mine == departures else { return }
        knownRegistered = true
        knownRegistration = registration
    }

    private func loadHostID() async throws -> String {
        let prefix = "urn:uuid:"
        if let data = try await read(.hostID) {
            let value = String(decoding: data, as: UTF8.self)
            guard value.hasPrefix(prefix), UUID(uuidString: String(value.dropFirst(prefix.count))) != nil
            else { throw PlanSignInError.storage }
            return value
        }
        let value = prefix + UUID().uuidString.lowercased()
        try await write(Data(value.utf8), .hostID)
        return value
    }
}
