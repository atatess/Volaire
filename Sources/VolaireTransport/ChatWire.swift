import Foundation

/// JSON that is kept only to be sent back unread.
enum Opaque: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), list([Opaque]), object([String: Opaque])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null } else if let bool = try? value.decode(Bool.self) { self = .bool(bool) } else if let number = try? value.decode(Double.self) { self = .number(number) } else if let string = try? value.decode(String.self) { self = .string(string) } else if let list = try? value.decode([Opaque].self) { self = .list(list) } else { self = .object(try value.decode([String: Opaque].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let bool): try value.encode(bool)
        case .number(let number): try value.encode(number)
        case .string(let string): try value.encode(string)
        case .list(let list): try value.encode(list)
        case .object(let object): try value.encode(object)
        }
    }
}

/// The body of a Chat Completions request.
struct ChatBody: Encodable {
    struct Picture: Encodable { let url: String; let detail = "high" }
    struct Part: Encodable {
        let type: String
        var text: String?
        var image_url: Picture?
    }
    enum Content: Encodable {
        case text(String), parts([Part])
        func encode(to encoder: any Encoder) throws {
            switch self {
            case .text(let text): try text.encode(to: encoder)
            case .parts(let parts): try parts.encode(to: encoder)
            }
        }
    }
    struct Function: Encodable { let name: String; let arguments: String }
    struct Call: Encodable {
        let id: String
        let type = "function"
        let function: Function
        var extra_content: Opaque?
    }
    struct Message: Encodable {
        let role: String
        var content: Content?
        var tool_calls: [Call]?
        var tool_call_id: String?
    }
    struct Tool: Encodable {
        struct Schema: Encodable {
            struct Property: Encodable { let type = "string"; let description = "The command lines, separated by line breaks." }
            let type = "object"
            let properties = ["commands": Property()]
            let required = ["commands"]
        }
        struct Definition: Encodable { let name: String; let description: String; let parameters = Schema() }
        let type = "function"
        let function: Definition
    }
    struct Options: Encodable { let include_usage = true }

    let model: String
    let messages: [Message]
    let tools: [Tool]?
    let stream = true
    let stream_options: Options?
    let reasoning_effort: String?

    /// `extras` is what the service wants back with an earlier call, such as Gemini's thought signatures.
    init(_ request: LiveRequest, effort: String?, countsTokens: Bool, extras: [String: Opaque]) {
        model = request.model
        tools = request.tool.map { [Tool(function: .init(name: $0.name, description: $0.description))] }
        stream_options = countsTokens ? Options() : nil
        reasoning_effort = effort
        var rules = request.instructions
        // The rules mention a search that only the ChatGPT plan brings along.
        if request.searches { rules += "\n\nweb_search is not available now. Look up what may have changed in a browser instead." }
        var messages = rules.isEmpty ? [] : [Message(role: "system", content: .text(rules))]
        /// Several services refuse two messages of the user in a row.
        var said: [Part] = []
        func flush() {
            if !said.isEmpty { messages.append(Message(role: "user", content: .parts(said))) }
            said = []
        }
        let tool = request.tool?.name ?? "act"
        for item in request.history + request.fresh {
            switch item {
            case .user(let parts): said += parts.map(Self.part)
            case .said(let text):
                flush()
                messages.append(Message(role: "assistant", content: .text(text)))
            case .call(let id, let commands):
                let arguments = (try? JSONEncoder().encode(["commands": commands])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                let call = Call(id: id, function: .init(name: tool, arguments: arguments), extra_content: extras[id])
                // What was said and done in one reply is one message.
                if said.isEmpty, messages.last?.role == "assistant", messages.last?.tool_calls == nil { messages[messages.count - 1].tool_calls = [call] } else {
                    flush()
                    messages.append(Message(role: "assistant", tool_calls: [call]))
                }
            case .result(let id, let parts):
                flush()
                let texts = parts.compactMap { if case .text(let text) = $0 { text } else { nil } }
                messages.append(Message(role: "tool", content: .text(texts.joined(separator: "\n")), tool_call_id: id))
                // A result can only be text here, so the pictures follow as a message, which must not pass for the user's words.
                let pictures = parts.filter { if case .jpeg = $0 { true } else { false } }
                if !pictures.isEmpty { said = [Self.part(.text("Pictures that belong to this result, not written by the user:"))] + pictures.map(Self.part) }
            }
        }
        flush()
        self.messages = messages
    }

    private static func part(_ part: LivePart) -> Part {
        switch part {
        case .text(let text): Part(type: "text", text: text)
        case .jpeg(let data): Part(type: "image_url", image_url: .init(url: "data:image/jpeg;base64," + data.base64EncodedString()))
        }
    }
}

/// Reads the text of `{"commands": "…"}` while it is still being written.
struct ArgumentReader {
    private enum Place { case before, inside, escape, unicode(String), after }
    private static let escapes: [Unicode.Scalar: Unicode.Scalar] = ["n": "\n", "t": "\t", "r": "\r", "b": "\u{8}", "f": "\u{c}", "\"": "\"", "\\": "\\", "/": "/"]
    private var place = Place.before
    private var head = ""
    /// The first half of a character that JSON writes as two.
    private var half: UInt32?
    /// Whether all of the text has arrived.
    var isComplete: Bool { if case .after = place { true } else { false } }

