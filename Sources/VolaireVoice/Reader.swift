import CoreML
import Foundation

/// A word with its punctuation, and when it was said. Times are seconds of the sound it was read from.
public struct ReadWord: Equatable, Sendable {
    public var text: String
    public var from: Double
    public var to: Double
    /// From 0 to 1.
    public var sure: Double

    public init(_ text: String, from: Double, to: Double, sure: Double = 1) { (self.text, self.from, self.to, self.sure) = (text, from, to, sure) }
}

/// Reads a piece of sound as a whole, again and again while it grows.
public protocol Reads: Sendable {
    /// 16 kHz, one channel, 15 seconds at most.
    func read(_ samples: [Int16]) async throws -> [ReadWord]
}

/// English with NVIDIA's Parakeet TDT 0.6B v2 (CC BY 4.0), as Core ML models by FluidInference. All of it on this Mac: a reading takes
/// about 60 ms on the Neural Engine, whatever its length. It gets about a third as many words wrong as Apple's dictation, and hears nothing in a breath.
public actor Reader: Reads {
    /// The longest sound the model takes.
    static let longest = 240_000
    /// Seconds between two steps of the encoder.
    private static let step = 0.08
    /// Stands for “nothing new here”. It comes after the last word piece.
    private let blank: Int
    private let pieces: [Int: String]
    private let ear: MLModel, encoder: MLModel, writer: MLModel, judge: MLModel
    private let queue = DispatchSerialQueue(label: "volaire.reader", qos: .userInitiated)
    /// A reading keeps its thread busy, so it has one of its own.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // MARK: Where it is

    private static let parts = ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc", "parakeet_vocab.json"]
    static let name = "parakeet-tdt-0.6b-v2-coreml"
    static let own = URL.applicationSupportDirectory.appending(path: "Volaire/Speech/\(name)")
    /// Where apps built on FluidAudio keep it.
    static let shared = URL.applicationSupportDirectory.appending(path: "FluidAudio/Models/\(name)")

    static func isWhole(_ folder: URL) -> Bool { parts.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) } }

    /// Its own copy, so it does not depend on another app. On the same disk, a copy takes no room. Nothing is ever fetched from the internet.
    static func find(own: URL = own, shared: URL = shared) -> URL? {
        if isWhole(own) { return own }
        guard isWhole(shared) else { return nil }
        let files = FileManager.default, draft = own.deletingLastPathComponent().appending(path: "copy-\(UUID().uuidString)")
        do {
            try files.createDirectory(at: draft, withIntermediateDirectories: true)
            for part in parts { try files.copyItem(at: shared.appending(path: part), to: draft.appending(path: part)) }
            // Half a copy would be in the way for ever.
            if files.fileExists(atPath: own.path) { _ = try files.replaceItemAt(own, withItemAt: draft) } else { try files.moveItem(at: draft, to: own) }
            return own
        } catch {
            try? files.removeItem(at: draft)
            return shared
        }
    }

    // MARK: Loading

    @MainActor private static var loading: Task<(any Reads)?, Never>?
    /// The one that is ready: Parakeet when it is on this Mac, or else the small one that comes with Volaire.
    /// macOS prepares Parakeet for a while when it sees it for the first time, and nobody waits for that.
    @MainActor public private(set) static var ready: (any Reads)?

    @MainActor public static func warm() {
        guard loading == nil else { return }
        loading = Task {
            let reader = await Task.detached(priority: .utility) { () -> (any Reads)? in
                if let parakeet = await working() { return parakeet }
                return TinyReader.home.flatMap { try? TinyReader($0) }
            }.value
            ready = reader
            return reader
        }
    }
    /// Its own copy, or a new one when that is damaged, or else the shared one. The first reading is slower, so it is done here.
    static func working(own: URL = own, shared: URL = shared) async -> Reader? {
        func load(_ folder: URL) async -> Reader? {
            guard let reader = try? Reader(folder), (try? await reader.read([Int16](repeating: 0, count: 16_000))) != nil else { return nil }
            return reader
        }
        guard let folder = find(own: own, shared: shared) else { return nil }
        if let reader = await load(folder) { return reader }
        // The other app may have been in the middle of downloading it.
        guard folder == own, isWhole(shared), let reader = await load(shared) else { return nil }
        try? FileManager.default.removeItem(at: own)
        _ = find(own: own, shared: shared)
        return reader
    }
    /// Waits for it. Nil when neither works.
    @discardableResult @MainActor public static func loaded() async -> (any Reads)? {
        warm()
        return await loading?.value
    }

    init(_ folder: URL) throws {
        func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            let how = MLModelConfiguration()
            how.computeUnits = units
            return try MLModel(contentsOf: folder.appending(path: name), configuration: how)
        }
        ear = try load("Preprocessor.mlmodelc", .cpuOnly)
        encoder = try load("Encoder.mlmodelc", .cpuAndNeuralEngine)
        writer = try load("Decoder.mlmodelc", .cpuAndNeuralEngine)
        judge = try load("JointDecision.mlmodelc", .cpuAndNeuralEngine)
        let list = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appending(path: "parakeet_vocab.json")))
        pieces = Dictionary(list.compactMap { key, value in Int(key).map { ($0, value) } }) { first, _ in first }
        // The list also names marks that are never written.
        blank = 1024
    }

    // MARK: Reading

    private struct Unreadable: Error {}
    /// What it wrote last, as numbers that only the model understands.
    private struct Memory { var hidden: MLMultiArray, cell: MLMultiArray, last: MLMultiArray }

    public func read(_ samples: [Int16]) throws -> [ReadWord] {
        let samples = samples.suffix(Self.longest)
        let sound = try MLMultiArray(shape: [1, NSNumber(value: Self.longest)], dataType: .float32)
        sound.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in
            to.update(repeating: 0)
            for (index, sample) in samples.enumerated() { to[index] = Float(sample) / 32768 }
        }
        // It makes words up when it gets less than a second.
        let bands = try ear.prediction(from: input(["audio_signal": sound, "audio_length": try whole(max(samples.count, 16_000))]))
        let heard = try encoder.prediction(from: input(["mel": try part(bands, "mel"), "mel_length": try part(bands, "mel_length")]))
        let steps = try part(heard, "encoder"), count = min(try part(heard, "encoder_length")[0].intValue, steps.shape[2].intValue)
        let empty = try MLMultiArray(shape: [2, 1, 640], dataType: .float32)
        empty.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in to.update(repeating: 0) }
        var memory = try write(blank, after: Memory(hidden: empty, cell: empty, last: empty))
        let now = try MLMultiArray(shape: [1, 1024, 1], dataType: .float32)
        var words: [(text: String, from: Int, to: Int, sure: [Double])] = [], at = 0, here = 0
        while at < count {
            try copy(steps, at, to: now)
            let choice = try judge.prediction(from: input(["encoder_step": now, "decoder_step": memory.last]))
            let piece = try part(choice, "token_id")[0].intValue, length = max(0, try part(choice, "duration")[0].intValue)
            guard piece != blank else {
                at += max(1, length)
                here = 0
                continue
            }
            let text = pieces[piece] ?? "", sure = try part(choice, "token_prob")[0].doubleValue, end = min(count, at + max(1, length))
            if text.hasPrefix("▁") || words.isEmpty { words.append((text.replacing("▁", with: ""), at, end, [sure])) } else {
                let last = words.count - 1
                (words[last].text, words[last].to) = (words[last].text + text, text.contains(where: \.isLetter) ? end : words[last].to)
                words[last].sure.append(sure)
            }
            memory = try write(piece, after: memory)
            here = length == 0 ? here + 1 : 0
            at += length
            // It never needs that many for one moment, and would go on for ever.
            if here > 8 { (at, here) = (at + 1, 0) }
        }
        return words.filter { !$0.text.isEmpty }.map { ReadWord($0.text, from: Double($0.from) * Self.step, to: Double($0.to) * Self.step, sure: $0.sure.reduce(0, +) / Double($0.sure.count)) }
    }

    private func write(_ piece: Int, after memory: Memory) throws -> Memory {
        let target = try MLMultiArray(shape: [1, 1], dataType: .int32)
        target[0] = NSNumber(value: piece)
        let new = try writer.prediction(from: input(["targets": target, "target_length": try whole(1), "h_in": memory.hidden, "c_in": memory.cell]))
        return Memory(hidden: try part(new, "h_out"), cell: try part(new, "c_out"), last: try part(new, "decoder"))
    }

    private func input(_ parts: [String: MLMultiArray]) throws -> MLDictionaryFeatureProvider { try MLDictionaryFeatureProvider(dictionary: parts) }
    private func whole(_ number: Int) throws -> MLMultiArray {
        let one = try MLMultiArray(shape: [1], dataType: .int32)
        one[0] = NSNumber(value: number)
        return one
    }
    private func part(_ from: any MLFeatureProvider, _ name: String) throws -> MLMultiArray {
        guard let value = from.featureValue(for: name)?.multiArrayValue else { throw Unreadable() }
        return value
    }

    /// One step of the encoder. Rows can be padded in memory.
    private func copy(_ steps: MLMultiArray, _ at: Int, to: MLMultiArray) throws {
        let depth = to.shape[1].intValue
        guard steps.dataType == .float32, steps.shape[1].intValue == depth else { throw Unreadable() }
        steps.withUnsafeBufferPointer(ofType: Float.self) { from in
            let row = steps.strides[1].intValue, column = steps.strides[2].intValue
            to.withUnsafeMutableBufferPointer(ofType: Float.self) { to, strides in for index in 0..<depth { to[index * strides[1]] = from[index * row + at * column] } }
        }
    }
}
