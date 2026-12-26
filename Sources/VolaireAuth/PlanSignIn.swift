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
        case .invalidGrant: "This sign-in code could not be used. Start a new sign-in in Account."
        case .invalidClient: "OpenAI rejected the registration. Check the connected account. If the registration is no longer valid, use Forget registration and review the new app’s limit after signing in."
        case .exchangeFailed: "OpenAI did not complete the sign-in."
        case .invalidIdentity: "The signed-in identity could not be verified."
        case .accountMismatch:
            "That is not the ChatGPT account saved for Volaire. Forget Volaire's registration to switch accounts."
        case .planNotGranted: "ChatGPT plan usage was not allowed."
        case .storage: "Volaire could not use the Keychain. After a rebuild, macOS may ask again for access to the saved registration."
        }
    }
}

/// Volaire's own Sign in with ChatGPT registration on this Mac.
///
/// Tokens are never stored. Each `signIn()` runs the browser flow and hands the access
/// token to the caller, who should keep it in memory only.
@MainActor
public final class PlanSignIn {
    struct Dependencies {
        var store: any SecretStore
        var open: @MainActor (URL) -> Bool
        var send: Transport
        var now: @Sendable () -> Date = { Date() }
        var browserTimeout: Duration = .seconds(300)
    }

    private struct Grant {
        let accessToken: String
        let expiresAt: Date
    }

    private struct Registration: Codable {
        var clientID: String
        var subject: String
        var planGranted: Bool
    }

    private let dependencies: Dependencies
    private var attempt: Task<Grant, any Error>?
    /// Issued by a callback whose code exchange has not succeeded yet. Reusing it for the
    /// next try avoids registering a second client.
    private var unfinishedClientID: String?
    private var knownRegistered: Bool?

    /// When the token from the last successful `signIn()` expires, from the server's
    /// `expires_in`. `nil` before the first success and after `disconnect()`.
    public private(set) var expiresAt: Date?

    public convenience init() {
        self.init(Dependencies(
            store: KeychainStore(),
            open: { NSWorkspace.shared.open($0) },
            send: liveTransport()
        ))
    }

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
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

    /// Signs out locally: stops any sign-in and clears `expiresAt`. The caller must discard
    /// its token. The account and client registration stay, so the next sign-in reuses the
    /// same client and the spending settings chosen for it in ChatGPT. Access already granted
    /// remains until the token expires or the user disconnects Volaire in ChatGPT Settings.
    public func disconnect() throws {
        attempt?.cancel()
        expiresAt = nil
    }

    /// Signs out and also deletes the saved registration, so the next sign-in registers a
    /// new client, possibly for another account. Spending settings chosen for the old client
    /// may not carry over. The host ID stays because it identifies this Mac, not the account.
    public func forgetRegistration() throws {
        try disconnect()
        unfinishedClientID = nil
        knownRegistered = nil
        try dependencies.store.delete(.registration)
        knownRegistered = false
    }

    private func authorize() async throws -> Grant {
        try Task.checkCancellation()
        let saved = try loadRegistration()
        let hostID = try loadHostID()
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
            ).subject(of: tokens.id_token, jwks: jwks)
        } catch PlanSignInError.invalidIdentity {
            unfinishedClientID = nil
            throw PlanSignInError.invalidIdentity
        }
        if let saved, saved.subject != subject { throw PlanSignInError.accountMismatch }

        // No suspension from here on, so a disconnect cannot interleave with the save.
        try Task.checkCancellation()
        let granted = tokens.grantsPlanUsage
        try save(Registration(clientID: clientID, subject: subject, planGranted: granted))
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
            struct Denial: Decodable { let error: String }
            switch (try? JSONDecoder().decode(Denial.self, from: data))?.error {
            case "invalid_grant": throw PlanSignInError.invalidGrant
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

    private func loadRegistration() throws -> Registration? {
        guard let data = try dependencies.store.read(.registration) else { return nil }
        guard let saved = try? JSONDecoder().decode(Registration.self, from: data)
        else { throw PlanSignInError.storage }
        return saved
    }

    private func save(_ registration: Registration) throws {
        guard let data = try? JSONEncoder().encode(registration) else { throw PlanSignInError.storage }
        try dependencies.store.write(data, .registration)
        knownRegistered = true
    }

    private func loadHostID() throws -> String {
        let prefix = "urn:uuid:"
        if let data = try dependencies.store.read(.hostID) {
            let value = String(decoding: data, as: UTF8.self)
            guard value.hasPrefix(prefix), UUID(uuidString: String(value.dropFirst(prefix.count))) != nil
            else { throw PlanSignInError.storage }
            return value
        }
        let value = prefix + UUID().uuidString.lowercased()
        try dependencies.store.write(Data(value.utf8), .hostID)
        return value
    }
}
