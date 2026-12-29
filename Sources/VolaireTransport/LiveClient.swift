import Foundation

public enum LivePart: Equatable, Sendable {
    case text(String)
    case jpeg(Data)
}

/// One entry of the conversation.
public enum LiveItem: Equatable, Sendable {
    case user([LivePart])
    /// Words the model wrote to the user.
    case said(String)
    /// Commands the model gave through the tool, and what came of them.
    case call(id: String, commands: String)
    case result(id: String, [LivePart])

    public var parts: [LivePart] {
        get {
            switch self {
            case .user(let parts), .result(_, let parts): parts
            case .said, .call: []
            }
        }
        set {
            switch self {
            case .user: self = .user(newValue)
            case .result(let id, _): self = .result(id: id, newValue)
            case .said, .call: break
            }
        }
    }
}

/// The one tool the model has: it takes lines of text and can be read while it is written.
public struct LiveTool: Equatable, Sendable {
    public var name: String
    public var description: String

    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }
}

public struct LiveRequest: Sendable {
    public var model: String
    public var instructions: String
    /// Without one, the model can only answer in words.
    public var tool: LiveTool?
    /// The model may look something up on the web by itself, without a browser.
    public var searches: Bool
    public var effort: String?
    public var fast: Bool
    /// The conversation before `fresh`. It is sent only when the open connection cannot continue it.
    public var history: [LiveItem]
    public var fresh: [LiveItem]
    /// Requests with the same number continue one conversation. One without a number stands alone,
    /// and can run beside the conversation without disturbing it.
    public var chain: Int?

    public init(model: String, instructions: String, tool: LiveTool? = nil, searches: Bool = false, effort: String? = "none", fast: Bool = true,
                history: [LiveItem] = [], fresh: [LiveItem], chain: Int? = nil) {
        self.model = model
        self.instructions = instructions
        self.tool = tool
        self.searches = searches
        self.effort = effort
        self.fast = fast
        self.history = history
        self.fresh = fresh
        self.chain = chain
    }
}

public struct LiveUsage: Equatable, Sendable {
    public var input = 0
    public var cached = 0
    public var output = 0
    public var reasoning = 0
    /// The server's own label for the speed. The plan answers `default` even when it runs at fast speed.
    public var tier: String?
    /// Whether the request continued on the open connection or resent its history.
    public var continued = false

    public init() {}
}

public enum LiveEvent: Equatable, Sendable {
    /// The model starts a tool call. The commands that follow belong to it.
    case call(id: String)
    case commands(String)
    /// Words for the user. Those marked final end the work.
    case words(String, final: Bool)
    /// It looks something up on the web.
    case searching
    /// What it looked for.
    case searched(String)
    case finished(LiveUsage)
}