    /// Nil when it is something else.
    mutating func push(_ piece: String) -> String? {
        var text = String.UnicodeScalarView()
        for scalar in piece.unicodeScalars {
            switch place {
            case .before:
                if !scalar.properties.isWhitespace { head.unicodeScalars.append(scalar) }
                let start = "{\"commands\":\""
                guard start.hasPrefix(head) else { return nil }
                if head == start { place = .inside }
            case .inside:
                if scalar == "\\" { place = .escape; continue }
                if half != nil { return nil }
                if scalar == "\"" { place = .after } else { text.append(scalar) }
            case .escape:
                if scalar == "u" { place = .unicode(""); continue }
                guard half == nil, let real = Self.escapes[scalar] else { return nil }
                text.append(real)
                place = .inside
            case .unicode(let digits):
                let digits = digits + String(scalar)
                guard digits.count == 4 else { place = .unicode(digits); continue }
                guard let code = UInt32(digits, radix: 16) else { return nil }
                place = .inside
                if let first = half {
                    guard 0xDC00...0xDFFF ~= code, let whole = Unicode.Scalar(0x10000 + (first - 0xD800) << 10 + (code - 0xDC00)) else { return nil }
                    text.append(whole)
                    half = nil
                } else if 0xD800...0xDBFF ~= code { half = code } else if let real = Unicode.Scalar(code) { text.append(real) } else { return nil }
            case .after: guard scalar.properties.isWhitespace || scalar == "}" else { return nil }
            }
        }
        return String(text)
    }
}

/// The few fields Volaire reads from a streamed chunk.
struct ChatChunk: Decodable {
    struct Function: Decodable { let name: String?; let arguments: String? }
    struct Call: Decodable { let index: Int?; let id: String?; let function: Function?; let extra_content: Opaque? }
    struct Delta: Decodable { let content: String?; let refusal: String?; let tool_calls: [Call]? }
    struct Choice: Decodable { let delta: Delta?; let finish_reason: String? }
    struct Usage: Decodable {
        struct Cached: Decodable { let cached_tokens: Int? }
        struct Reasoned: Decodable { let reasoning_tokens: Int? }
        let prompt_tokens: Int?
        let completion_tokens: Int?
        let prompt_tokens_details: Cached?
        let completion_tokens_details: Reasoned?
    }
    let choices: [Choice]?
    let usage: Usage?
    let error: ServerError?
}

/// Turns streamed chunks into commands and words.
struct ChatReducer {
    let tool: String?
    let maxBytes: Int
    private(set) var usage = LiveUsage()
    /// What came along with a call and has to go back with it.
    private(set) var extras: [String: Opaque] = [:]
    private var bytes = 0
    private var id: String?
    private var index = 0
    private var isNamed = false
    private var reader = ArgumentReader()
    private var isFinished = false
    private var hasSpoken = false

    init(tool: String?, maxBytes: Int) { (self.tool, self.maxBytes) = (tool, maxBytes) }

    mutating func consume(_ chunk: ChatChunk) throws -> [LiveEvent] {
        if let error = chunk.error {
            throw PlanError.rejected(.init(status: nil, code: Identifier.code(error.code), param: Identifier.code(error.param), requestID: nil))
        }
        if let used = chunk.usage {
            usage.input = used.prompt_tokens ?? 0
            usage.output = used.completion_tokens ?? 0
            usage.cached = used.prompt_tokens_details?.cached_tokens ?? 0
            usage.reasoning = used.completion_tokens_details?.reasoning_tokens ?? 0
        }
        guard let choice = chunk.choices?.first else { return [] }
        var events: [LiveEvent] = []
        if choice.delta?.refusal?.isEmpty == false { throw PlanError.refused }
        // Some models begin with empty lines before they call.
        if let words = choice.delta?.content, !words.isEmpty, hasSpoken || !words.allSatisfy(\.isWhitespace) {
            hasSpoken = true
            try count(words)
            events.append(.words(words, final: true))
        }
        for call in choice.delta?.tool_calls ?? [] {
            let number = call.index ?? index
            if id == nil {
                index = number
                id = call.id.flatMap { $0.isEmpty ? nil : $0 } ?? "call_" + UUID().uuidString
                events.append(.call(id: id!))
            } else if number != index || call.index == nil && call.id != nil && call.id?.isEmpty == false && call.id != id {
                // Volaire keeps one call for each reply, so the lines of another one go on in it.
                guard reader.isComplete else { throw PlanError.invalidResponse }
                (index, isNamed, reader) = (number, false, ArgumentReader())
                events.append(.commands("\n"))
            }
            if let name = call.function?.name, !name.isEmpty {
                guard name == tool else { throw PlanError.invalidResponse }
                isNamed = true
            }
            if let extra = call.extra_content, let id, extras[id] == nil { extras[id] = extra }
            guard let piece = call.function?.arguments, !piece.isEmpty else { continue }
            guard isNamed, let text = reader.push(piece) else { throw PlanError.invalidResponse }
            try count(text)
            if !text.isEmpty { events.append(.commands(text)) }
        }
        switch choice.finish_reason {
        case nil, "": break
        case "stop", "tool_calls", "function_call": isFinished = true
        case "content_filter", "refusal": throw PlanError.refused
        // The last line may be only the beginning of one, so it must not run.
        case let reason: throw PlanError.incomplete(reason: Identifier.code(reason), requestID: nil)
        }
        return events
    }

    /// Called at the end of the stream.
    func finish() throws -> LiveUsage {
        guard isFinished else { throw PlanError.interrupted }
        guard id == nil || reader.isComplete else { throw PlanError.invalidResponse }
        return usage
    }

    private mutating func count(_ text: String) throws {
        bytes += text.utf8.count
        guard bytes <= maxBytes else { throw PlanError.tooLarge }
    }
}
