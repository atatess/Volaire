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
    func read(_ item: SecretItem) throws -> Data? { try access { $0[item] } }
    func write(_ data: Data, _ item: SecretItem) throws { try access { $0[item] = data } }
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
