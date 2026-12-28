import Foundation
import Network
import Testing
import os
@testable import VolaireTransport

/// A WebSocket server on this Mac that answers like the Responses API. Nothing reaches the network.
private final class SocketServer: @unchecked Sendable {
    typealias Reply = @Sendable (_ request: [String: Any], _ count: Int) -> [Action]
    enum Action { case event([String: Any]), pause(Int), close }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.socket")
    private let state = OSAllocatedUnfairLock(uncheckedState: (requests: [[String: Any]](), origins: [Int](), connections: [NWConnection](), opened: 0))
    private let reply: Reply
    private let answersPings: Bool

    var requests: [[String: Any]] { state.withLockUnchecked { $0.requests } }
    /// The connection each request came in on, counted from 1.
    var origins: [Int] { state.withLockUnchecked { $0.origins } }
    var opened: Int { state.withLockUnchecked { $0.opened } }
    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)/v1/responses")! }

    init(answersPings: Bool = true, reply: @escaping Reply) async throws {
        self.reply = reply
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        // The first ping is the client's handshake check, so a silent one is answered by hand below.
        options.autoReplyPing = answersPings
        self.answersPings = answersPings
        options.maximumMessageSize = 16 << 20
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let number = state.withLockUnchecked { $0.connections.append(connection); $0.opened += 1; return $0.opened }
            connection.start(queue: queue)
            receive(connection, number)
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        dropConnections()
    }

    func dropConnections() {
        for connection in state.withLockUnchecked({ state in defer { state.connections = [] }; return state.connections }) { connection.forceCancel() }
    }

    private func receive(_ connection: NWConnection, _ number: Int, pings: Int = 0) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let kind = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
            if kind == .ping {
                // Without automatic answers, only each connection's first ping gets one. The first connection then plays dead.
                if !answersPings, pings == 0 || number > 1 {
                    let pong = NWConnection.ContentContext(identifier: "p", metadata: [NWProtocolWebSocket.Metadata(opcode: .pong)])
                    connection.send(content: data, contentContext: pong, completion: .idempotent)
                }
                return receive(connection, number, pings: pings + 1)
            }
            if let data, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let count = state.withLockUnchecked { $0.requests.append(body); $0.origins.append(number); return $0.requests.count }
                play(reply(body, count)[...], for: body, on: connection)
            }
            receive(connection, number, pings: pings)
        }
    }

    private func play(_ actions: ArraySlice<Action>, for body: [String: Any], on connection: NWConnection) {
        guard let action = actions.first else { return }
        let rest = actions.dropFirst()
        switch action {
        case .event(let event):
            let data = try! JSONSerialization.data(withJSONObject: event)
            let context = NWConnection.ContentContext(identifier: "e", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: data, contentContext: context, completion: .contentProcessed { _ in self.play(rest, for: body, on: connection) })
        case .pause(let milliseconds):
            queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { self.play(rest, for: body, on: connection) }
        case .close:
            connection.forceCancel()
        }
    }
}

private func says(_ text: String) -> SocketServer.Action { .event(["type": "response.custom_tool_call_input.delta", "delta": text]) }
private func calls(_ id: String) -> SocketServer.Action {
    .event(["type": "response.output_item.added", "item": ["id": "i", "type": "custom_tool_call", "name": "act", "call_id": id]])
}
private func completes(_ id: String, tier: String = "fast") -> SocketServer.Action {
    .event(["type": "response.completed", "response": [
        "id": id, "status": "completed", "service_tier": tier,
        "usage": ["input_tokens": 2100, "output_tokens": 12, "input_tokens_details": ["cached_tokens": 1024],
                  "output_tokens_details": ["reasoning_tokens": 0]]]])
}
private func fails(_ code: String, param: String? = nil, status: Int = 400) -> SocketServer.Action {
    .event(["type": "error", "status": status, "error": ["code": code, "param": param as Any? ?? NSNull(), "message": "SECRET"]])
}

struct LiveClientTests {
    private func settings(_ url: URL, silence: Duration = .seconds(5)) -> LiveClient.Settings {
        var settings = LiveClient.Settings()
        settings.socket = url
        settings.http = URL(string: "https://unused.invalid/")!
        settings.protocolClasses = [LiveStub.self]
        settings.silence = silence
        return settings
    }

