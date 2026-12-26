import Foundation
import VolaireAuth
import VolaireTransport

/// The desktop UI never holds or displays the bearer credential.
@MainActor
protocol PlanConnecting: AnyObject {
    var expiresAt: Date? { get }
    func connect() async throws -> [PlanModel]
    func complete(model: String, input: String) async throws -> String
    func disconnect()
    func forget() throws
}

@MainActor
final class PlanConnection: PlanConnecting {
    private let auth = PlanSignIn()
    private var access: String?
    private var allowed = Set<String>()

    var expiresAt: Date? { auth.expiresAt }

    func connect() async throws -> [PlanModel] {
        let token: String
        if let access, let expiry = expiresAt, expiry > Date(), allowed.isEmpty {
            token = access
        } else {
            disconnect()
            token = try await auth.signIn()
            access = token
        }
        do {
            try Task.checkCancellation()
            let catalog = try await PlanClient.catalog(token: token)
            try Task.checkCancellation()
            guard !catalog.isEmpty else { throw ConnectionError.noModels }
            guard let expiry = expiresAt, expiry > Date() else { throw PlanSignInError.exchangeFailed }
            allowed = Set(catalog.map(\.id))
            return catalog
        } catch {
            // A temporary catalog failure does not invalidate the user’s
            // grant. Only another explicit button press repeats this GET.
            if !Self.canRetryCatalog(error) || Task.isCancelled { disconnect() }
            throw error
        }
    }

    static func canRetryCatalog(_ error: Error) -> Bool {
        guard let error = error as? PlanError else { return false }
        switch error {
        case .network, .timedOut, .interrupted: return true
        case .rejected(let rejection): return rejection.status == 429 || (500...599).contains(rejection.status ?? 0)
        default: return false
        }
    }

    func complete(model: String, input: String) async throws -> String {
        guard allowed.contains(model) else { throw PlanSignInError.planNotGranted }
        guard let token = access, let expiry = expiresAt, expiry > Date() else { throw ConnectionError.expired }
        try Task.checkCancellation()
        let response = try await PlanClient.complete(token: token, model: model, input: input)
        try Task.checkCancellation()
        guard access == token, expiry > Date() else { throw ConnectionError.expired }
        return response
    }

    func disconnect() {
        access = nil
        allowed.removeAll()
        try? auth.disconnect()
    }

    func forget() throws {
        disconnect()
        try auth.forgetRegistration()
    }
}

enum ConnectionError: LocalizedError, Equatable {
    case noModels, expired
    var errorDescription: String? {
        switch self {
        case .noModels: "ChatGPT accepted sign-in but returned no selectable models. Check plan sharing for this account and workspace."
        case .expired: "ChatGPT session expired. Sign in again in Account."
        }
    }
}
