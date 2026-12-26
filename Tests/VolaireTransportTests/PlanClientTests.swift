import Foundation
import Testing
@testable import VolaireTransport

/// Every request is answered by `Stub`; nothing reaches the network. All values are synthetic.
@Suite(.serialized)
struct PlanClientTests {
    let token = "synthetic.Token-123"

    // MARK: Success

    @Test func sendsOnlyTheDocumentedRequestAndReturnsCompletedText() async throws {
        Stub.reset(.sse(delta("Hel"), delta("lo"), completed(["Hello"])))
        let input = "  line one\nline \"two\" / é 👋  "
        #expect(try await complete(input: input) == "Hello")

        let sent = try #require(Stub.requests.first)
        #expect(Stub.requests.count == 1)
        #expect(sent.url == "https://api.openai.com/v1/responses")
        #expect(sent.method == "POST")
        #expect(sent.headers["Authorization"] == "Bearer \(token)")
        #expect(sent.headers["Content-Type"] == "application/json")
        #expect(sent.headers["Cookie"] == nil)
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(Set(body.keys) == ["model", "input", "store", "stream"])
        #expect(body["model"] as? String == "test-model")
        #expect(body["store"] as? Bool == false)
        #expect(body["stream"] as? Bool == true)
        #expect(body["input"] as? [[String: String]] == [["role": "user", "content": input]])
    }

