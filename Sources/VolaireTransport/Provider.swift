import Foundation

/// A model service with an OpenAI-compatible Chat Completions API, such as OpenRouter, Gemini, Anthropic, Ollama or vLLM,
/// or a coding agent on this Mac.
public struct Provider: Codable, Equatable, Sendable {
    /// Everything before `/chat/completions`.
    public let base: URL
    public let model: String
    /// Sent as `reasoning_effort`. Nil leaves the field out, because many services do not know it.
    public let effort: String?
    /// Asks through this program and its subscription, and `base` means nothing.
    public let harness: Harness?

    public enum Problem: LocalizedError, Equatable {
        case address, insecure, model, key, effort, missing(String), signedOut(String)

        public var errorDescription: String? {
            switch self {
            case .address: "Enter the full address of the API, such as https://openrouter.ai/api/v1."
            case .insecure: "Pictures of your screen may only go over https. Plain http works for a server on this Mac or in the local network, by its short name."
            case .model: "Enter the exact name of a model, as the provider writes it."
            case .key: "The API key contains characters that no key has."
            case .missing(let name): "\(name) is not installed on this Mac, or not in one of the usual places."
            case .signedOut(let name): "\(name) did not answer. Open it in Terminal and sign in there first."
            case .effort: "Reasoning effort is one word, such as low. Leave it empty if you are not sure."
            }
        }
    }

    public init(base text: String, model: String, effort: String = "") throws {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var text = trim(text)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/chat/completions") { text.removeLast("/chat/completions".count) }
        // A name or password in the address would be shown, and end up in error reports.
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, let url = parts.url else { throw Problem.address }
        switch parts.scheme?.lowercased() {
        case "https": break
        case "http": guard Self.isLocal(host) else { throw Problem.insecure }
        default: throw Problem.address
        }
        (self.model, self.effort) = try Self.settings(model, effort)
        (base, harness) = (url, nil)
    }

    public init(harness: Harness, model: String, effort: String = "") throws {
        (self.model, self.effort) = try Self.settings(model, effort)
        // It becomes an argument of a program, where it must not pass for an option.
        guard !self.model.hasPrefix("-") else { throw Problem.model }
        (base, self.harness) = (URL(string: "harness:\(harness.rawValue)")!, harness)
    }

    private static func settings(_ model: String, _ effort: String) throws -> (String, String?) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines), effort = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PlanClient.isModelName(model) else { throw Problem.model }
        guard effort.utf8.count <= 20, effort.utf8.allSatisfy({ 0x61...0x7A ~= $0 }) else { throw Problem.effort }
        return (model, effort.isEmpty ? nil : effort)
    }

    /// The host, which says where the pictures go.
    public var name: String { harness?.title ?? base.host() ?? base.absoluteString }

    /// Local servers often need no key.
    public static func isKey(_ key: String) -> Bool { key.isEmpty || PlanClient.isToken(key) }

    private static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        return ["127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".local") || !host.contains(".") && !host.contains(":")
    }

    /// Finds out whether the service answers and takes the key. Sends no user content.
    /// Not every service lists its models, so only a refused key or no answer at all counts against it.
    public func check(key: String) async throws { try await check(key: key, protocolClasses: []) }

    func check(key: String, protocolClasses: [URLProtocol.Type]) async throws {
        if let harness { return try await HarnessRunner.check(harness) }
        guard Self.isKey(key) else { throw Problem.key }
        var call = URLRequest(url: base.appending(path: "models"), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        if !key.isEmpty { call.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let session = LiveClient.session(protocolClasses)
        defer { session.invalidateAndCancel() }
        let status: Int?
        do { status = (try await session.bytes(for: call).1 as? HTTPURLResponse)?.statusCode } catch {
            try Task.checkCancellation()
            throw (error as? URLError)?.code == .timedOut ? PlanError.timedOut : PlanError.network
        }
        if let status, [401, 403].contains(status) || status >= 500 {
            throw PlanError.rejected(.init(status: status, code: nil, param: nil, requestID: nil))
        }
    }
}
