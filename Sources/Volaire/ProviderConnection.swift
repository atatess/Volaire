import Foundation
import VolaireAuth
import VolaireTransport

/// Uses the ChatGPT plan, or another provider once the user has set one up. Only one of them is signed in at a time.
@MainActor
final class ProviderConnection: PlanConnecting {
    struct Account: Codable, Equatable {
        var provider: Provider
        var key: String
    }

    private let plan: any PlanConnecting
    private let vault: ProviderVault
    private let check: @Sendable (Account) async throws -> Void
    private var account: Account?
    /// It is in the Keychain, which is read only when it is needed.
    private var isSaved: Bool
    private var isOpen = false
    private var client: LiveClient?
    private var changes = 0

    init(plan: any PlanConnecting = PlanConnection(), vault: ProviderVault = .keychain,
         check: @escaping @Sendable (Account) async throws -> Void = { try await $0.provider.check(key: $0.key) }) {
        (self.plan, self.vault, self.check) = (plan, vault, check)
        isSaved = (try? vault.exists()) == true
    }

    private var isOther: Bool { account != nil || isSaved }

    var provider: Provider? { account?.provider }
    /// A key has no end that anybody knows of.
    var expiresAt: Date? { isOther ? (isOpen ? .distantFuture : nil) : plan.expiresAt }
    var renewable: Bool { isOther ? isSaved : plan.renewable }
    var session: Int { changes + plan.session }
    var ended: (@MainActor () -> Void)? {
        get { plan.ended }
        set { plan.ended = newValue }
    }
    var settling: Bool { plan.settling }
    func settle() async { await plan.settle() }
    func save() async -> Bool { isOther ? true : await plan.save() }

    func use(_ provider: Provider?, key: String) throws {
        guard let provider else { return try leave() }
        guard Provider.isKey(key) else { throw Provider.Problem.key }
        close()
        account = Account(provider: provider, key: key)
        // What was saved before belongs to another account. The new one is saved once it has worked.
        if isSaved { try vault.delete() }
        isSaved = false
    }

    private func load() async throws -> Account? {
        if let account { return account }
        guard isSaved else { return nil }
        let mine = changes, vault = vault
        // macOS may ask the user first, and the interface must not wait for that.
        let data = try await Task.detached { try vault.read() }.value
        guard mine == changes else { throw CancellationError() }
        account = data.flatMap { try? JSONDecoder().decode(Account.self, from: $0) }
        if account == nil { isSaved = false }
        return account
    }

    private func open() async throws -> [PlanModel]? {
        guard let account = try await load() else { return nil }
        let mine = changes
        try await check(account)
        try Task.checkCancellation()
        guard mine == changes else { throw CancellationError() }
        if !isSaved {
            try vault.write(JSONEncoder().encode(account))
            isSaved = true
            // Its sign-in would otherwise come back by itself after the key is removed.
            if plan.renewable || plan.expiresAt != nil { try plan.disconnect() }
        }
        isOpen = true
        return [PlanModel(id: account.provider.model, name: account.provider.model)]
    }

    func connect() async throws -> [PlanModel] {
        if isOther, let models = try await open() { return models }
        return try await plan.connect()
    }

    func resume() async throws -> [PlanModel]? { isOther ? try await open() : try await plan.resume() }
    func renew() async throws -> Date? { isOther ? expiresAt : try await plan.renew() }

    func live(after refused: LiveClient?) async throws -> LiveClient {
        guard isOther else { return try await plan.live(after: refused) }
        // Asking again with the same key changes nothing.
        if refused != nil { throw PlanError.unauthorized }
        guard isOpen, let account else { throw ConnectionError.expired }
        if let client { return client }
        let live = LiveClient(provider: account.provider, key: account.key)
        client = live
        return live
    }

    func complete(model: String, input: String) async throws -> String {
        guard isOther else { return try await plan.complete(model: model, input: input) }
        let mine = changes
        var reply = ""
        for try await event in try await live(after: nil).respond(LiveRequest(model: model, instructions: "", fresh: [.user([.text(input)])])) {
            if case .words(let piece, _) = event { reply += piece }
        }
        try Task.checkCancellation()
        guard mine == changes else { throw ConnectionError.expired }
        guard !reply.isEmpty else { throw PlanError.emptyOutput }
        return reply
    }

    private func close() {
        changes += 1
        if let client { Task { await client.close() } }
        (client, isOpen, account) = (nil, false, nil)
    }

    private func leave() throws {
        close()
        guard isSaved else { return }
        isSaved = false
        try vault.delete()
    }

    func disconnect() throws { if isOther { try leave() } else { try plan.disconnect() } }

    func forget() throws {
        try leave()
        try plan.forget()
    }
}