/// Streams short replies on the signed-in user's ChatGPT plan with as little waiting as possible.
///
/// A WebSocket stays open between requests, so each turn uploads only what is new. The plan's
/// server answers one request at a time per socket, so a second one waits ready: an abandoned
/// reply takes its socket down with it and the next request starts at once on the spare.
/// If the server refuses sockets, the same requests go over HTTPS and carry their history.
/// Nothing is stored by the server (`store: false`), written to disk or logged here.
/// https://developers.openai.com/api/docs/guides/websocket-mode
public actor LiveClient {
    struct Settings: Sendable {
        var socket = URL(string: "wss://api.openai.com/v1/responses")!
        var http = URL(string: "https://api.openai.com/v1/responses")!
        var protocolClasses: [URLProtocol.Type] = []
        /// The server closes a connection after 60 minutes.
        var socketAge: TimeInterval = 55 * 60
        var handshake: Duration = .seconds(6)
        var silence: Duration = .seconds(20)
        /// A socket quiet for longer than this may have died unnoticed, for example while the Mac slept.
        var idle: TimeInterval = 15
        var pong: Duration = .seconds(2)
        var maxReplyBytes = 64 << 10
        var withoutSearch: TimeInterval = 10 * 60
        var usesSocket = true
        /// Another service than the ChatGPT plan. It gets every request over Chat Completions, with the whole history.
        var provider: Provider?
    }

    /// Optional request fields the plan route may reject. A rejected one is left out from then on.
    private enum Extra: String, CaseIterable { case service_tier, reasoning, tools }

    private struct Turn {
        let id: UUID
        let chain: Int?
        let continued: Bool
        let sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation
        var reducer: LiveReducer
    }

    /// One socket. It carries one reply at a time.
    private struct Line {
        let task: URLSessionWebSocketTask
        let opened = Date()
        var heard = Date()
        var ready = false
        var turn: Turn?
        /// The last complete reply of a conversation. Only the socket that carried it can continue it.
        var tail: (chain: Int, turn: UUID, response: String)?
        var free: Bool { ready && turn == nil }
    }

    fileprivate let token: String
    private let settings: Settings
    fileprivate let session: URLSession
    private var lines: [Int: Line] = [:]
    private var opened = 0
    private var opening: Task<Void, any Error>?
    /// Questions on their own come beside the conversation, for example while somebody speaks.
    private var hasAsides = false
    private var closed = false
    var isClosed: Bool { closed }
    private var overHTTP: Bool
    private var refused: Set<Extra> = []
    /// The search was left out on a guess, because the server had not said what was wrong. So it gets another chance.
    private var searchReturns = Date.distantFuture
    /// Two names for the same speed setting. The plan's WebSocket knows only the older one.
    /// https://developers.openai.com/api/docs/guides/fast-mode
    private var tiers = ["priority", "fast"]
    /// Not every service can count tokens while it streams, and some refuse to be asked.
    private var countsTokens = true
    private let runner: HarnessRunner?
    /// What a provider wants back with its earlier calls, by call.
    private var extras: [String: Opaque] = [:]

    /// False once the server has turned the speed setting down for this account.
    public var fastAccepted: Bool { !refused.contains(.service_tier) }
    public var usingSocket: Bool { !overHTTP }

    public init(token: String) { self.init(token: token, settings: Settings()) }

    /// `key` may be empty for a server that needs none.
    public init(provider: Provider, key: String) {
        var settings = Settings()
        settings.provider = provider
        self.init(token: key, settings: settings)
    }

    init(token: String, settings: Settings) {
        self.token = token
        self.settings = settings
        overHTTP = !settings.usesSocket || settings.provider != nil
        runner = settings.provider.flatMap { provider in provider.harness.map { HarnessRunner($0, model: provider.model, effort: provider.effort) } }
        session = Self.session(settings.protocolClasses)
    }

    static func session(_ protocolClasses: [URLProtocol.Type]) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 60
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration, delegate: LiveRedirects(), delegateQueue: nil)
    }

    // An invalidated session crashes when asked for a new task, so it lives as long as the client.
    deinit { session.invalidateAndCancel() }

    /// Opens the connection ahead of the first request. Sends no user content and asks for no reply.
    public func warm() async {
        retire()
        guard !overHTTP, PlanClient.isToken(token), !lines.values.contains(where: \.free) else { return }
        try? await connect()
    }

    /// Ends every reply and connection for good.
    public func close() {
        closed = true
        if let runner { Task { await runner.close() } }
        for id in lines.keys { drop(id, CancellationError()) }
        session.getAllTasks { for task in $0 { task.cancel() } }
    }

    /// The reply as it is written. Ending the iteration early abandons the reply.
    public nonisolated func respond(_ request: LiveRequest) -> AsyncThrowingStream<LiveEvent, any Error> {
        AsyncThrowingStream { sink in
            let work = Task {
                do {
                    try await self.run(request, into: sink)
                    sink.finish()
                } catch {
                    sink.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: Attempts

    private func run(_ request: LiveRequest,
                     into sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation) async throws {
        if let provider = settings.provider { return try await ask(provider, request, into: sink) }
        guard PlanClient.isToken(token), PlanClient.isModelName(request.model), !request.fresh.isEmpty else {
            throw PlanError.invalidArgument
        }
        if searchReturns < Date() { (refused, searchReturns) = (refused.subtracting([.tools]), .distantFuture) }
        var reconnected = false, retold = false, suspectsSearch = false, isSearchToBlame = false
        // It stays left out only when that was the cure, and even that can have been chance.
        defer { if suspectsSearch { if isSearchToBlame { searchReturns = Date() + settings.withoutSearch } else { refused.remove(.tools) } } }
        // Each pass either finishes, removes one refused field, or falls back once.
        for _ in 0..<(Extra.allCases.count + 5) {
            try Task.checkCancellation()
            var spoke = false
            let continues = request.chain != nil && lines.values.contains { $0.free && $0.tail?.chain == request.chain }
            do {
                let reply = overHTTP ? try httpTurn(request) : try await socketTurn(request)
                for try await event in reply {
                    switch event { case .call, .searching, .searched: break; default: spoke = true }
                    sink.yield(event)
                }
                try Task.checkCancellation()
                isSearchToBlame = suspectsSearch
                return
            } catch {
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                let failure = error is SocketClosed ? PlanError.interrupted : error
                // Text already shown may have been acted on, so it is never repeated.
                guard !spoke else { throw failure }
                if let extra = Self.rejectedExtra(error), !refused.contains(extra) {
                    if extra == .service_tier, tiers.count > 1 { tiers.removeFirst() } else { refused.insert(extra) }
                    continue
                }
                // The server may name what it refuses only in a sentence. It can be the reply that this one was to continue. The next try sends everything.
                if continues, !retold, Self.isUnexplained(error) {
                    retold = true
                    continue
                }
                // Without the search everything else can still work.
                if request.searches, !suspectsSearch, !refused.contains(.tools), Self.isUnexplained(error) {
                    suspectsSearch = true
                    refused.insert(.tools)
                    continue
                }
                if !overHTTP, error is SocketRefused {
                    overHTTP = true
                    continue
                }
                guard !overHTTP, !reconnected, Self.isStaleConnection(error) else { throw failure }
                reconnected = true
                // What ended one connection has usually ended the spare as well.
                for (id, line) in lines where line.free { drop(id, SocketClosed()) }
            }
        }
        throw PlanError.network
    }

    private static func rejectedExtra(_ error: any Error) -> Extra? {
        guard case let .rejected(rejection)? = error as? PlanError, let param = rejection.param else { return nil }
        return Extra.allCases.first { param == $0.rawValue || param.hasPrefix($0.rawValue + ".") || param.hasPrefix($0.rawValue + "[") }
    }

    private static func isUnexplained(_ error: any Error) -> Bool {
        guard case let .rejected(rejection)? = error as? PlanError else { return false }
        return rejection.status == 400 && rejection.param == nil && [nil, "invalid_request_error", "invalid_value", "unsupported_value", "unsupported_parameter"].contains(rejection.code)
    }

    private static func isStaleConnection(_ error: any Error) -> Bool {
        if error is SocketClosed { return true }
        guard case let .rejected(rejection)? = error as? PlanError else { return false }
        return ["previous_response_not_found", "websocket_connection_limit_reached",
                "websocket_stream_limit_reached"].contains(rejection.code ?? "")
    }

    // MARK: WebSocket

    private func socketTurn(_ request: LiveRequest) async throws -> AsyncThrowingStream<LiveEvent, any Error> {
        while true {
            try Task.checkCancellation()
            retire()
            if let chain = request.chain {
                // Only the newest conversation goes on.
                for (id, line) in lines where line.tail.map({ $0.chain != chain }) == true { lines[id]?.tail = nil }
            }
            let free = lines.filter(\.value.free)
            // A question on its own leaves the socket of the conversation alone.
            if let id = free.first(where: { $0.value.tail != nil && request.chain != nil })?.key ?? free.filter({ $0.value.tail == nil }).keys.min() {
                return try await send(request, on: id, continuing: lines[id]?.tail?.response)
            }
            try await connect()
        }
    }

    private func send(_ request: LiveRequest, on id: Int, continuing previous: String?) async throws
        -> AsyncThrowingStream<LiveEvent, any Error> {
        guard let task = lines[id]?.task else { throw SocketClosed() }
        var body = body(for: request, items: previous == nil ? request.history + request.fresh : request.fresh)
        body.type = "response.create"
        body.previous_response_id = previous
        let data = try JSONEncoder().encode(body)
#if TRIAL
        LiveDebug.heard?("sending \(data.count) bytes, tier \(body.service_tier ?? "none")")
#endif

        let turn = UUID()
        let (stream, sink) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
        sink.onTermination = { [weak self] reason in
            if case .cancelled = reason { Task { await self?.abandon(turn, on: id) } }
        }
        lines[id]?.turn = Turn(id: turn, chain: request.chain, continued: previous != nil, sink: sink,
                               reducer: LiveReducer(maxBytes: settings.maxReplyBytes))
        // Two replies cannot continue the same one, so the conversation has no end until this one is complete.
        if request.chain != nil { for id in lines.keys { lines[id]?.tail = nil } } else { hasAsides = true }
        replenish()
        checkAlive(id, turn)
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            drop(id, SocketClosed())
            throw SocketClosed()
        }
        watchSilence(id, turn)
        return stream
    }

    /// The server cannot be told to stop, so an unwanted reply ends with its connection.
    private func abandon(_ turn: UUID, on id: Int) {
        // It was complete, but nobody has all of it.
        if lines[id]?.tail?.turn == turn { lines[id]?.tail = nil }
        guard lines[id]?.turn?.id == turn else { return }
        drop(id, CancellationError())
        replenish()
    }

    /// Keeps a connection ready for the next request, because opening one takes about a second. With questions on the side
    /// it is two. Otherwise one of them can hold the only one just when the conversation needs it.
    private func replenish() {
        let free = lines.values.filter(\.free)
        guard !closed, !overHTTP, opening == nil, hasAsides ? free.count(where: { $0.tail == nil }) < 2 : free.isEmpty else { return }
        Task { if (try? await connect()) != nil { replenish() } }
    }

    /// Lets go of resting connections the server is about to close or macOS has ended.
    private func retire() {
        for (id, line) in lines where line.free {
            if line.task.state != .running || Date().timeIntervalSince(line.opened) > settings.socketAge {
                drop(id, SocketClosed())
            }
        }
    }

    /// Opens one connection. Callers that arrive meanwhile share it.
    private func connect() async throws {
        if let opening { return try await opening.value }
        let task = Task { try await self.open() }
        opening = task
        try await task.value
    }

    private func open() async throws {
        defer { opening = nil }
        guard !closed else { throw CancellationError() }
        var request = URLRequest(url: settings.socket)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 << 20
        opened += 1
        let id = opened
        lines[id] = Line(task: task)
        task.resume()
        // A ping returns only after the handshake, which tells a refusal from a slow network.
        do { try await Self.ping(task, within: settings.handshake) } catch {
            let status = (task.response as? HTTPURLResponse)?.statusCode
            drop(id, SocketClosed())
            guard !closed else { throw CancellationError() }
            if let status, status == 401 || status == 403 || status == 429 {
                throw PlanError.rejected(.init(status: status, code: nil, param: nil, requestID: nil))
            }
            if let status, (400..<600).contains(status) { throw SocketRefused() }
            throw PlanError.network
        }
        guard lines[id] != nil else { throw SocketClosed() }
        lines[id]?.ready = true
        lines[id]?.heard = Date()
        listen(to: task, id)
    }

    fileprivate static func ping(_ task: URLSessionWebSocketTask, within limit: Duration) async throws {
        let (replies, sink) = AsyncThrowingStream<Void, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        task.sendPing { error in
            if let error { sink.finish(throwing: error) } else { sink.yield(); sink.finish() }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            sink.finish(throwing: PlanError.timedOut)
        }
        defer { timer.cancel() }
        for try await _ in replies { return }
        throw CancellationError()
    }

    private func listen(to task: URLSessionWebSocketTask, _ id: Int) {
        Task { [weak self] in
            do {
                while true {
                    let message = try await task.receive()
                    guard let self else { return }
                    switch message {
                    case .string(let text): await self.receive(Data(text.utf8), on: id)
                    case .data(let data): await self.receive(data, on: id)
                    @unknown default: break
                    }
                }
            } catch {
                await self?.drop(id, SocketClosed())
            }
        }
    }

    private func receive(_ payload: Data, on id: Int) {
#if TRIAL
        LiveDebug.hear(payload)
#endif
        guard lines[id] != nil, let event = try? JSONDecoder().decode(LiveWire.self, from: payload) else { return }
        lines[id]?.heard = Date()
        guard var turn = lines[id]?.turn else {
            // An error without a reply is about the connection itself.
            if event.type == "error" { drop(id, SocketClosed()) }
            return
        }
        let result = turn.reducer.consume(event)
        lines[id]?.turn = turn
        switch result {
        case .none: break
        case .event(let event): turn.sink.yield(event)
        case .completed(var usage, let response):
            usage.continued = turn.continued
            lines[id]?.turn = nil
            if let response, let chain = turn.chain { lines[id]?.tail = (chain, turn.id, response) }
            turn.sink.yield(.finished(usage))
            turn.sink.finish()
        case .failed(let error):
            // Unless the server said so itself, more of this reply may follow.
            if event.type?.hasSuffix(".delta") == true || event.type?.hasPrefix("response.refusal") == true || Self.isStaleConnection(error) {
                drop(id, error)
            } else {
                lines[id]?.turn = nil
                turn.sink.finish(throwing: error)
            }
        }
    }

    /// Finds out early that a connection died while it rested. The request then starts over on a new one.
    private func checkAlive(_ id: Int, _ turn: UUID) {
        guard let line = lines[id], Date().timeIntervalSince(line.heard) > settings.idle else { return }
        let limit = settings.pong
        Task { [weak self] in
            do { try await Self.ping(line.task, within: limit) } catch {
                guard let self, await self.progress(id, turn) == 0 else { return }
                await self.drop(id, SocketClosed())
            }
        }
    }

    /// Ends a turn the server has gone quiet on.
    private func watchSilence(_ id: Int, _ turn: UUID) {
        let limit = settings.silence
        Task { [weak self] in
            var seen = 0
            while true {
                try? await Task.sleep(for: limit)
                guard let self, let count = await self.progress(id, turn) else { return }
                if count == seen { return await self.drop(id, PlanError.timedOut) }
                seen = count
            }
        }
    }

    private func progress(_ id: Int, _ turn: UUID) -> Int? {
        lines[id]?.turn.flatMap { $0.id == turn ? $0.reducer.events : nil }
    }

    private func drop(_ id: Int, _ error: any Error) {
        guard let line = lines.removeValue(forKey: id) else { return }
        line.task.cancel(with: .goingAway, reason: nil)
        line.turn?.sink.finish(throwing: error)
    }

    // MARK: HTTPS

    private func httpTurn(_ request: LiveRequest) throws -> AsyncThrowingStream<LiveEvent, any Error> {
        guard !closed else { throw CancellationError() }
        var call = URLRequest(url: settings.http, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        call.httpMethod = "POST"
        call.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body = body(for: request, items: request.history + request.fresh)
        body.stream = true
        call.httpBody = try JSONEncoder().encode(body)
        let (limit, prepared) = (settings.maxReplyBytes, call)
        return AsyncThrowingStream { sink in
            let work = Task {
                do {
                    let (bytes, response) = try await self.session.bytes(for: prepared)
                    guard let http = response as? HTTPURLResponse else { throw PlanError.invalidResponse }
                    guard http.statusCode == 200 else {
                        throw await Self.rejection(http, bytes)
                    }
                    var decoder = SSEDecoder(maxEventBytes: 1 << 20)
                    var reducer = LiveReducer(maxBytes: limit)
                    for try await byte in bytes {
                        guard let payload = try decoder.consume(byte),
                              let event = try? JSONDecoder().decode(LiveWire.self, from: payload) else { continue }
                        switch reducer.consume(event) {
                        case .none: break
                        case .event(let event): sink.yield(event)
                        case .completed(let usage, _):
                            sink.yield(.finished(usage))
                            sink.finish()
                            return
                        case .failed(let error): throw error
                        }
                    }
                    throw PlanError.interrupted
                } catch let error as PlanError {
                    sink.finish(throwing: error)
                } catch {
                    let code = (error as? URLError)?.code
                    sink.finish(throwing: code == .timedOut ? PlanError.timedOut : PlanError.network)
                }
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: Another provider

    private func ask(_ provider: Provider, _ request: LiveRequest, into sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation) async throws {
        guard Provider.isKey(token), PlanClient.isModelName(request.model), !request.fresh.isEmpty else { throw PlanError.invalidArgument }
        guard !closed else { throw CancellationError() }
        if let runner { return try await runner.ask(request, maxBytes: settings.maxReplyBytes, into: sink) }
        do { try await chatTurn(provider, request, into: sink) } catch PlanError.rejected(let rejection) where countsTokens && [400, 422].contains(rejection.status) {
            // Refused before it began, so nothing has been acted on. Without the one field that only counts, it may work.
            countsTokens = false
            do { try await chatTurn(provider, request, into: sink) } catch PlanError.rejected(let rejection) where [400, 422].contains(rejection.status) {
                countsTokens = true
                throw PlanError.rejected(rejection)
            }
        }
    }

    private func chatTurn(_ provider: Provider, _ request: LiveRequest, into sink: AsyncThrowingStream<LiveEvent, any Error>.Continuation) async throws {
        var call = URLRequest(url: provider.base.appending(path: "chat/completions"), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        call.httpMethod = "POST"
        if !token.isEmpty { call.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        call.httpBody = try JSONEncoder().encode(ChatBody(request, effort: provider.effort, countsTokens: countsTokens, extras: extras))
        do {
            let (bytes, response) = try await session.bytes(for: call)
            guard let http = response as? HTTPURLResponse else { throw PlanError.invalidResponse }
            guard http.statusCode == 200 else { throw await Self.rejection(http, bytes) }
            var decoder = SSEDecoder(maxEventBytes: 1 << 20)
            var reducer = ChatReducer(tool: request.tool?.name, maxBytes: settings.maxReplyBytes)
            reading: for try await byte in bytes {
                guard let payload = try decoder.consume(byte) else { continue }
                if payload.elementsEqual("[DONE]".utf8) { break reading }
                guard let chunk = try? JSONDecoder().decode(ChatChunk.self, from: payload) else { throw PlanError.invalidResponse }
                for event in try reducer.consume(chunk) { sink.yield(event) }
                extras.merge(reducer.extras) { $1 }
            }
            try Task.checkCancellation()
            sink.yield(.finished(try reducer.finish()))
        } catch let error as PlanError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw (error as? URLError)?.code == .timedOut ? PlanError.timedOut : PlanError.network
        }
    }

    private static func rejection(_ http: HTTPURLResponse, _ bytes: URLSession.AsyncBytes) async -> PlanError {
        var body = Data()
        do { for try await byte in bytes where body.count < 64 << 10 { body.append(byte) } } catch {}
#if TRIAL
        LiveDebug.hear(body)
#endif
        let error = (try? JSONDecoder().decode(LiveWire.self, from: body))?.error
        return .rejected(.init(status: http.statusCode, code: Identifier.code(error?.code), param: Identifier.code(error?.param),
                               requestID: Identifier.request(http.value(forHTTPHeaderField: "x-request-id"))))
    }

    // MARK: Body

    private static let namespace = "mac"

    private func body(for request: LiveRequest, items: [LiveItem]) -> Body {
        // The plan accepts a custom tool only inside a namespace.
        var tools = request.tool.map { [Body.Tool.namespace(.init(name: Self.namespace, description: "This Mac.", tools: [.init(name: $0.name, description: $0.description)]))] } ?? []
        if request.searches, !refused.contains(.tools) { tools.append(.search) }
        return Body(model: request.model, instructions: request.instructions,
             input: items.map { Self.item($0, tool: request.tool?.name) },
             tools: tools.isEmpty ? nil : tools,
             store: false,
             service_tier: request.fast && !refused.contains(.service_tier) ? tiers.first : nil,
             reasoning: refused.contains(.reasoning) ? nil : request.effort.map { .init(effort: $0) })
    }

    private static func item(_ item: LiveItem, tool: String?) -> Body.Item {
        func content(_ parts: [LivePart]) -> [Body.Part] {
            parts.map { part in
                switch part {
                case .text(let text): Body.Part(type: "input_text", text: text)
                case .jpeg(let data):
                    // `original` keeps the pixel grid the model answers in.
                    Body.Part(type: "input_image", image_url: "data:image/jpeg;base64," + data.base64EncodedString(), detail: "original")
                }
            }
        }
        return switch item {
        case .user(let parts): Body.Item(role: "user", content: content(parts))
        case .said(let text): Body.Item(role: "assistant", content: [.init(type: "output_text", text: text)])
        case .call(let id, let commands):
            Body.Item(type: "custom_tool_call", call_id: id, namespace: namespace, name: tool, input: commands)
        case .result(let id, let parts): Body.Item(type: "custom_tool_call_output", call_id: id, output: content(parts))
        }
    }

    private struct Body: Encodable {
        struct Part: Encodable {
            let type: String
            var text: String?
            var image_url: String?
            var detail: String?
        }
        struct Item: Encodable {
            var type: String?
            var role: String?
            var content: [Part]?
            var call_id: String?
            var namespace: String?
            var name: String?
            var input: String?
            var output: [Part]?
        }
        struct Custom: Encodable { let type = "custom"; let name: String; let description: String }
        struct Namespace: Encodable { let type = "namespace"; let name: String; let description: String; let tools: [Custom] }
        /// https://developers.openai.com/api/docs/guides/tools-web-search
        /// It finds what has been indexed and loads no page by itself. An address that somebody made up could otherwise carry away what is on the screen.
        struct Search: Encodable { let type = "web_search"; let search_context_size = "low"; let external_web_access = false }
        enum Tool: Encodable {
            case namespace(Namespace), search
            func encode(to encoder: any Encoder) throws {
                switch self {
                case .namespace(let tools): try tools.encode(to: encoder)
                case .search: try Search().encode(to: encoder)
                }
            }
        }
        struct Reasoning: Encodable { let effort: String }
        var type: String?
        let model: String
        let instructions: String
        let input: [Item]
        let tools: [Tool]?
        let parallel_tool_calls = false
        let store: Bool
        var stream: Bool?
        let service_tier: String?
        let reasoning: Reasoning?
        var previous_response_id: String?
    }
}

#if TRIAL
/// What the server sends, for measurement builds only.
public enum LiveDebug {
    nonisolated(unsafe) public static var heard: (@Sendable (String) -> Void)?

    static func hear(_ payload: Data) {
        let text = String(decoding: payload.prefix(1500), as: UTF8.self)
        if text.contains("\"error\":{") || text.contains("\"error\": {") { heard?(text) }
        guard text.contains("timing_metrics"), let event = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let metrics = event["timing_metrics"] as? [String: Any] else { return }
        let path = metrics["critical_path"] as? [String: Any] ?? [:]
        func ms(_ value: Any?) -> Int { Int((value as? Double) ?? 0) }
        heard?("timing before=\(ms(metrics["pre_inference_ms"])) engine=\(ms(path["engine_iapi_total_ms"])) all=\(ms(metrics["server_timing_total_ms"]))")
    }
}

extension LiveClient {
    /// Sends request bodies exactly as written, one after another on a socket of their own, and
    /// returns what came back with its time. `$prev` stands for the previous reply.
    public func raw(_ bodies: [Data]) async throws -> [[String: any Sendable]] {
        func open() async throws -> URLSessionWebSocketTask {
            var call = URLRequest(url: URL(string: "wss://api.openai.com/v1/responses")!)
            call.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let task = session.webSocketTask(with: call)
            task.maximumMessageSize = 4 << 20
            task.resume()
            try await Self.ping(task, within: .seconds(6))
            return task
        }
        var task = try await open()
        defer { task.cancel(with: .goingAway, reason: nil) }
        let clock = ContinuousClock()
        var previous = "", calls = "", results: [[String: any Sendable]] = []
        for body in bodies {
            // The first line can ask for a pause in milliseconds and for a new socket: `#700 new`.
            let whole = String(decoding: body, as: UTF8.self), head = whole.hasPrefix("#") ? whole.prefix { $0 != "\n" } : ""
            let text = whole.dropFirst(head.count).replacingOccurrences(of: "$prev", with: previous)
                .replacingOccurrences(of: "$call", with: calls)
            if let pause = Int(head.dropFirst().prefix(while: \.isNumber)) { try await Task.sleep(for: .milliseconds(pause)) }
            if head.contains("new") { task.cancel(with: .goingAway, reason: nil); task = try await open() }
            let start = clock.now
            func now() -> Double { Double((clock.now - start).components.attoseconds) / 1e18 + Double((clock.now - start).components.seconds) }
            var result: [String: any Sendable] = ["bytes": text.utf8.count], said = ""
            try await task.send(.string(text))
            result["sent"] = now()
            reading: while true {
                guard case .string(let message) = try await task.receive(),
                      let event = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any] else { continue }
                if result["event"] == nil { result["event"] = now() }
                switch event["type"] as? String {
                case "response.output_item.added":
                    let item = event["item"] as? [String: Any]
                    said += "⟦\(item?["type"] as? String ?? "") \(item?["phase"] as? String ?? item?["name"] as? String ?? "")⟧"
                    if let call = item?["call_id"] as? String { calls = call }
                case "response.output_text.delta", "response.custom_tool_call_input.delta":
                    if result["text"] == nil { result["text"] = now() }
                    said += event["delta"] as? String ?? ""
                    if result["line"] == nil, said.contains("\n") { result["line"] = now() }
                case "responsesapi.websocket_timing": result["timing"] = message
                case "response.completed", "response.incomplete", "response.failed":
                    result["done"] = now()
                    let response = event["response"] as? [String: Any]
                    previous = response?["id"] as? String ?? ""
                    result["tier"] = response?["service_tier"] as? String ?? ""
                    if let usage = response?["usage"], let data = try? JSONSerialization.data(withJSONObject: usage) { result["usage"] = String(decoding: data, as: UTF8.self) }
                    if event["type"] as? String != "response.completed" { result["error"] = String(message.prefix(600)) }
                    break reading
                case "error":
                    result["error"] = String(message.prefix(600))
                    break reading
                default: break
                }
            }
            result["said"] = said
            results.append(result)
        }
        return results
    }
}
#endif

/// The server answered the upgrade request with something other than a socket.
private struct SocketRefused: Error {}
/// The connection ended, so its memory of earlier turns is gone.
private struct SocketClosed: Error {}

private final class LiveRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The few fields Volaire reads from any streamed event.
struct LiveWire: Decodable {
    struct Item: Decodable {
        struct Action: Decodable { let query: String?; let queries: [String]? }
        let id: String?; let type: String?; let phase: String?; let call_id: String?; let action: Action?
    }
    struct Usage: Decodable {
        struct Cached: Decodable { let cached_tokens: Int? }
        struct Reasoned: Decodable { let reasoning_tokens: Int? }
        let input_tokens: Int?
        let output_tokens: Int?
        let input_tokens_details: Cached?
        let output_tokens_details: Reasoned?
    }
    struct Response: Decodable {
        struct Incomplete: Decodable { let reason: String? }
        let id: String?
        let service_tier: String?
        let usage: Usage?
        let error: ServerError?
        let incomplete_details: Incomplete?
    }
    let type: String?
    let item_id: String?
    let delta: String?
    let item: Item?
    let response: Response?
    let error: ServerError?
    let code: String?
    let param: String?
    let status: Int?
}

/// Turns streamed events into commands and words.
struct LiveReducer {
    enum Result { case none, event(LiveEvent), completed(LiveUsage, responseID: String?), failed(PlanError) }

    let maxBytes: Int
    private(set) var events = 0
    private var bytes = 0
    /// Messages the model marked as working notes. Any other message is its final word.
    private var notes: Set<String> = []

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    mutating func consume(_ event: LiveWire) -> Result {
        events += 1
        switch event.type {
        case "response.output_item.added":
            guard let item = event.item else { return .none }
            if item.type == "custom_tool_call", let call = item.call_id { return .event(.call(id: call)) }
            if item.type == "web_search_call" { return .event(.searching) }
            if item.phase == "commentary", let id = item.id { notes.insert(id) }
            return .none
        case "response.output_item.done":
            guard event.item?.type == "web_search_call", let action = event.item?.action else { return .none }
            let words = (action.queries ?? action.query.map { [$0] } ?? []).filter { !$0.isEmpty }
            return words.isEmpty ? .none : .event(.searched(words.joined(separator: "”, “")))
        case "response.output_text.delta", "response.custom_tool_call_input.delta":
            guard let delta = event.delta, !delta.isEmpty else { return .none }
            bytes += delta.utf8.count
            guard bytes <= maxBytes else { return .failed(.tooLarge) }
            return .event(event.type == "response.output_text.delta" ? .words(delta, final: !notes.contains(event.item_id ?? "")) : .commands(delta))
        case "response.refusal.delta", "response.refusal.done":
            return .failed(.refused)
        case "response.completed":
            var usage = LiveUsage()
            usage.input = event.response?.usage?.input_tokens ?? 0
            usage.output = event.response?.usage?.output_tokens ?? 0
            usage.cached = event.response?.usage?.input_tokens_details?.cached_tokens ?? 0
            usage.reasoning = event.response?.usage?.output_tokens_details?.reasoning_tokens ?? 0
            usage.tier = Identifier.code(event.response?.service_tier)
            return .completed(usage, responseID: event.response?.id)
        case "response.incomplete":
            return .failed(.incomplete(reason: Identifier.code(event.response?.incomplete_details?.reason),
                                       requestID: nil))
        case "response.failed":
            return .failed(rejection(event.response?.error, status: nil))
        case "error":
            return .failed(rejection(event.error ?? ServerError(code: event.code, param: event.param),
                                     status: event.status))
        default:
            return event.type == nil && event.error != nil ? .failed(rejection(event.error, status: event.status)) : .none
        }
    }

    private func rejection(_ error: ServerError?, status: Int?) -> PlanError {
        .rejected(.init(status: status, code: Identifier.code(error?.code),
                        param: Identifier.code(error?.param), requestID: nil))
    }
}
