import CoreGraphics
import CryptoKit
import Foundation
import Vision

/// One line of recognized text. `bounds` is in image pixels from the top left.
struct ScreenWord: Sendable, Equatable {
    let text: String
    let bounds: CGRect
    let confidence: Float
}

enum ScreenTextError: Error, Sendable, Equatable {
    case unreadableImage
}

/// Reads English text from successive images of one source, entirely on this Mac.
///
/// Each image is cut into full-width sections that overlap, so any line up to about `overlap` pixels
/// tall is whole in at least one. A section whose pixels match the previous image keeps its lines.
/// Only recognized lines and digests are kept between images, never pixels. Use one value per source.
///
/// `read` blocks while Vision works, so call it off the main actor. It checks for cancellation around
/// each section. If it throws, the value is as it was before the call.
struct ScreenText: Sendable {
    /// Vision loses lines in crops much wider than they are tall, so sections are not kept small.
    static let sectionHeight = 800
    static let overlap = 160
    static let minimumConfidence: Float = 0.5
    /// A line this close to a section's cut edge may have lost part of its glyphs.
    private static let edge: CGFloat = 6

    /// Sections recognized and reused over the life of this value.
    private(set) var regionsRead = 0
    private(set) var regionsReused = 0

    private var size = CGSize.zero
    private var sections: [Section] = []

    init() {}

    private struct Section: Sendable {
        let digest: SHA256.Digest
        let lines: [Line]
    }

    private struct Line: Sendable {
        enum Content: Sendable, Equatable {
            case text(String)
            /// Withheld. The text itself is not kept.
            case unsafe
            /// Withheld, and names a value that must not be shown either.
            case sensitiveLabel
        }

        let content: Content
        let bounds: CGRect
        let confidence: Float
    }

    /// Lines in rows from top to bottom, each from left to right.
    ///
    /// Excluded areas are painted over before anything is recognized, and lines that reach into one
    /// are dropped because part of them is missing.
    mutating func read(_ image: CGImage, excluding: [CGRect]) throws -> [ScreenWord] {
        try Task.checkCancellation()
        // Vision rejects images this small.
        guard image.width > 2, image.height > 2 else { return [] }
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let masks = excluding.compactMap { Self.mask($0, in: full) }
        let canvas = try Self.canvas(image, masks: masks, bounds: full)
        guard let pixels = canvas.data else { throw ScreenTextError.unreadableImage }

        let previous = size == full.size ? sections : []
        var next: [Section] = []
        var masked: CGImage?
        var reused = 0
        for (index, rows) in Self.sectionRows(height: image.height).enumerated() {
            try Task.checkCancellation()
            let digest = SHA256.hash(data: UnsafeRawBufferPointer(
                start: pixels + rows.lowerBound * canvas.bytesPerRow, count: rows.count * canvas.bytesPerRow))
            if index < previous.count, previous[index].digest == digest {
                next.append(previous[index])
                reused += 1
                continue
            }
            if masked == nil { masked = canvas.makeImage() }
            let area = CGRect(x: 0, y: rows.lowerBound, width: image.width, height: rows.count)
            guard let part = masked?.cropping(to: area) else { throw ScreenTextError.unreadableImage }
            let lines = try autoreleasepool { try Self.recognize(part, area: area, in: full) }
            next.append(Section(digest: digest, lines: lines))
        }
        try Task.checkCancellation()

        size = full.size
        sections = next
        regionsRead += next.count - reused
        regionsReused += reused
        return Self.words(next.flatMap(\.lines), masks: masks)
    }

    // MARK: - Pixels