    @Test func usesDeltasWhenTerminalEventOmitsOutput() async throws {
        Stub.reset(.sse(delta("Hel"), delta("lo"),
                        #"{"type":"response.completed","response":{"status":"completed","output":[]}}"#))
        #expect(try await complete() == "Hello")
    }

    @Test func commentaryIsNeverPartOfTheAnswer() async throws {
        let commentary = message("c", "commentary", "Thinking. ")
        let final = message("f", "final_answer", "Answer")
        let other = message("o", nil, "Other ")
        let cases: [[String]] = [
            // Terminal output present.
            [completed(items: commentary, final)],
            [completed(items: commentary, other, final)],
            [completed(items: commentary, message("f", nil, "Answer"))],
            // Terminal output absent: finished items replace it, never the mixed deltas.
            [added("c", "commentary"), delta("Thinking. "), done(commentary),
             added("f", "final_answer"), delta("Answer"), done(final), terminalWithoutOutput],
            [done(commentary), done(other), done(final), terminalWithoutOutput],
            [added("c", "commentary"), delta("Thinking. "), added("f", nil), delta("Answer"),
             done(message("f", nil, "Answer")), terminalWithoutOutput],
            // Terminal output wins over finished items.
            [done(message("f", "final_answer", "Draft")), completed(items: final)],
        ]
        for events in cases {
            Stub.reset(Reply(body: events.map { "data: \($0)\n\n" }.joined()))
            #expect(try await complete() == "Answer", "\(events)")
        }
    }

    @Test func commentaryOrUnfinishedAnswersReturnNothing() async {
        let commentary = message("c", "commentary", "Thinking. ")
        let final = message("f", "final_answer", "Answer")
        let cases: [(Reply, PlanError)] = [
            (.sse(delta("Thinking. "), completed(items: commentary)), .emptyOutput),
            (.sse(added("c", "commentary"), delta("Thinking. "), terminalWithoutOutput), .emptyOutput),
            (.sse(done(commentary), delta("Thinking. "), terminalWithoutOutput), .emptyOutput),
            (.sse(added("f", "final_answer"), delta("Ans"), terminalWithoutOutput), .invalidResponse),
            (.sse(done(message("o", nil, "Other")), added("f", "final_answer"), delta("Ans"),
                  terminalWithoutOutput), .invalidResponse),
            // The terminal event decides, whatever items finished before it.
            (.sse(done(final)), .interrupted),
            (.sse(done(final), #"{"type":"response.completed","response":{"status":"incomplete"}}"#),
             .invalidResponse),
            (.sse(done(final), #"{"type":"response.incomplete","response":{}}"#),
             .incomplete(reason: nil, requestID: nil)),
        ]
        for (reply, expected) in cases {
            Stub.reset(reply)
            #expect(await planError { try await complete() } == expected, "\(reply.body)")
        }
    }

    @Test func listsVisibleSlugsInServerOrder() async throws {
        Stub.reset(Reply(body: #"""
        {"models":[{"slug":"b","visibility":"list","display_name":"B","extra":{}},
                   {"slug":"hidden","visibility":"hide"},{"slug":"unmarked"},
                   {"slug":"a","visibility":"list"}]}
        """#))
        #expect(try await PlanClient.models(token: token, settings: settings()) == ["b", "a"])
        #expect(Stub.requests.map(\.url) == ["https://api.openai.com/v1/models"])
        #expect(Stub.requests.first?.method == "GET")
    }

    @Test func modelLabelsAreDistinctFromWireIDs() async throws {
        Stub.reset(Reply(body: #"""
        {"models":[{"slug":"one","visibility":"list","display_name":"One"},
                   {"slug":"one","visibility":"list","display_name":"Duplicate"},
                   {"slug":"two","visibility":"list","display_name":"Hidden\u202e"},
                   {"slug":"three","visibility":"list"},
                   {"slug":"four","visibility":"hide","display_name":"Hidden"}]}
        """#))
        let catalog = try await PlanClient.catalog(token: token, settings: settings())
        #expect(catalog.map(\.id) == ["one", "two", "three"])
        #expect(catalog.map(\.name) == ["One", "two", "three"])
    }

    // MARK: Stream failures

    @Test func failedResponseDiscardsPartialText() async {
        Stub.reset(.sse(delta("partial"), #"""
        {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"SECRET"}}}
        """#, headers: ["x-request-id": "req_123"]))
        let error = await planError { try await complete() }
        #expect(error == .rejected(.init(status: nil, code: "subscription_sharing_usage_limit_exceeded",
                                         param: nil, requestID: "req_123")))
        #expect(error?.errorDescription?.contains("chatgpt.com/settings/usage") == true)
        #expect(error?.errorDescription?.contains("limit set for this app") == true)
    }

    @Test(arguments: [
        #"{"type":"error","code":"server_error","message":"SECRET"}"#,
        #"{"type":"error","error":{"code":"server_error","message":"SECRET"}}"#,
        #"{"error":{"code":"server_error","message":"SECRET"}}"#,
    ])
    func errorEventAfterDeltas(event: String) async {
        Stub.reset(.sse(delta("partial"), event))
        let error = await planError { try await complete() }
        #expect(error == .rejected(.init(status: nil, code: "server_error", param: nil, requestID: nil)))
        #expect(error?.errorDescription?.contains("SECRET") == false)
    }

    @Test func otherUnsuccessfulEndings() async {
        let cases: [(Reply, PlanError)] = [
            (.sse(delta("partial"),
                  #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#),
             .incomplete(reason: "max_output_tokens", requestID: nil)),
            (.sse(delta("partial")), .interrupted),
            (.sse(delta("partial"), "[DONE]"), .interrupted),
            // A terminal event without its blank line was cut off.
            (Reply(body: "data: \(completed(["cut"]))\n"), .interrupted),
            (.sse(delta("partial"), ending: .fail(.networkConnectionLost)), .interrupted),
            (.sse(delta("partial"), "{not json"), .invalidResponse),
            (.sse(#"{"type":"response.completed","response":{"status":"failed"}}"#), .invalidResponse),
            (.sse(completed([])), .emptyOutput),
            (.sse(#"{"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}}"#),
             .refused),
            (.sse(#"{"type":"response.refusal.delta","delta":"no"}"#, completed([])), .refused),
            (Reply(ending: .fail(.notConnectedToInternet), respond: false), .network),
        ]
        for (reply, expected) in cases {
            Stub.reset(reply)
            #expect(await planError { try await complete() } == expected)
            #expect(Stub.requests.count == 1)
        }
    }

    // MARK: HTTP failures

    @Test func structuredRejectionBeforeStream() async {
        Stub.reset(Reply(status: 400, body: #"""
        {"error":{"code":"subscription_sharing_unsupported_capability","param":"input[0].content","message":"SECRET"}}
        """#))
        #expect(await planError { try await complete() } == .rejected(.init(
            status: 400, code: "subscription_sharing_unsupported_capability",
            param: "input[0].content", requestID: nil)))
    }

    @Test(arguments: [401, 403, 429, 503])
    func proseAndCredentialsAreNeverSurfaced(status: Int) async {
        Stub.reset(Reply(status: status, headers: ["x-request-id": "bad id with prose"],
                         body: #"{"detail":"SECRET","error":{"code":"Bearer synthetic.Token-123"}}"#))
        let error = await planError { try await complete() }
        #expect(error == .rejected(.init(status: status, code: nil, param: nil, requestID: nil)))
        #expect(error?.errorDescription?.contains("SECRET") == false)
        #expect(Stub.requests.count == 1)
    }

    @Test func oversizedErrorBodyKeepsStatus() async {
        Stub.reset(Reply(status: 503, body: String(repeating: "x", count: 100)))
        var limits = settings()
        limits.maxErrorBytes = 10
        #expect(await planError { try await complete(settings: limits) }
                == .rejected(.init(status: 503, code: nil, param: nil, requestID: nil)))
    }

    @Test func redirectIsNotFollowed() async {
        Stub.reset(Reply(status: 307, redirect: "https://example.invalid/steal"))
        #expect(await planError { try await complete() }
                == .rejected(.init(status: 307, code: nil, param: nil, requestID: nil)))
        #expect(Stub.requests.map(\.url) == ["https://api.openai.com/v1/responses"])
    }

    // MARK: Bounds, timeouts, cancellation

    @Test func invalidArgumentsMakeNoRequest() async {
        Stub.reset(.sse(completed(["unused"])))
        var limits = settings()
        limits.maxInputBytes = 4
        for bad in ["", "a b", "a\r\nX-Evil: 1", "é"] {
            #expect(await planError {
                try await PlanClient.complete(token: bad, model: "m", input: "hi", settings: limits)
            } == .invalidArgument)
        }
        for (model, input) in [("", "hi"), ("m n", "hi"), ("m", ""), ("m", "12345")] {
            #expect(await planError {
                try await PlanClient.complete(token: token, model: model, input: input, settings: limits)
            } == .invalidArgument)
        }
        #expect(Stub.requests.isEmpty)
    }

    @Test(arguments: [\PlanClient.Settings.maxStreamBytes, \.maxEventBytes, \.maxOutputBytes])
    func streamLimits(limit: WritableKeyPath<PlanClient.Settings, Int> & Sendable) async {
        Stub.reset(.sse(delta("0123456789"), completed(["0123456789"])))
        var limits = settings()
        limits[keyPath: limit] = 8
        #expect(await planError { try await complete(settings: limits) } == .tooLarge)
    }

    @Test func catalogLimitAndShape() async {
        Stub.reset(Reply(body: #"{"models":[]}"#))
        var limits = settings()
        limits.maxCatalogBytes = 4
        #expect(await planError { try await PlanClient.models(token: token, settings: limits) } == .tooLarge)
        Stub.reset(Reply(body: #"{"data":[]}"#))
        #expect(await planError { try await PlanClient.models(token: token, settings: settings()) }
                == .invalidResponse)
    }

    @Test func stalledStreamTimesOut() async {
        Stub.reset(.sse(delta("partial"), ending: .hang))
        var limits = settings()
        limits.idleTimeout = 1
        #expect(await planError { try await complete(settings: limits) } == .timedOut)
    }

    @Test func totalDeadlineTimesOut() async {
        Stub.reset(.sse(delta("partial"), ending: .hang))
        var limits = settings()
        limits.completionDeadline = 1
        #expect(await planError { try await complete(settings: limits) } == .timedOut)
    }

    @Test func cancellationStopsTheRequest() async throws {
        Stub.reset(.sse(delta("partial"), ending: .hang))
        let limits = settings()
        let task = Task { try await PlanClient.complete(token: token, model: "m", input: "hi", settings: limits) }
        try await wait { !Stub.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await wait { Stub.stopped }
    }

    // MARK: Helpers

    private func settings() -> PlanClient.Settings {
        var settings = PlanClient.Settings()
        settings.protocolClasses = [Stub.self]
        settings.idleTimeout = 10
        return settings
    }

    private func complete(input: String = "hi", settings limits: PlanClient.Settings? = nil) async throws -> String {
        try await PlanClient.complete(token: token, model: "test-model", input: input,
                                      settings: limits ?? settings())
    }

    private func planError<T>(_ body: () async throws -> T) async -> PlanError? {
        do {
            _ = try await body()
            Issue.record("Expected a failure")
        } catch let error as PlanError {
            return error
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        return nil
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func delta(_ text: String) -> String {
        #"{"type":"response.output_text.delta","delta":"\#(text)"}"#
    }

    private func message(_ id: String, _ phase: String?, _ text: String) -> String {
        let phase = phase.map { #""phase":"\#($0)","# } ?? ""
        return #"{"type":"message","id":"\#(id)",\#(phase)"content":[{"type":"output_text","text":"\#(text)"}]}"#
    }

    private func added(_ id: String, _ phase: String?) -> String {
        let phase = phase.map { #","phase":"\#($0)""# } ?? ""
        return #"{"type":"response.output_item.added","item":{"type":"message","id":"\#(id)"\#(phase),"content":[]}}"#
    }

    private func done(_ item: String) -> String {
        #"{"type":"response.output_item.done","item":\#(item)}"#
    }

    private let terminalWithoutOutput = #"{"type":"response.completed","response":{"status":"completed","output":[]}}"#

    private func completed(items: String...) -> String {
        #"{"type":"response.completed","response":{"status":"completed","output":[\#(items.joined(separator: ","))]}}"#
    }

    private func completed(_ texts: [String]) -> String {
        let parts = texts.map { #"{"type":"output_text","text":"\#($0)"}"# }.joined(separator: ",")
        return #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","content":[]},{"type":"message","content":[\#(parts)]}]}}"#
    }
}

struct SSEDecoderTests {
    private func payloads(_ text: String, limit: Int = 1_000) throws -> [String] {
        var decoder = SSEDecoder(maxEventBytes: limit)
        return try text.utf8.compactMap { try decoder.consume($0) }.map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func framing() throws {
        #expect(try payloads("\u{FEFF}data: a\r\n\r\n: ping\n\nevent: x\ndata:b\ndata:  c\n\ndata: d\r\rdata: cut\n")
                == ["a", "b\n c", "d"])
    }

    @Test func boundsAnEvent() {
        #expect(throws: PlanError.tooLarge) { try payloads("data: 0123456789\n\n", limit: 8) }
        #expect(throws: PlanError.tooLarge) { try payloads("data: 12\ndata: 34\ndata: 56\n\n", limit: 9) }
    }
}

private struct Reply: Sendable {
    enum Ending: Sendable { case finish, hang, fail(URLError.Code) }
    var status = 200
    var headers: [String: String] = [:]
    var body = ""
    var redirect: String?
    var ending = Ending.finish
    var respond = true

    static func sse(_ events: String..., headers: [String: String] = [:], ending: Ending = .finish) -> Reply {
        Reply(headers: headers, body: events.map { "data: \($0)\n\n" }.joined(), ending: ending)
    }
}

private struct Sent: Sendable {
    let url: String
    let method: String
    let headers: [String: String]
    let body: Data
}

private final class Stub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reply = Reply()
    nonisolated(unsafe) private static var log: [Sent] = []
    nonisolated(unsafe) private static var didStop = false

    static func reset(_ next: Reply) { lock.withLock { reply = next; log = []; didStop = false } }
    static var requests: [Sent] { lock.withLock { log } }
    static var stopped: Bool { lock.withLock { didStop } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { Self.lock.withLock { Self.didStop = true } }

    override func startLoading() {
        let sent = Sent(url: request.url?.absoluteString ?? "", method: request.httpMethod ?? "",
                        headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))
        let reply = Self.lock.withLock { Self.log.append(sent); return Self.reply }
        guard reply.respond else {
            if case .fail(let code) = reply.ending { client?.urlProtocol(self, didFailWithError: URLError(code)) }
            return
        }
        var headers = reply.headers
        headers["Content-Type"] = "text/event-stream"
        headers["Location"] = reply.redirect
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        if let redirect = reply.redirect {
            var next = request
            next.url = URL(string: redirect)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: Data(reply.body.utf8)) }
        switch reply.ending {
        case .finish: client?.urlProtocolDidFinishLoading(self)
        case .fail(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        case .hang: break
        }
    }

    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
}
