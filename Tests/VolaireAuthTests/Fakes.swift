import CryptoKit
import Foundation
import Security
@testable import VolaireAuth

enum SHA256Text {
    static func challenge(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64URL
    }

    static func accessTokenHash(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8)).prefix(16)).base64URL
    }
}

/// A throwaway key that exists only in this process.
struct SigningKey: @unchecked Sendable {
    static let shared = SigningKey()
    private let key: SecKey

    init() {
        key = SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false],
        ] as CFDictionary, nil)!
    }

    var jwks: Data {
        // PKCS #1 for a 2048-bit key: 9 header bytes, 256 modulus bytes, 2 more, then e.
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        return try! JSONSerialization.data(withJSONObject: ["keys": [
            ["kty": "EC", "kid": "ec"],
            ["kty": "RSA", "kid": "test", "use": "sig", "alg": "RS256",
             "n": Data(der[9..<265]).base64URL, "e": Data(der[267...]).base64URL],
        ]])
    }

    func sign(_ claims: [String: Any], header: [String: Any] = [:]) -> String {
        let header = ["alg": "RS256", "kid": "test"].merging(header) { $1 }
        let input = [header, claims].map {
            try! JSONSerialization.data(withJSONObject: $0).base64URL
        }.joined(separator: ".")
        let signature = SecKeyCreateSignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)! as Data
        return input + "." + signature.base64URL
    }
}

final class MemoryStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretItem: Data] = [:]
    private var fails = false
    private var full = false
    private var looks: [(item: SecretItem, onMain: Bool)] = []
    private var declines = false

    /// Every read of a secret, which is when macOS may ask the user.
    var reads: [(item: SecretItem, onMain: Bool)] { lock.withLock { looks } }
    /// The user refuses access when macOS asks.
    var declined: Bool {
        get { lock.withLock { declines } }
        set { lock.withLock { declines = newValue } }
    }

    /// Reads work, writes fail, like a Keychain that locked in between.
    var refusesWrites: Bool {
        get { lock.withLock { full } }
        set { lock.withLock { full = newValue } }
    }

    var items: [SecretItem: Data] { lock.withLock { values } }
    var broken: Bool {
        get { lock.withLock { fails } }
        set { lock.withLock { fails = newValue } }
    }

    private func access<T>(_ body: (inout [SecretItem: Data]) -> T) throws -> T {
        try lock.withLock {
            if fails { throw PlanSignInError.storage }
            return body(&values)
        }
    }

    func contains(_ item: SecretItem) throws -> Bool { try access { $0[item] != nil } }
    func read(_ item: SecretItem) throws -> Data? {
        let refusal = lock.withLock {
            looks.append((item, Thread.isMainThread))
            return declines
        }
        if refusal { throw PlanSignInError.storageDeclined }
        return try access { $0[item] }
    }
    func write(_ data: Data, _ item: SecretItem) throws {
        if refusesWrites { throw PlanSignInError.storage }
        try access { $0[item] = data }
    }
    func delete(_ item: SecretItem) throws { try access { $0[item] = nil } }
}

@MainActor
final class FakeServer {
    var tokenStatus = 200
    var deniedWith: String?
    var keyStatus = 200
    var scope: String? = World.planScope
    var expiresIn: Double = 3600
    var tokenType = "Bearer"
    var accessToken = World.accessToken
    var claims: [String: Any] = [:]
    var nonce = ""
    var refreshToken: String?
    var omitsIDToken = false
    var deniedCode: String?
    /// Renewal tokens that were already used.
    var used: Set<String> = []
    var onExchange: (@Sendable () async -> Void)?
    private(set) var exchanges: [[String: String]] = []

    func respond(to request: URLRequest) async -> (data: Data, status: Int) {
        if request.url == OpenAI.jwks { return (SigningKey.shared.jwks, keyStatus) }
        precondition(request.url == OpenAI.token)
        let form = Form.decode(String(decoding: request.httpBody!, as: UTF8.self))!.mapValues { $0[0] }
        exchanges.append(form)
        await onExchange?()
        if let deniedWith {
            return (try! JSONSerialization.data(withJSONObject: ["error": deniedWith, "error_description": "SENSITIVE"]), tokenStatus)
        }
        if let token = form["refresh_token"], used.contains(token) {
            return (Data(#"{"error":{"code":"refresh_token_reused"}}"#.utf8), 400)
        }
        if let deniedCode {
            return (try! JSONSerialization.data(withJSONObject: ["error": ["code": deniedCode, "message": "SENSITIVE"]]), tokenStatus)
        }
        let now = Date().timeIntervalSince1970
        let idToken = SigningKey.shared.sign([
            "iss": OpenAI.issuer, "sub": "user", "aud": form["client_id"]!, "nonce": nonce,
            "iat": now, "exp": now + 3600,
        ].merging(claims) { $1 })
        var body: [String: Any] = [
            "access_token": accessToken, "id_token": idToken,
            "token_type": tokenType, "expires_in": expiresIn,
        ]
        body["scope"] = scope
        body["refresh_token"] = refreshToken
        if omitsIDToken { body["id_token"] = nil }
        return (try! JSONSerialization.data(withJSONObject: body), tokenStatus)
    }
}

@MainActor
final class World {
    static let accessToken = "synthetic-access-token"
    static let clientID = "oaiapp_synthetic"
    static let planScope = "chatgpt.tokens.use.direct email openid profile resource.invoke"

    let store = MemoryStore()
    let server = FakeServer()
    private(set) var signIn: PlanSignIn!
    private(set) var authorizations: [[String: String]] = []
    private(set) var callbackStatuses: [Int] = []

    var browserOpens = true
    var browserResponds = true
    var issuedClientID: String? = World.clientID
    var stateOverride: String?
    var extraQuery = "code=synthetic-code"

    /// The same Mac and account after Volaire was opened again.
    func relaunched() -> PlanSignIn {
        let server = server
        return PlanSignIn(.init(store: store, open: { _ in false }, send: { await server.respond(to: $0) }))
    }

    init(timeout: Duration = .seconds(20)) {
        let server = server
        signIn = PlanSignIn(.init(
            store: store,
            open: { [unowned self] in browse($0) },
            send: { await server.respond(to: $0) },
            browserTimeout: timeout
        ))
    }

    private func browse(_ url: URL) -> Bool {
        precondition(url.absoluteString.hasPrefix(OpenAI.authorize + "?"))
        let query = Form.decode(url.query(percentEncoded: true)!)!.mapValues { $0[0] }
        authorizations.append(query)
        server.nonce = query["nonce"]!
        guard browserOpens else { return false }
        guard browserResponds else { return true }
        var callback = "\(query["redirect_uri"]!)?state=\(stateOverride ?? query["state"]!)&\(extraQuery)"
        if let issuedClientID { callback += "&client_id=\(issuedClientID)" }
        let target = URL(string: callback)!
        Task {
            let session = URLSession(configuration: .ephemeral)
            let response = try? await session.data(from: target).1 as? HTTPURLResponse
            callbackStatuses.append(response?.statusCode ?? 0)
        }
        return true
    }
}
