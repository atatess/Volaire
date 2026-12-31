import Foundation
import TinyASR

/// English with TinyASR (Apache 2.0), which comes with Volaire. All of it on this Mac: a second of sound takes about 20 ms on one core.
/// For another language, a breath or a noise it nearly always writes nothing.
public actor TinyReader: Reads {
    private struct Unreadable: Error {}
    private struct Heard: Decodable { var text: String, start: Double, end: Double, sure: Double }

    /// Freed when nobody reads with it any more. One reading at a time uses it.
    private final class Models: @unchecked Sendable {
        let raw: OpaquePointer
        init(_ raw: OpaquePointer) { self.raw = raw }
        deinit { tinyasr_free(raw) }
    }
    private let models: Models
    private let queue = DispatchSerialQueue(label: "volaire.tiny-reader", qos: .userInitiated)
    /// A reading keeps its thread busy, so it has one of its own.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static var home: URL? {
        var folders = [Bundle.main.resourceURL?.appending(path: "Speech")]
#if DEBUG
        // Run without an app around it.
        folders.append(URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Speech"))
#endif
        return folders.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.appending(path: "English.tzf").path) }
    }

    init(_ folder: URL) throws {
        let words = try Data(contentsOf: folder.appending(path: "English.tzf"), options: .alwaysMapped), voice = try Data(contentsOf: folder.appending(path: "Voice.onnx"))
        let raw = words.withUnsafeBytes { words in
            voice.withUnsafeBytes { voice in tinyasr_load(words.bindMemory(to: UInt8.self).baseAddress, words.count, voice.bindMemory(to: UInt8.self).baseAddress, voice.count, nil, 0) }
        }
        guard let raw else { throw Unreadable() }
        models = Models(raw)
    }

    public func read(_ samples: [Int16]) throws -> [ReadWord] {
        guard let sound = tinyasr_file_new(models.raw, "en", 0, nil, 0) else { throw Unreadable() }
        defer { tinyasr_file_free(sound) }
        let samples = samples.suffix(Reader.longest).map { Float($0) / 32768 }
        tinyasr_file_push(sound, samples, samples.count)
        tinyasr_file_finish(sound)
        var words: [ReadWord] = []
        while let part = tinyasr_file_next(sound) {
            for word in try JSONDecoder().decode([Heard].self, from: Data(String(cString: part).utf8)) {
                // It ends a sentence that is not over with three dots.
                let text = word.text.hasSuffix("...") ? String(word.text.dropLast(3)) : word.text
                if !text.isEmpty { words.append(ReadWord(text, from: word.start, to: word.end, sure: Self.sureness(word.sure))) }
            }
        }
        return words
    }

    /// It is less sure of its words than Parakeet, right ones too: down to 0.3 in our tests. But what it writes at all is nearly always English.
    /// So it never counts as unsure of the language, and only decides about it alone when it is sure.
    private static func sureness(_ own: Double) -> Double { max(0.7, min(1, own)) }
}
