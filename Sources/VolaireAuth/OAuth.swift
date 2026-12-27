import CryptoKit
import Foundation
import Security

enum OpenAI {
    static let issuer = "https://auth.openai.com"
    static let authorize = "https://auth.openai.com/api/accounts/authorize"
    static let token = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let jwks = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    static let resource = "https://api.openai.com/v1"
    /// Entry point for a first registration. Never saved or used for a code exchange.
    static let registrationClientID = "dynamic_agent_client"
    static let planScopes: Set<String> = ["resource.invoke", "chatgpt.tokens.use.direct"]
    /// `offline_access` returns a renewal token, so an hour of access does not end in a new sign-in.
    static let requestedScope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    static func renewalRequest(token: String, clientID: String) -> URLRequest {
        form([("grant_type", "refresh_token"), ("client_id", clientID), ("refresh_token", token), ("resource", resource)])
    }

    static func form(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Form.encode(fields).utf8)
        return request
    }
}

enum AuthorizationCallback: Equatable, Sendable {
    case code(String, clientID: String?)
    case declined
    case failed(PlanSignInError)
    case invalid
}

/// One-time values for a single authorization attempt.
struct AttemptSecrets: Sendable {
    let state: String
    let nonce: String
    let verifier: String

    init() throws {
        state = try Self.random()
        nonce = try Self.random()
        verifier = try Self.random()
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
        else { throw PlanSignInError.callbackUnavailable }
        return Data(bytes).base64URL
    }

    func authorizationURL(
        clientID: String?, hostID: String, redirectURI: String, forceConsent: Bool
    ) -> URL {
        var fields = [
            ("client_id", clientID ?? OpenAI.registrationClientID),
            ("ext_agent_host_id", hostID),
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", OpenAI.requestedScope),
            ("resource", OpenAI.resource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
        ]
        if clientID == nil { fields.append(("agent_name_hint", "Volaire")) }
        if forceConsent { fields.append(("prompt", "consent")) }
        return URL(string: OpenAI.authorize + "?" + Form.encode(fields))!
    }

    func tokenRequest(code: String, clientID: String, redirectURI: String) -> URLRequest {
        OpenAI.form([
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("code_verifier", verifier),
            ("redirect_uri", redirectURI),
            ("resource", OpenAI.resource),
        ])
    }

    /// Returns nil when the request does not carry this attempt's state. Any local process
    /// or web page can call the loopback port, so those requests must not end the attempt.
    func interpret(query: String) -> AuthorizationCallback? {
        guard let fields = Form.decode(query), fields["state"] == [state] else { return nil }
        guard fields.values.allSatisfy({ $0.count == 1 }) else { return .invalid }
        // Discovery advertises `iss` (RFC 9207) but the documented callback omits it.
        if let issuer = fields["iss"]?.first, issuer != OpenAI.issuer { return .invalid }
        if let error = fields["error"]?.first {
            return switch error {
            case "access_denied": .declined
            case "invalid_scope": .failed(.scopeRejected)
            case "server_error": .failed(.serverError)
            case "temporarily_unavailable": .failed(.temporarilyUnavailable)
            default: .invalid
            }
        }
        guard let code = fields["code"]?.first, !code.isEmpty else { return .invalid }
        return .code(code, clientID: fields["client_id"]?.first)
    }
}

struct TokenResponse: Decodable {
    let access_token: String
    /// A renewal may leave it out.
    let id_token: String?
    let refresh_token: String?
    let token_type: String
    let expires_in: Double
    /// Missing means unknown, which is treated as not granted.
    let scope: String?

    var grantsPlanUsage: Bool {
        OpenAI.planScopes.isSubset(of: Set((scope ?? "").split(separator: " ").map(String.init)))
    }

    var isUsableBearer: Bool {
        token_type.lowercased() == "bearer" && !access_token.isEmpty
            && access_token.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}

enum Form {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ fields: [(String, String)]) -> String {
        fields.map { name, value in
            name + "=" + value.addingPercentEncoding(withAllowedCharacters: unreserved)!
        }.joined(separator: "&")
    }

    static func decode(_ query: String) -> [String: [String]]? {
        var fields: [String: [String]] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }
            guard let name = parts[0], let value = parts.count == 2 ? parts[1] : "" else { return nil }
            fields[name, default: []].append(value)
        }
        return fields
    }
}

typealias Transport = @Sendable (URLRequest) async throws -> (data: Data, status: Int)

/// No cookies, cache or saved credentials, and no redirects. Underlying errors can quote
/// URLs, so they are replaced.
func liveTransport() -> Transport {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(configuration: configuration)
    return { request in
        do {
            let (data, response) = try await session.data(for: request, delegate: RedirectBlocker())
            guard let http = response as? HTTPURLResponse else { throw PlanSignInError.network }
            return (data, http.statusCode)
        } catch {
            try Task.checkCancellation()
            throw PlanSignInError.network
        }
    }
}

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: some StringProtocol) {
        guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4))
    }
}