    /// Consecutive sections share at least `overlap` rows. The last one moves up to stay full height.
    static func sectionRows(height: Int) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0
        while start + sectionHeight < height {
            rows.append(start..<start + sectionHeight)
            start += sectionHeight - overlap
        }
        rows.append(max(0, height - sectionHeight)..<height)
        return rows
    }

    /// Whole pixels touched by an excluded area. An area that makes no sense hides everything.
    private static func mask(_ rect: CGRect, in full: CGRect) -> CGRect? {
        if rect.isNull { return nil }
        let values = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
        guard !values.contains(where: \.isNaN) else { return full }
        let visible = rect.standardized.intersection(full)
        return visible.isEmpty ? nil : visible.integral
    }

    private static func canvas(_ image: CGImage, masks: [CGRect], bounds: CGRect) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ScreenTextError.unreadableImage }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .none
        context.draw(image, in: bounds)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        for mask in masks {
            // Core Graphics draws from the bottom left.
            context.fill(CGRect(x: mask.minX, y: bounds.height - mask.maxY, width: mask.width, height: mask.height))
        }
        return context
    }

    private static func inverted(_ image: CGImage) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let context = try canvas(image, masks: [], bounds: bounds)
        context.setBlendMode(.difference)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        guard let result = context.makeImage() else { throw ScreenTextError.unreadableImage }
        return result
    }

    // MARK: - Recognition

    /// Pay the one-time Vision model loading cost on a blank image.
    /// This is independent of any desktop capture or active task.
    static func prepare() {
        guard let canvas = CGContext(data: nil, width: 480, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = canvas.makeImage() else { return }
        _ = try? observations(image)
    }

    private static func observations(_ image: CGImage) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.automaticallyDetectsLanguage = false
        // Fixes lookalikes such as “IIlinois”. Names and codes still need a person's check.
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results ?? []
    }

    private static func recognize(_ image: CGImage, area: CGRect, in full: CGRect) throws -> [Line] {
        var results = try observations(image)
        if results.isEmpty {
            // Vision sometimes finds nothing in one crop full of text, and does so every time for the
            // same pixels. Inverted colors give it another chance.
            try Task.checkCancellation()
            results = try observations(inverted(image))
        }
        return results.compactMap { result in
            guard let best = result.topCandidates(1).first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let box = result.boundingBox
            let bounds = CGRect(
                x: box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height,
                width: box.width * area.width, height: box.height * area.height
            ).integral.intersection(area)
            guard !text.isEmpty, !bounds.isEmpty else { return nil }
            // A neighbouring section has this line whole.
            if area.minY > full.minY, bounds.minY < area.minY + edge { return nil }
            if area.maxY < full.maxY, bounds.maxY > area.maxY - edge { return nil }
            let content = content(text)
            guard content != .text(text) || best.confidence >= minimumConfidence else { return nil }
            return Line(content: content, bounds: bounds, confidence: best.confidence)
        }
    }

    private static func content(_ text: String) -> Line.Content {
        if Redaction.shouldWithholdValue(context: [text])
            || text.range(of: #"(?i)\b(?:recovery|seed|backup) (?:phrase|words?)\b"#, options: .regularExpression) != nil {
            return .sensitiveLabel
        }
        let clean = Redaction.clean(text, limit: 2000)
        let hidden = text.unicodeScalars.contains {
            $0.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains($0)
                || CharacterSet.newlines.contains($0)
        }
        guard clean.text == text, !clean.redacted, !hidden,
              (try? WindowPrompt.check(text, limit: 8000)) != nil else { return .unsafe }
        return .text(text)
    }

    // MARK: - Merging

    private static func words(_ lines: [Line], masks: [CGRect]) -> [ScreenWord] {
        // Withheld lines go first so that another section's reading of the same place can't replace them.
        let ranked = lines.map { line -> Line in
            guard case .text = line.content, masks.contains(where: line.bounds.intersects) else { return line }
            return Line(content: .unsafe, bounds: line.bounds, confidence: line.confidence)
        }.sorted { rank($0).lexicographicallyPrecedes(rank($1)) }

        var unique: [Line] = []
        for line in ranked where !unique.contains(where: { samePlace($0.bounds, line.bounds) }) {
            unique.append(line)
        }

        var words: [ScreenWord] = []
        // “Copy” on the same row does not prove the value is inline.
        // Suppress nearby rows, including wrapped phrases, until a clear
        // vertical gap. Never keep the suppressed lines in the result.
        var hiddenThrough: CGFloat?
        for row in rows(unique) {
            guard let top = row.map({ $0.bounds.minY }).min() else { continue }
            var hidden = hiddenThrough.map { top <= $0 } ?? false
            for line in row {
                if line.content == .sensitiveLabel { hidden = true }
                if case .text(let text) = line.content, !hidden {
                    words.append(ScreenWord(text: text, bounds: line.bounds, confidence: line.confidence))
                }
            }
            hiddenThrough = hidden ? row.map { $0.bounds.maxY + 2.5 * $0.bounds.height }.max() : nil
        }
        return words
    }

    private static func rank(_ line: Line) -> [CGFloat] {
        let kind: CGFloat = switch line.content {
        case .sensitiveLabel: 0
        case .unsafe: 1
        case .text: 2
        }
        let area = line.bounds.width * line.bounds.height
        return [kind, -area, -CGFloat(line.confidence), line.bounds.minY, line.bounds.minX]
    }

    private static func samePlace(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        guard !shared.isEmpty else { return false }
        return shared.width * shared.height * 2 >= min(a.width * a.height, b.width * b.height)
    }

    private static func rows(_ lines: [Line]) -> [[Line]] {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { ($0.bounds.midY, $0.bounds.minX) < ($1.bounds.midY, $1.bounds.minX) }) {
            if let first = rows.last?.first, line.bounds.midY < first.bounds.maxY, first.bounds.midY > line.bounds.minY {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) } }
    }
}
