import Accelerate
import Foundation
import NaturalLanguage

/// What was going on when words were said, as far as it helps to tell whom they are for.
struct Utterance: Equatable, Sendable {
    enum State: String, Codable, Sendable, CaseIterable { case idle, working, asked, done }
    enum Sound: String, Codable, Sendable, CaseIterable { case quiet = "", music, video, call }
    struct Line: Equatable, Sendable { var text: String, isAimed: Bool }

    var words: String
    var state = State.idle
    /// The user's last request, what Volaire showed last, and how many seconds ago.
    var request = "", shown = "", ago = 0.0
    var sound = Sound.quiet
    /// What was said before, newest last.
    var before: [Line] = []
}

/// A guess, on this Mac and within a few hundredths of a second, whether words are for Volaire.
///
/// macOS turns the words into numbers (`NLContextualEmbedding`), and a small network of our own makes a likelihood of them.
/// It learned from conversations that language models wrote. `Scripts/hunch` has them, and how it was trained.
/// It is right often enough to begin with something harmless, and never the last word.
final class Hunch: @unchecked Sendable {
    /// Numbers for each piece of text, and how many of them describe the situation.
    static let width = 512, extras = 19
    static let inputs = 2 * width + extras

    private let embedding: NLContextualEmbedding
    private let net: Net?
    private let lock = NSLock()
    /// The same few texts come again with every word that is added.
    private var known: [String: [Float]] = [:]

    /// Nil when macOS has not loaded what this takes.
    init?(net: Net?) {
        guard let embedding = NLContextualEmbedding(language: .english), embedding.hasAvailableAssets, embedding.dimension == Self.width, (try? embedding.load()) != nil else { return nil }
        (self.embedding, self.net) = (embedding, net)
    }

    /// From 0 to 1. Nil for other alphabets, because it never learned any of their words and takes them all for requests.
    func likelihood(_ said: Utterance) -> Double? {
        guard let net, Self.canRead(said.words) else { return nil }
        return Double(net.value(numbers(for: said)))
    }

    /// A name or an app in Latin letters makes no sentence, so nearly all of them have to be.
    static func canRead(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        return 5 * letters.count { $0.value >= 0x250 && !(0x1E00...0x1EFF).contains($0.value) } <= letters.count
    }

    // MARK: Numbers

    func numbers(for said: Utterance) -> [Float] {
        lock.withLock {
            func short(_ text: String) -> String { Self.plain(String(text.suffix(200))) }
            let words = Self.plain(String(said.words.suffix(300))), request = short(said.request), shown = Self.plain(String(said.shown.prefix(200))), last = short(said.before.last?.text ?? "")
            // It reads 256 tokens at most, and the words said now come last. Digits take more of them than words do.
            func inContext() -> [Float]? {
                for part in [[request, shown, last], [last]] {
                    let context = part.filter { !$0.isEmpty }.map { $0 + ". " }.joined()
                    if let numbers = mean(context + words, from: context.utf16.count, isWhole: true) { return numbers }
                }
                return nil
            }
            let alone = kept(words), count = Float(words.split(separator: " ").count)
            var all = alone + (inContext() ?? alone)
            all.reserveCapacity(Self.inputs)
            all += Utterance.State.allCases.map { $0 == said.state ? 1 : 0 }
            all += Utterance.Sound.allCases.map { $0 == said.sound ? 1 : 0 }
            all += [count / 10, log(1 + count) / 3, count < 3 ? 1 : 0]
            all += [shown, request, last].map { Self.likeness(alone, kept($0)) }
            all.append(log(1 + Float(min(max(said.ago, 0), 3600))) / 8)
            all += [said.before.isEmpty ? 1 : 0, said.before.last?.isAimed == true ? 1 : 0, said.before.last?.isAimed == false ? 1 : 0, Float(said.before.suffix(3).count { !$0.isAimed }) / 3]
            return all
        }
    }

    /// Recognisers put in punctuation and capitals as they like, so they say nothing.
    static func plain(_ text: String) -> String {
        text.lowercased().split { !($0.isLetter || $0.isNumber || "'’.".contains($0)) }.map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func kept(_ text: String) -> [Float] {
        if let numbers = known[text] { return numbers }
        if known.count > 60 { known = [:] }
        let numbers = mean(text) ?? []
        known[text] = numbers
        return numbers
    }

    /// The mean of the tokens from an offset on. Nil when it has to be about all of them, and there are too many to read.
    private func mean(_ text: String, from start: Int = 0, isWhole: Bool = false) -> [Float]? {
        var sum = [Double](repeating: 0, count: Self.width), count = 0.0
        guard !text.isEmpty, let result = try? embedding.embeddingResult(for: text, language: nil) else { return vDSP.doubleToFloat(sum) }
        if isWhole, result.sequenceLength >= embedding.maximumSequenceLength { return nil }
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, range in
            if text.utf16.distance(from: text.startIndex, to: range.lowerBound) >= start {
                vDSP.add(sum, vector, result: &sum)
                count += 1
            }
            return true
        }
        return vDSP.doubleToFloat(count > 0 ? vDSP.divide(sum, count) : sum)
    }

    private static func likeness(_ one: [Float], _ other: [Float]) -> Float {
        let size = (vDSP.dot(one, one) * vDSP.dot(other, other)).squareRoot()
        return size > 0 ? vDSP.dot(one, other) / size : 0
    }

    // MARK: Network

    /// A few small networks with one hidden layer each, whose results are averaged.
    struct Net: Sendable {
        struct Part: Sendable { var into: [Float], bias: [Float], out: [Float], last: Float }
        var mean: [Float], spread: [Float], parts: [Part]
        static let magic: Int32 = 0x484E4331

        /// Reads what `Scripts/hunch/main.swift` has written: three whole numbers, then 16-bit fractions.
        init?(_ data: Data) {
            var bytes = data[...]
            func whole() -> Int? {
                guard bytes.count >= 4 else { return nil }
                defer { bytes = bytes.dropFirst(4) }
                return Int(Int32(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }))
            }
            func numbers(_ count: Int) -> [Float]? {
                guard bytes.count >= 2 * count else { return nil }
                defer { bytes = bytes.dropFirst(2 * count) }
                return bytes.withUnsafeBytes { raw in (0..<count).map { Float(Float16(bitPattern: UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 2 * $0, as: UInt16.self)))) } }
            }
            guard whole() == Int(Self.magic), whole() == Hunch.inputs, let hidden = whole(), (1...512).contains(hidden), let mean = numbers(Hunch.inputs), let spread = numbers(Hunch.inputs) else { return nil }
            (self.mean, self.spread, parts) = (mean, spread, [])
            while !bytes.isEmpty {
                guard let into = numbers(Hunch.inputs * hidden), let bias = numbers(hidden), let out = numbers(hidden), let last = numbers(1) else { return nil }
                parts.append(Part(into: into, bias: bias, out: out, last: last[0]))
            }
            guard !parts.isEmpty else { return nil }
        }

        func value(_ numbers: [Float]) -> Float {
            let input = vDSP.clip(vDSP.divide(vDSP.subtract(numbers, mean), spread), to: -6...6)
            let sums = parts.map { part in
                var hidden = [Float](repeating: 0, count: part.bias.count)
                vDSP_mmul(input, 1, part.into, 1, &hidden, 1, 1, vDSP_Length(hidden.count), vDSP_Length(input.count))
                return part.last + zip(vDSP.add(hidden, part.bias), part.out).reduce(0) { $0 + max(0, $1.0) * $1.1 }
            }
            return 1 / (1 + exp(-sums.reduce(0, +) / Float(sums.count)))
        }
    }
}