    private func request(_ text: String, chain: Int = 1, history: [LiveItem] = []) -> LiveRequest {
        LiveRequest(model: "gpt-test-terra", instructions: "Rules", tool: LiveTool(name: "act", description: "Acts"), history: history,
                    fresh: [.user([.text(text), .jpeg(Data([1, 2, 3]))])], chain: chain)
    }

    private func collect(_ client: LiveClient, _ request: LiveRequest) async throws -> (String, LiveUsage) {
        var text = "", usage = LiveUsage()
        for try await event in client.respond(request) {
            switch event {
            case .commands(let piece), .words(let piece, _): text += piece
            case .call, .searching, .searched: break
            case .finished(let value): usage = value
            }
        }
        return (text, usage)
    }

    @Test func continuesOneConversationOnOneConnection() async throws {
        let server = try await SocketServer { _, count in [says("click 1"), says(",2\n"), completes("resp_\(count)")] }
        defer { server.stop() }
        let client = LiveClient(token: "synthetic.Token-1", settings: settings(server.url))
        await client.warm()
        let (first, usage) = try await collect(client, request("one"))
        #expect(first == "click 1,2\n")
        #expect(usage.input == 2100 && usage.cached == 1024 && usage.output == 12 && usage.tier == "fast" && !usage.continued)
        let (_, second) = try await collect(client, request("two", history: [.user([.text("one")]), .call(id: "c1", commands: "click")]))
        #expect(second.continued)
        #expect(server.origins == [1, 1])

        let sent = server.requests
        #expect(sent.count == 2)
        #expect(Set(sent[0].keys) == ["type", "model", "instructions", "input", "store", "service_tier", "reasoning", "tools", "parallel_tool_calls"])
        #expect(sent[0]["type"] as? String == "response.create")
        #expect(sent[0]["store"] as? Bool == false)
        #expect(sent[0]["service_tier"] as? String == "priority")
        #expect((sent[0]["reasoning"] as? [String: String]) == ["effort": "none"])
        let content = try #require((sent[0]["input"] as? [[String: Any]])?.first?["content"] as? [[String: String]])
        #expect(content == [["type": "input_text", "text": "one"],
                            ["type": "input_image", "image_url": "data:image/jpeg;base64,AQID", "detail": "original"]])
        // The second turn sends only what is new.
        #expect(sent[1]["previous_response_id"] as? String == "resp_1")
        #expect((sent[1]["input"] as? [Any])?.count == 1)
        await client.close()
    }

    @Test func aNewChainSendsItsWholeHistory() async throws {
        let server = try await SocketServer { _, count in [says("x"), completes("resp_\(count)")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        _ = try await collect(client, request("one", chain: 1))
        _ = try await collect(client, request("two", chain: 2, history: [.user([.text("recap")]), .said("ok")]))
        let last = try #require(server.requests.last)
        #expect(last["previous_response_id"] == nil)
        let input = try #require(last["input"] as? [[String: Any]])
        #expect(input.count == 3)
        #expect((input[1]["content"] as? [[String: String]])?.first?["type"] == "output_text")
    }

    @Test func textArrivesBeforeTheReplyIsComplete() async throws {
        let server = try await SocketServer { _, _ in [says("first\n"), .pause(400), says("second\n"), completes("r")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        await client.warm()
        let clock = ContinuousClock(), start = clock.now
        for try await event in client.respond(request("go")) {
            #expect(event == .commands("first\n"))
            break
        }
        #expect(clock.now - start < .milliseconds(300))
    }

    @Test func anAbandonedReplyNeitherBlocksNorContaminatesTheNext() async throws {
        let server = try await SocketServer { _, count in
            count == 1 ? [says("old\n"), .pause(500), says("old again\n"), completes("resp_old")] : [says("new \(count)\n"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        for try await _ in client.respond(request("one")) { break }
        let clock = ContinuousClock(), start = clock.now
        let (text, _) = try await collect(client, request("two", history: [.user([.text("one")])]))
        #expect(text == "new 2\n")
        #expect(clock.now - start < .milliseconds(300))
        #expect(server.requests[1]["previous_response_id"] == nil)
        #expect(server.origins[1] != server.origins[0])
        try await Task.sleep(for: .milliseconds(600))
        _ = try await collect(client, request("three"))
        #expect(server.requests[2]["previous_response_id"] as? String == "resp_2")
        #expect(server.origins[2] == server.origins[1])
    }

    @Test func twoRepliesAtOnceUseTwoConnections() async throws {
        let server = try await SocketServer { _, count in [.pause(100), says("reply \(count)"), completes("resp_\(count)")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        async let one = collect(client, request("one", chain: 1))
        async let two = collect(client, request("two", chain: 2))
        let texts = try await [one.0, two.0]
        #expect(Set(texts) == ["reply 1", "reply 2"])
        #expect(Set(server.origins).count == 2)
    }

    @Test func aQuestionOnItsOwnLeavesTheConversationAlone() async throws {
        let server = try await SocketServer { body, count in
            let isAside = body["tools"] == nil
            return [.pause(isAside ? 150 : 20), says(isAside ? "yes" : "x"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        let aside = LiveRequest(model: "gpt-test-terra", instructions: "Judge", fresh: [.user([.text("this?")])])
        _ = try await collect(client, request("one"))
        // Before, during and after a turn of the conversation.
        #expect(try await collect(client, aside).0 == "yes")
        async let during = collect(client, aside)
        try await Task.sleep(for: .milliseconds(40))
        let (_, second) = try await collect(client, request("two", history: [.user([.text("one")])]))
        #expect(second.continued)
        #expect(try await during.0 == "yes")
        let (_, third) = try await collect(client, request("three", history: [.user([.text("one")])]))
        #expect(third.continued)
        let sent = server.requests
        #expect(sent.count == 5)
        #expect(sent[1]["previous_response_id"] == nil && sent[2]["previous_response_id"] == nil)
        #expect(sent[3]["previous_response_id"] as? String == "resp_1" && sent[4]["previous_response_id"] as? String == "resp_4")
        #expect(server.origins[3] == server.origins[0] && server.origins[1] != server.origins[0])
        #expect(server.origins[2] == server.origins[1])
        await client.close()
    }

    @Test func noticesAConnectionThatDiedWhileItRested() async throws {
        let server = try await SocketServer(answersPings: false) { _, count in count == 1 ? [] : [says("ok"), completes("r")] }
        defer { server.stop() }
        var settings = settings(server.url)
        settings.idle = -1
        settings.pong = .milliseconds(150)
        let client = LiveClient(token: "t", settings: settings)
        await client.warm()
        let clock = ContinuousClock(), start = clock.now
        #expect(try await collect(client, request("one")).0 == "ok")
        #expect(clock.now - start < .seconds(1))
        #expect(server.origins.first == 1 && server.origins.last != 1)
    }

    @Test func aClosedClientRefusesQuietly() async throws {
        let server = try await SocketServer { _, _ in [says("x"), .pause(2000), completes("r")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        await #expect(throws: CancellationError.self) {
            for try await _ in client.respond(request("one")) { await client.close() }
        }
        await #expect(throws: CancellationError.self) { try await collect(client, request("two")) }
        await client.warm()
        #expect(server.requests.count == 1)
    }

    @Test func reconnectsOnceWithHistoryAfterAClosedConnection() async throws {
        let server = try await SocketServer { _, count in count == 2 ? [.close] : [says("ok\(count)"), completes("resp_\(count)")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        _ = try await collect(client, request("one"))
        let (text, usage) = try await collect(client, request("two", history: [.user([.text("one")])]))
        #expect(text == "ok3" && !usage.continued)
        #expect(server.origins[2] != server.origins[1])
        #expect((server.requests[2]["input"] as? [Any])?.count == 2)
    }

    @Test func recoversWhenTheServerForgotTheConversation() async throws {
        let server = try await SocketServer { body, count in
            body["previous_response_id"] != nil ? [fails("previous_response_not_found", param: "previous_response_id")] : [says("ok"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        _ = try await collect(client, request("one"))
        let (text, _) = try await collect(client, request("two", history: [.user([.text("one")])]))
        #expect(text == "ok")
        #expect(server.requests.count == 3)
    }

    @Test func neverRepeatsAReplyThatAlreadySpoke() async throws {
        let server = try await SocketServer { _, _ in [says("click 1,2\n"), .pause(50), .close] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        var heard = ""
        await #expect(throws: (any Error).self) {
            for try await event in client.respond(request("one")) { if case .commands(let text) = event { heard += text } }
        }
        #expect(heard == "click 1,2\n")
        #expect(server.requests.count == 1)
    }

    @Test func dropsAFastModeThePlanRefuses() async throws {
        let server = try await SocketServer { body, count in
            body["service_tier"] != nil ? [fails("subscription_sharing_unsupported_capability", param: "service_tier")] : [says("ok"), completes("resp_\(count)", tier: "default")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        #expect(await client.fastAccepted)
        let (text, usage) = try await collect(client, request("one"))
        #expect(text == "ok" && usage.tier == "default")
        #expect(await !client.fastAccepted)
        _ = try await collect(client, request("two"))
        // Both names of the setting are tried once, then neither again.
        #expect(server.requests.map { $0["service_tier"] as? String } == ["priority", "fast", nil, nil])
    }

    /// The model looks things up on OpenAI's side. Nothing but the words of the question and the answer go through here.
    @Test func searchesTheWebBesideTheTool() async throws {
        let server = try await SocketServer { _, _ in [
            .event(["type": "response.output_item.added", "item": ["id": "w", "type": "web_search_call"]]),
            .event(["type": "response.output_item.done", "item": ["id": "w", "type": "web_search_call", "action": ["type": "search", "query": "release", "queries": ["release", "release date"]]]]),
            .event(["type": "response.output_item.added", "item": ["id": "f", "type": "message", "phase": "final_answer"]]),
            .event(["type": "response.output_text.delta", "item_id": "f", "delta": "In May."]), completes("r1"),
        ] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        var ask = request("when?"), events: [LiveEvent] = []
        ask.searches = true
        for try await event in client.respond(ask) { events.append(event) }
        #expect(events.dropLast() == [.searching, .searched("release”, “release date"), .words("In May.", final: true)])
        let tools = try #require(server.requests.first?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["type"] as? String } == ["namespace", "web_search"])
        // No page is loaded for it, so an address that a page made up cannot take anything along.
        #expect(tools.last?["external_web_access"] as? Bool == false)
    }

    /// A plan without the search still does everything else.
    @Test func goesOnWithoutASearchThePlanRefuses() async throws {
        let server = try await SocketServer { body, count in
            (body["tools"] as? [[String: Any]])?.count == 2 ? [fails("invalid_request_error", param: "tools[1].type")] : [says("ok"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        var ask = request("one")
        ask.searches = true
        #expect(try await collect(client, ask).0 == "ok")
        #expect(try await collect(client, ask).0 == "ok")
        #expect(server.requests.map { ($0["tools"] as? [Any])?.count } == [2, 1, 1])
    }

    /// The server may say only in a sentence what it refuses.
    @Test func triesOnceWithoutTheSearchWhenNothingElseIsNamed() async throws {
        let server = try await SocketServer { body, count in (body["tools"] as? [[String: Any]])?.count == 2 ? [fails("invalid_request_error")] : [says("ok"), completes("resp_\(count)")] }
        defer { server.stop() }
        var ask = request("one")
        ask.searches = true
        let client = LiveClient(token: "t", settings: settings(server.url))
        #expect(try await collect(client, ask).0 == "ok")
        #expect(try await collect(client, ask).0 == "ok")
        #expect(server.requests.map { ($0["tools"] as? [Any])?.count } == [2, 1, 1])
        // Something else was wrong, so the next request has the search again.
        let other = try await SocketServer { _, count in count < 3 ? [fails("invalid_request_error")] : [says("ok"), completes("resp_\(count)")] }
        defer { other.stop() }
        let second = LiveClient(token: "t", settings: settings(other.url))
        await #expect(throws: (any Error).self) { try await collect(second, ask) }
        #expect(try await collect(second, ask).0 == "ok")
        #expect(other.requests.map { ($0["tools"] as? [Any])?.count } == [2, 1, 2])
    }

    private func tools(_ server: SocketServer) -> [Int?] { server.requests.map { ($0["tools"] as? [Any])?.count } }
    private func question(_ text: String = "one", chain: Int = 1) -> LiveRequest {
        var question = request(text, chain: chain)
        question.searches = true
        return question
    }

    /// The user cuts in while the try without the search is on its way. Nobody knows then whether the search was to blame.
    @Test func aTryThatWasCutOffKeepsTheSearch() async throws {
        let server = try await SocketServer { _, count in
            switch count {
            case 1: [fails("invalid_request_error")]
            case 2: [.pause(3000), fails("invalid_request_error")]
            default: [says("ok"), completes("resp_\(count)")]
            }
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        let first = Task { try await collect(client, question()) }
        for _ in 0..<400 where server.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        first.cancel()
        _ = try? await first.value
        #expect(try await collect(client, question("two", chain: 2)).0 == "ok")
        #expect(tools(server) == [2, 1, 2])
    }

    @Test func aConnectionThatEndsDuringTheTryStillAnswers() async throws {
        let server = try await SocketServer { body, count in
            (body["tools"] as? [Any])?.count == 2 ? [fails("invalid_request_error")] : count == 2 ? [.close] : [says("ok"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        #expect(try await collect(LiveClient(token: "t", settings: settings(server.url)), question()).0 == "ok")
    }

    /// Only going on from the last reply was wrong. The whole history cures that, and the search stays.
    @Test func aBrokenContinuationIsNotBlamedOnTheSearch() async throws {
        let server = try await SocketServer { body, count in
            body["previous_response_id"] != nil && count == 2 ? [fails("invalid_request_error")] : [says("ok"), completes("resp_\(count)")]
        }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        for text in ["one", "two", "three"] { #expect(try await collect(client, question(text)).0 == "ok") }
        #expect(tools(server).last == 2)
    }

    /// One refusal that had nothing to do with the search. It would look as if leaving it out had helped.
    @Test func theSearchComesBackAfterAWhile() async throws {
        let server = try await SocketServer { _, count in count == 1 ? [fails("invalid_request_error")] : [says("ok"), completes("resp_\(count)")] }
        defer { server.stop() }
        var settings = settings(server.url)
        settings.withoutSearch = 0.4
        let client = LiveClient(token: "t", settings: settings)
        for text in ["one", "two"] { #expect(try await collect(client, question(text)).0 == "ok") }
        #expect(tools(server) == [2, 1, 1])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await collect(client, question("three")).0 == "ok")
        #expect(tools(server).last == 2)
    }

    @Test func readsTheRefusedFieldFromTheServersSentence() throws {
        func param(_ message: String) throws -> String? {
            try JSONDecoder().decode(ServerError.self, from: JSONSerialization.data(withJSONObject: ["message": message])).param
        }
        #expect(try param("Unsupported service_tier: fast") == "service_tier")
        #expect(try param("Unsupported parameter: stream_id") == "stream_id")
        #expect(try param("Unknown parameter: 'reasoning.effort'.") == "reasoning.effort")
        #expect(try param("Something else went wrong") == nil)
    }

    @Test func reportsAUsageLimitWithoutRetrying() async throws {
        let server = try await SocketServer { _, _ in [fails("subscription_sharing_usage_limit_exceeded", status: 429)] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        await #expect(throws: PlanError.rejected(.init(status: 429, code: "subscription_sharing_usage_limit_exceeded", param: nil, requestID: nil))) {
            try await collect(client, request("one"))
        }
        #expect(server.requests.count == 1)
    }

    @Test func givesUpOnASilentServer() async throws {
        let server = try await SocketServer { _, _ in [] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url, silence: .milliseconds(200)))
        await #expect(throws: PlanError.timedOut) { try await collect(client, request("one")) }
        #expect(server.requests.count == 1)
    }

    @Test func tellsCommandsNotesAndTheFinalWordApart() async throws {
        let server = try await SocketServer { _, count in count == 1 ? [
            .event(["type": "response.output_item.added", "item": ["id": "n", "type": "message", "phase": "commentary"]]),
            .event(["type": "response.output_text.delta", "item_id": "n", "delta": "Saving"]),
            calls("call_9"), says("click 1,2 Save"), completes("r1"),
        ] : [
            .event(["type": "response.output_item.added", "item": ["id": "f", "type": "message", "phase": "final_answer"]]),
            .event(["type": "response.output_text.delta", "item_id": "f", "delta": "Saved."]), completes("r2"),
        ] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        var events: [LiveEvent] = []
        for try await event in client.respond(request("one")) { events.append(event) }
        #expect(events.dropLast() == [.words("Saving", final: false), .call(id: "call_9"), .commands("click 1,2 Save")])
        events = []
        for try await event in client.respond(request("two")) { events.append(event) }
        #expect(events.dropLast() == [.words("Saved.", final: true)])
    }

    @Test func sendsTheToolAndItsResultsTheWayTheServerExpects() async throws {
        let server = try await SocketServer { _, _ in [says("x"), completes("r")] }
        defer { server.stop() }
        let client = LiveClient(token: "t", settings: settings(server.url))
        var call = request("", history: [.user([.text("save it")]), .said("On it"), .call(id: "c1", commands: "click 1,2 Save\n")])
        call.fresh = [.result(id: "c1", [.text("ran"), .jpeg(Data([1]))]), .user([.text("and close it")])]
        _ = try await collect(client, call)
        let sent = try #require(server.requests.first)
        let space = try #require((sent["tools"] as? [[String: Any]])?.first)
        #expect(space["type"] as? String == "namespace" && space["name"] as? String == "mac")
        #expect((space["tools"] as? [[String: String]]) == [["type": "custom", "name": "act", "description": "Acts"]])
        #expect(sent["parallel_tool_calls"] as? Bool == false)
        let input = try #require(sent["input"] as? [[String: Any]])
        #expect(input.map { $0["type"] as? String ?? $0["role"] as? String } == ["user", "assistant", "custom_tool_call", "custom_tool_call_output", "user"])
        #expect((input[1]["content"] as? [[String: String]]) == [["type": "output_text", "text": "On it"]])
        #expect(input[2]["call_id"] as? String == "c1" && input[2]["input"] as? String == "click 1,2 Save\n"
                && input[2]["name"] as? String == "act" && input[2]["namespace"] as? String == "mac")
        #expect((input[3]["output"] as? [[String: String]])?.map { $0["type"] } == ["input_text", "input_image"])
    }

    @Test func rejectsATokenThatCouldAddAHeader() async {
        let client = LiveClient(token: "a\r\nX: y", settings: settings(URL(string: "ws://127.0.0.1:9/")!))
        await #expect(throws: PlanError.invalidArgument) { try await collect(client, request("one")) }
    }

    @Test func usesHTTPSWithHistoryWhenSocketsAreOff() async throws {
        var settings = settings(URL(string: "ws://127.0.0.1:9/")!)
        settings.usesSocket = false
        let client = LiveClient(token: "synthetic", settings: settings)
        let (text, usage) = try await collect(client, request("two", history: [.user([.text("one")])]))
        #expect(text == "ok" && usage.output == 3)
        let body = try #require(LiveStub.bodies.withLockUnchecked { $0.last })
        #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false && body["type"] == nil)
        #expect((body["input"] as? [Any])?.count == 2)
    }
}

private final class LiveStub: URLProtocol, @unchecked Sendable {
    static let bodies = OSAllocatedUnfairLock(uncheckedState: [[String: Any]]())
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "unused.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), chunk = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 { data.append(chunk, count: count) }
            if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { Self.bodies.withLockUnchecked { $0.append(body) } }
        }
        let text = """
        data: {"type":"response.output_text.delta","delta":"ok"}

        data: {"type":"response.completed","response":{"id":"r","usage":{"input_tokens":5,"output_tokens":3}}}


        """
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
