import Foundation

public struct PlanModel: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Text inference on the signed-in user's ChatGPT plan, using Volaire's own OAuth access token.
///
/// Each call makes exactly one HTTPS request to `api.openai.com` with no retries, redirects,
/// disk cache, cookies or logging.
/// https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference
public enum PlanClient {
    /// Slugs of the account's models with `visibility == "list"`, in server order.
    public static func models(token: String) async throws -> [String] {
        try await models(token: token, settings: Settings())
    }

    /// The complete output text for `input`, sent verbatim as the only user message.
    /// Partial output is discarded on any failure.
    public static func complete(token: String, model: String, input: String) async throws -> String {
        try await complete(token: token, model: model, input: input, settings: Settings())
    }

    struct Settings: Sendable {
        /// Lets tests answer requests offline.
        var protocolClasses: [URLProtocol.Type] = []
        var idleTimeout: TimeInterval = 120
        var modelsDeadline: TimeInterval = 30
        var completionDeadline: TimeInterval = 120
        var maxInputBytes = 1 << 20
        var maxCatalogBytes = 4 << 20
        var maxStreamBytes = 16 << 20
        var maxEventBytes = 4 << 20
        var maxOutputBytes = 2 << 20
        var maxErrorBytes = 64 << 10
    }

    static func models(token: String, settings: Settings) async throws -> [String] {
        try await catalog(token: token, settings: settings).map(\.id)
    }

    public static func catalog(token: String) async throws -> [PlanModel] {
        try await catalog(token: token, settings: Settings())
    }

    static func catalog(token: String, settings: Settings) async throws -> [PlanModel] {
        let request = try request("https://api.openai.com/v1/models", token: token, settings: settings)
        return try await send(request, deadline: settings.modelsDeadline, settings: settings) { bytes, _ in
            let body = try await collect(bytes, limit: settings.maxCatalogBytes)
            guard let catalog = try? JSONDecoder().decode(Catalog.self, from: body) else {
                throw PlanError.invalidResponse
            }
            var seen: Set<String> = []
            return catalog.models.compactMap { model in
                guard model.visibility == "list", let slug = model.slug,
                      isModelName(slug), seen.insert(slug).inserted else { return nil }
                let display = model.display_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let usable = !display.isEmpty && display.utf8.count <= 256 &&
                    !display.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format }
                return PlanModel(id: slug, name: usable ? display : slug)
            }
        }
    }

    static func complete(token: String, model: String, input: String,
                         settings: Settings) async throws -> String {
        guard isModelName(model), !input.isEmpty, input.utf8.count <= settings.maxInputBytes else {
            throw PlanError.invalidArgument
        }
        var request = try request("https://api.openai.com/v1/responses", token: token, settings: settings)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            Body(model: model, input: [.init(role: "user", content: input)], store: false, stream: true))

        return try await send(request, deadline: settings.completionDeadline, settings: settings) { bytes, id in
            var decoder = SSEDecoder(maxEventBytes: settings.maxEventBytes)
            var reducer = ResponseReducer(maxOutputBytes: settings.maxOutputBytes, requestID: id)
            var count = 0
            for try await byte in bytes {
                count += 1
                guard count <= settings.maxStreamBytes else { throw PlanError.tooLarge }
                if let payload = try decoder.consume(byte), let text = try reducer.consume(payload) {
                    return text
                }
            }
            throw PlanError.interrupted
        }
    }

    private static func request(_ url: String, token: String, settings: Settings) throws -> URLRequest {
        guard isToken(token), let url = URL(string: url) else { throw PlanError.invalidArgument }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: settings.idleTimeout)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Printable ASCII only, so a token cannot add headers.
    static func isToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 16 << 10 && token.utf8.allSatisfy { 0x21...0x7E ~= $0 }
    }

    static func isModelName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 256 && name.utf8.allSatisfy { 0x21...0x7E ~= $0 }
    }

    private static func send<T: Sendable>(
        _ request: URLRequest, deadline: TimeInterval, settings: Settings,
        read: (URLSession.AsyncBytes, _ requestID: String?) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = settings.idleTimeout
        configuration.timeoutIntervalForResource = deadline
        if !settings.protocolClasses.isEmpty { configuration.protocolClasses = settings.protocolClasses }
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var opened = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw PlanError.invalidResponse }
            let requestID = Identifier.request(http.value(forHTTPHeaderField: "x-request-id"))
            guard http.statusCode == 200 else {
                // The body is optional detail; the status stands if it is unreadable or oversized.
                let body = try? await collect(bytes, limit: settings.maxErrorBytes)
                let error = body.flatMap { try? JSONDecoder().decode(ErrorBody.self, from: $0) }?.error
                throw PlanError.rejected(.init(status: http.statusCode, code: Identifier.code(error?.code),
                                               param: Identifier.code(error?.param), requestID: requestID))
            }
            opened = true
            let value = try await read(bytes, requestID)
            try Task.checkCancellation()
            return value
        } catch {
            // A cancelled stream can look like a short or broken one, so cancellation wins.
            try Task.checkCancellation()
            if let error = error as? PlanError { throw error }
            if (error as? URLError)?.code == .timedOut { throw PlanError.timedOut }
            throw opened ? PlanError.interrupted : PlanError.network
        }
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw PlanError.tooLarge }
            data.append(byte)
        }
        return data
    }

    private struct Body: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        let model: String
        let input: [Message]
        let store: Bool
        let stream: Bool
    }

    private struct Catalog: Decodable {
        struct Model: Decodable { let slug: String?; let visibility: String?; let display_name: String? }
        let models: [Model]
    }

    /// Admission failures may instead be `{"detail": "..."}`, which is prose and is dropped.
    private struct ErrorBody: Decodable { let error: ServerError? }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
