import Foundation
import Testing
import os
@testable import VolaireTransport

@Suite(.serialized) struct ProviderTests {
    private func client(effort: String = "", key: String = "synthetic") throws -> LiveClient {
        var settings = LiveClient.Settings()
        settings.provider = try Provider(base: "https://chat.invalid/v1/", model: "some/model", effort: effort)
        settings.protocolClasses = [ChatStub.self]
        return LiveClient(token: key, settings: settings)
    }

    private func request(history: [LiveItem] = [], fresh: [LiveItem] = [.user([.text("save it"), .jpeg(Data([1]))])], searches: Bool = true) -> LiveRequest {
        LiveRequest(model: "some/model", instructions: "Rules", tool: LiveTool(name: "act", description: "Acts"), searches: searches, history: history, fresh: fresh, chain: 1)
    }

    private func events(_ client: LiveClient, _ request: LiveRequest) async throws -> [LiveEvent] {
        var events: [LiveEvent] = []
        for try await event in client.respond(request) { events.append(event) }
        return events
    }

    private func call(_ arguments: String, id: String? = nil, name: String? = nil, index: Int = 0) -> String {
        var call: [String: Any] = ["index": index]
        var function: [String: Any] = ["arguments": arguments]
        if let id { call["id"] = id; call["type"] = "function" }
        if let name { function["name"] = name }
        call["function"] = function
        return chunk(["tool_calls": [call]])
    }
    private func chunk(_ delta: [String: Any], finish: String? = nil) -> String {
        let body: [String: Any] = ["choices": [["index": 0, "delta": delta, "finish_reason": finish as Any? ?? NSNull()]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
    }

    @Test func commandsArriveWhileTheyAreWritten() async throws {
        ChatStub.play([.init(chunks: [
            chunk(["role": "assistant", "content": "\n"]), call("", id: "c1", name: "act"), call(#"{"comm"#), call(#"ands": "open Notes\"#), call(#"ntype \u00"#),
            call(#"fc \"a\" \ud83d"#), call(#"\ude00"}"#), chunk([:], finish: "tool_calls"),
            #"{"choices":[],"usage":{"prompt_tokens":50,"completion_tokens":7,"prompt_tokens_details":{"cached_tokens":40}}}"#, "[DONE]",
        ])])
        let events = try await events(try client(), request())
        var usage = LiveUsage()
        (usage.input, usage.output, usage.cached) = (50, 7, 40)
        #expect(events == [.call(id: "c1"), .commands("open Notes"), .commands("\ntype "), .commands("ü \"a\" "), .commands("😀"), .finished(usage)])
    }

    @Test func wordsAreFinal() async throws {
        ChatStub.play([.init(chunks: [chunk(["content": "It is "]), chunk(["content": "June."]), chunk([:], finish: "stop"), "[DONE]"])])
        #expect(try await events(try client(), request()) == [.words("It is ", final: true), .words("June.", final: true), .finished(LiveUsage())])
    }

    @Test func aSecondCallGoesOnInTheFirst() async throws {
        ChatStub.play([.init(chunks: [
            call(#"{"commands":"open Notes"}"#, id: "a", name: "act"), call(#"{"commands":"press cmd+n"}"#, id: "b", name: "act", index: 1), chunk([:], finish: "tool_calls"), "[DONE]",
        ])])
        #expect(try await events(try client(), request()).dropLast() == [.call(id: "a"), .commands("open Notes"), .commands("\n"), .commands("press cmd+n")])
    }

    /// Half a line could be another command than the whole one, so a cut reply must end in an error, never in `finished`.
    @Test(arguments: ["length", "none", "open"]) func aCutReplyNeverCounts(how: String) async throws {
        var chunks = [call(#"{"commands":"open ~/Doc"#, id: "a", name: "act")]
        if how != "none" { chunks += [chunk([:], finish: how == "length" ? "length" : "tool_calls"), "[DONE]"] }
        ChatStub.play([.init(chunks: chunks)])
        let expected: PlanError = how == "length" ? .incomplete(reason: "length", requestID: nil) : how == "none" ? .interrupted : .invalidResponse
        await #expect(throws: expected) { try await events(try client(), request()) }
    }

    @Test(arguments: [#"{"command":"open Notes"}"#, "open Notes", #"{"commands":["open Notes"]}"#]) func otherArgumentsRunNothing(text: String) async throws {
        ChatStub.play([.init(chunks: [call(text, id: "a", name: "act"), chunk([:], finish: "tool_calls"), "[DONE]"])])
        await #expect(throws: PlanError.invalidResponse) { try await events(try client(), request()) }
    }

    @Test func anInventedToolRunsNothing() async throws {
        ChatStub.play([.init(chunks: [call(#"{"commands":"open Notes"}"#, id: "a", name: "shell"), chunk([:], finish: "tool_calls"), "[DONE]"])])
        await #expect(throws: PlanError.invalidResponse) { try await events(try client(), request()) }
    }

    @Test func theConversationTakesTheShapeOfChatCompletions() async throws {
        ChatStub.play([.init(chunks: [chunk(["content": "ok"]), chunk([:], finish: "stop"), "[DONE]"])])
        let history: [LiveItem] = [.user([.text("save it")]), .said("On it"), .call(id: "c1", commands: "click 1,2 Save\n")]
        let fresh: [LiveItem] = [.result(id: "c1", [.text("ran"), .jpeg(Data([1]))]), .user([.text("and close it")])]
        _ = try await events(try client(effort: "low"), request(history: history, fresh: fresh))
        let sent = try #require(ChatStub.requests.first)
        #expect(sent.url == "https://chat.invalid/v1/chat/completions" && sent.key == "Bearer synthetic")
        #expect(sent.body["reasoning_effort"] as? String == "low" && sent.body["stream"] as? Bool == true)
        #expect(sent.body["service_tier"] == nil && sent.body["store"] == nil)
        let messages = try #require(sent.body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "user"])
        #expect((messages[0]["content"] as? String)?.contains("web_search is not available") == true)
        let function = ((messages[2]["tool_calls"] as? [[String: Any]])?.first?["function"]) as? [String: String]
        #expect(messages[2]["content"] as? String == "On it" && function == ["name": "act", "arguments": #"{"commands":"click 1,2 Save\n"}"#])
        #expect(messages[3]["content"] as? String == "ran" && messages[3]["tool_call_id"] as? String == "c1")
        // The picture must not pass for something the user wrote.
        let parts = try #require(messages[4]["content"] as? [[String: Any]])
        #expect(parts.map { $0["type"] as? String } == ["text", "image_url", "text"])
        #expect((parts[0]["text"] as? String)?.contains("not written by the user") == true && parts[2]["text"] as? String == "and close it")
    }

    @Test func whatCameWithACallGoesBackWithIt() async throws {
        let signed = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"act","arguments":"{\"commands\":\"wait 1\"}"},"extra_content":{"google":{"thought_signature":"abc"}}}]},"finish_reason":"tool_calls"}]}"#
        ChatStub.play([.init(chunks: [signed, "[DONE]"]), .init(chunks: [chunk(["content": "ok"], finish: "stop"), "[DONE]"])])
        let client = try client()
        _ = try await events(client, request())
        _ = try await events(client, request(history: [.user([.text("save it")]), .call(id: "c1", commands: "wait 1")], fresh: [.result(id: "c1", [.text("ran")])]))
        let messages = try #require(ChatStub.requests.last?.body["messages"] as? [[String: Any]])
        let extra = (messages[2]["tool_calls"] as? [[String: Any]])?.first?["extra_content"] as? [String: [String: String]]
        #expect(extra == ["google": ["thought_signature": "abc"]])
    }

    @Test func aServiceThatCannotCountIsAskedWithoutThat() async throws {
        ChatStub.play([.init(status: 422, chunks: []), .init(chunks: [chunk(["content": "ok"], finish: "stop"), "[DONE]"]), .init(chunks: [chunk(["content": "ok"], finish: "stop"), "[DONE]"])])
        let client = try client()
        for _ in 0..<2 { #expect(try await events(client, request()).first == .words("ok", final: true)) }
        #expect(ChatStub.requests.map { $0.body["stream_options"] != nil } == [true, false, false])
    }

    @Test func aRefusedKeyIsReportedOnce() async throws {
        ChatStub.play([.init(status: 401, chunks: [])])
        await #expect(throws: PlanError.unauthorized) { try await events(try client(), request()) }
        #expect(ChatStub.requests.count == 1)
    }

    @Test func aLocalServerNeedsNoKey() async throws {
        ChatStub.play([.init(chunks: [chunk(["content": "ok"], finish: "stop")])])
        #expect(try await events(try client(key: ""), request()).first == .words("ok", final: true))
        #expect(ChatStub.requests.first?.key == nil)
    }

    @Test func aProviderIsCheckedWithoutContent() async throws {
        let provider = try Provider(base: "https://chat.invalid/v1", model: "m")
        for (status, isFine) in [(200, true), (404, true), (401, false), (403, false), (503, false)] {
            ChatStub.play([.init(status: status, chunks: [])])
            if isFine { try await provider.check(key: "k", protocolClasses: [ChatStub.self]) } else {
                await #expect(throws: PlanError.self) { try await provider.check(key: "k", protocolClasses: [ChatStub.self]) }
            }
            #expect(ChatStub.requests.map(\.url) == ["https://chat.invalid/v1/models"])
        }
    }

    @Test func addressesAreCheckedBeforeAnythingIsSent() throws {
        for good in ["https://openrouter.ai/api/v1", " http://localhost:11434/v1/ ", "http://127.0.0.1:1234/v1", "http://studio.local:8000/v1", "http://gpu-box:8000/v1"] {
            #expect(throws: Never.self) { try Provider(base: good, model: "m") }
        }
        #expect(try Provider(base: "https://a.test/v1/chat/completions", model: "m").base.absoluteString == "https://a.test/v1")
        for bad in ["http://example.com/v1", "http://192.0.2.1/v1", "http://localhost.example.com/v1"] {
            #expect(throws: Provider.Problem.insecure) { try Provider(base: bad, model: "m") }
        }
        for bad in ["", "openrouter.ai/api/v1", "ftp://a.test", "https://me:secret@a.test/v1", "https://a.test/v1?key=1"] {
            #expect(throws: Provider.Problem.address) { try Provider(base: bad, model: "m") }
        }
        #expect(throws: Provider.Problem.model) { try Provider(base: "https://a.test", model: " ") }
        #expect(!Provider.isKey("a\r\nX: y") && Provider.isKey(""))
    }
}

/// Answers like a Chat Completions server. Nothing reaches the network.
private final class ChatStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable { var status = 200; var chunks: [String] }
    struct Sent { let url: String, key: String?, body: [String: Any] }
    private static let state = OSAllocatedUnfairLock(uncheckedState: (replies: [Reply](), requests: [Sent]()))
    static func play(_ replies: [Reply]) { state.withLockUnchecked { $0 = (replies, []) } }
    static var requests: [Sent] { state.withLockUnchecked { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "chat.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 { data.append(chunk, count: count) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let sent = Sent(url: request.url!.absoluteString, key: request.value(forHTTPHeaderField: "Authorization"), body: body)
        let reply = Self.state.withLockUnchecked { state in
            state.requests.append(sent)
            return state.replies.isEmpty ? Reply(status: 500, chunks: []) : state.replies.removeFirst()
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.chunks.map { "data: \($0)\n\n" }.joined().utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
