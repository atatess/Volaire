import Foundation

/// Splits a server-sent event stream into `data` payloads, one byte at a time.
struct SSEDecoder {
    private let maxEventBytes: Int
    private var line: [UInt8] = []
    private var data: [UInt8] = []
    private var hasData = false
    private var afterCR = false
    private var firstLine = true

    init(maxEventBytes: Int) { self.maxEventBytes = maxEventBytes }

    /// Returns a payload when `byte` ends an event. An event cut off by end of stream is never returned.
    mutating func consume(_ byte: UInt8) throws -> Data? {
        let skip = afterCR && byte == 0x0A
        afterCR = byte == 0x0D
        if skip { return nil }
        guard byte == 0x0A || byte == 0x0D else {
            guard line.count + data.count < maxEventBytes else { throw PlanError.tooLarge }
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if firstLine {
            firstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        if line.isEmpty {
            guard hasData else { return nil }
            defer { data.removeAll(keepingCapacity: true); hasData = false }
            return Data(data)
        }
        let colon = line.firstIndex(of: 0x3A) ?? line.endIndex
        guard line[..<colon].elementsEqual("data".utf8) else { return nil }
        var value = line[colon...].dropFirst()
        if value.first == 0x20 { value = value.dropFirst() }
        if hasData { data.append(0x0A) }
        data.append(contentsOf: value)
        hasData = true
        return nil
    }
}

/// Turns Responses API events into the final text. Only `response.completed` yields a result,
/// and commentary messages are never part of it.
struct ResponseReducer {
    private let maxOutputBytes: Int
    private let requestID: String?
    private var streamed = ""
    private var refused = false
    private var finished: [OutputItem] = []
    /// IDs of answer messages that were announced and have not finished.
    private var unfinished: Set<String> = []
    private var sawMessageItem = false

    init(maxOutputBytes: Int, requestID: String?) {
        self.maxOutputBytes = maxOutputBytes
        self.requestID = requestID
    }

    mutating func consume(_ payload: Data) throws -> String? {
        if payload.isEmpty || payload.elementsEqual("[DONE]".utf8) { return nil }
        let head = try decode(Head.self, payload)
        switch head.type {
        case "response.output_text.delta":
            streamed += try decode(Delta.self, payload).delta
            guard streamed.utf8.count <= maxOutputBytes else { throw PlanError.tooLarge }
        case "response.refusal.delta", "response.refusal.done":
            refused = true
        case "response.output_item.added":
            let item = try decode(ItemEvent.self, payload).item
            guard item.type == "message" else { break }
            sawMessageItem = true
            if item.phase != "commentary" { unfinished.insert(item.id ?? "") }
        case "response.output_item.done":
            let item = try decode(ItemEvent.self, payload).item
            guard item.type == "message" else { break }
            sawMessageItem = true
            unfinished.remove(item.id ?? "")
            finished.append(item)
        case "response.completed":
            return try finish(decode(Terminal.self, payload).response)
        case "response.failed":
            throw rejection(try decode(Terminal.self, payload).response.error)
        case "response.incomplete":
            let reason = try decode(Terminal.self, payload).response.incomplete_details?.reason
            throw PlanError.incomplete(reason: Identifier.code(reason), requestID: requestID)
        case "error":
            let event = try decode(ErrorEvent.self, payload)
            throw rejection(event.error ?? ServerError(code: event.code, param: event.param))
        case nil:
            // An untyped `{"error": ...}` frame. Anything else untyped cannot complete the response.
            if let error = try decode(ErrorEvent.self, payload).error { throw rejection(error) }
        default:
            break
        }
        return nil
    }

    private func finish(_ response: ResponseBody) throws -> String {
        guard response.status ?? "completed" == "completed" else { throw PlanError.invalidResponse }
        // `output` may be left out of the terminal event; the finished items then stand in for it.
        let output = response.output ?? []
        if output.isEmpty, !unfinished.isEmpty { throw PlanError.invalidResponse }
        let messages = output.isEmpty ? finished : output.filter { $0.type == "message" }
        if refused || messages.contains(where: { $0.content?.contains { $0.type == "refusal" } == true }) {
            throw PlanError.refused
        }
        var answer = messages.filter { $0.phase != "commentary" }
        if answer.contains(where: { $0.phase == "final_answer" }) {
            answer.removeAll { $0.phase != "final_answer" }
        }
        var text = answer.flatMap { $0.content ?? [] }
            .filter { $0.type == "output_text" }.compactMap(\.text).joined()
        // Raw deltas carry no phase, so they count only if the stream described no message.
        if output.isEmpty, !sawMessageItem { text = streamed }
        guard !text.isEmpty else { throw PlanError.emptyOutput }
        guard text.utf8.count <= maxOutputBytes else { throw PlanError.tooLarge }
        return text
    }

    private func rejection(_ error: ServerError?) -> PlanError {
        .rejected(.init(status: nil, code: Identifier.code(error?.code),
                        param: Identifier.code(error?.param), requestID: requestID))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ payload: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: payload) }
        catch { throw PlanError.invalidResponse }
    }

    private struct Head: Decodable { let type: String? }
    private struct Delta: Decodable { let delta: String }
    private struct Terminal: Decodable { let response: ResponseBody }
    private struct ItemEvent: Decodable { let item: OutputItem }
    private struct ErrorEvent: Decodable {
        let code: String?
        let param: String?
        let error: ServerError?
    }
    private struct OutputItem: Decodable {
        struct Part: Decodable { let type: String; let text: String? }
        let type: String
        let id: String?
        let phase: String?
        let content: [Part]?
    }
    private struct ResponseBody: Decodable {
        struct Incomplete: Decodable { let reason: String? }
        let status: String?
        let output: [OutputItem]?
        let error: ServerError?
        let incomplete_details: Incomplete?
    }
}

struct ServerError: Decodable {
    let code: String?
    let param: String?

    init(code: String?, param: String?) {
        self.code = code
        self.param = param
    }

    private enum Key: CodingKey { case code, param, message }

    /// Some refusals name the field only in a sentence, such as "Unsupported service_tier: fast"
    /// or "Unsupported parameter: stream_id". Only that field name is kept, never the sentence.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        code = try? values.decodeIfPresent(String.self, forKey: .code)
        let named = try? values.decodeIfPresent(String.self, forKey: .param)
        let message = (try? values.decodeIfPresent(String.self, forKey: .message)) ?? ""
        param = named ?? message.wholeMatch(of: /(?:Unsupported|Unknown) parameter: '?([a-z_.]{2,40})'?\.?/).map { String($0.1) }
            ?? message.wholeMatch(of: /Unsupported ([a-z_.]{2,40})(?::.*)?/).map { String($0.1) }
    }
}

/// Keeps server-supplied identifiers only when they cannot carry prose or a credential.
enum Identifier {
    /// Error codes and parameter paths: lowercase only.
    static func code(_ value: String?) -> String? {
        filter(value, allowed: "abcdefghijklmnopqrstuvwxyz0123456789_.[]")
    }

    static func request(_ value: String?) -> String? {
        filter(value, allowed: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    }

    private static func filter(_ value: String?, allowed: String) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 128,
              value.allSatisfy(allowed.contains) else { return nil }
        return value
    }
}
