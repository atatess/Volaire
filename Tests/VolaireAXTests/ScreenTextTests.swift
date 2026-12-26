import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import VolaireAX

// Every string here is synthetic.
private struct Label {
    var text: String
    var x: CGFloat = 40
    /// Top of the text, from the top of the image.
    var y: CGFloat
    var size: CGFloat = 28
}

private func picture(_ labels: [Label], width: Int = 900, height: Int = 200, dark: Bool = false) -> CGImage {
    let paper: CGFloat = dark ? 0.12 : 1, ink: CGFloat = dark ? 0.9 : 0
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: paper, green: paper, blue: paper, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for label in labels {
        let font = CTFontCreateUIFontForLanguage(.system, label.size, nil)!
        let text = NSAttributedString(string: label.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: ink, green: ink, blue: ink, alpha: 1),
        ])
        context.textPosition = CGPoint(x: label.x, y: CGFloat(height) - label.y - label.size)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
    return context.makeImage()!
}

@Suite(.serialized) struct ScreenTextTests {
    @Test func readsTextWithTopLeftPixelBounds() throws {
        var reader = ScreenText()
        let words = try reader.read(picture([Label(text: "Quarterly revenue grew", y: 120)]), excluding: [])

        let word = try #require(words.first)
        #expect(words.map(\.text) == ["Quarterly revenue grew"])
        #expect(word.confidence >= ScreenText.minimumConfidence)
        #expect(abs(word.bounds.minX - 40) < 12)
        #expect(word.bounds.minY > 105 && word.bounds.maxY < 165)
        #expect(reader.regionsRead == 1 && reader.regionsReused == 0)
    }

    @Test func rereadsOnlyChangedSections() throws {
        func frame(_ last: String) -> CGImage {
            picture([Label(text: "Opening paragraph", y: 40), Label(text: last, y: 1200)], height: 1300)
        }
        let count = ScreenText.sectionRows(height: 1300).count
        var reader = ScreenText()
        let first = try reader.read(frame("Draft summary"), excluding: [])
        #expect(first.map(\.text) == ["Opening paragraph", "Draft summary"])
        #expect(try reader.read(frame("Draft summary"), excluding: []) == first)
        #expect(reader.regionsRead == count && reader.regionsReused == count)

        let changed = try reader.read(frame("Final summary"), excluding: [])
        #expect(changed.map(\.text) == ["Opening paragraph", "Final summary"])
        #expect(changed.first == first.first)
        #expect(reader.regionsRead == count + 1 && reader.regionsReused == 2 * count - 1)

        // A new size starts over.
        let resized = picture([Label(text: "Opening paragraph", y: 40)], height: 1290)
        #expect(try reader.read(resized, excluding: []).map(\.text) == ["Opening paragraph"])
        #expect(reader.regionsReused == 2 * count - 1)
    }

    @Test func masksExcludedAreasBeforeReading() throws {
        let image = picture([Label(text: "Public heading", y: 30), Label(text: "Hidden sentence", y: 120)])
        let hidden = CGRect(x: 0, y: 110, width: 900, height: 60)
        var reader = ScreenText()
        #expect(try reader.read(image, excluding: [hidden]).map(\.text) == ["Public heading"])
        // Changes under a mask are never seen, so nothing is read again.
        let other = picture([Label(text: "Public heading", y: 30), Label(text: "Different words", y: 120)])
        #expect(try reader.read(other, excluding: [hidden]).map(\.text) == ["Public heading"])
        #expect(reader.regionsRead == 1 && reader.regionsReused == 1)
        // Moving the mask takes effect at once.
        #expect(try reader.read(image, excluding: []).map(\.text) == ["Public heading", "Hidden sentence"])
        // A partly covered line would be misleading.
        let part = CGRect(x: 40, y: 125, width: 60, height: 20)
        #expect(try reader.read(image, excluding: [part]).map(\.text) == ["Public heading"])
        #expect(try reader.read(image, excluding: [.infinite]).isEmpty)
        #expect(try reader.read(image, excluding: [CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)]).isEmpty)
        #expect(try reader.read(image, excluding: [.null, .zero]).count == 2)
    }

    @Test func ordersRowsThenColumns() throws {
        let labels = [
            Label(text: "Fourth", x: 520, y: 122), Label(text: "Second", x: 520, y: 30),
            Label(text: "Third", y: 120), Label(text: "First", y: 33),
        ]
        var reader = ScreenText()
        #expect(try reader.read(picture(labels), excluding: []).map(\.text) == ["First", "Second", "Third", "Fourth"])
    }

    @Test(arguments: [610, 625, 640, 655, 765, 780, 795, 870, 885, 900, 1410, 1425, 1440])
    func readsEachLineOnceAcrossSectionEdges(y: Int) throws {
        var reader = ScreenText()
        let image = picture([Label(text: "Boundary sentence", y: CGFloat(y))], height: 1700)
        #expect(try reader.read(image, excluding: []).map(\.text) == ["Boundary sentence"])
    }

    /// Vision can lose lines, or return nothing at all, for some crops of a dense window. This layout
    /// came back empty when read in shorter sections.
    @Test func readsEveryLineOfADenseDarkWindow() throws {
        let sentences = [
            "The committee reviewed the annual budget on Tuesday", "Rainfall in the valley rose by 12.5% last year",
            "Please send the revised draft before Friday noon", "Bridge repairs will not begin until late October",
            "Illinois mills filled 1,110 orders in July",
        ]
        let labels = (0..<84).map { index in
            Label(text: "\(100 + index) " + sentences[index % 5], x: index.isMultiple(of: 2) ? 40 : 760,
                  y: 20 + CGFloat(index / 2) * 20.8, size: 13)
        }
        var reader = ScreenText()
        let words = try reader.read(picture(labels, width: 1440, height: 900, dark: true), excluding: [])
        // Vision may misread a letter, so lines are told apart by their numbers.
        #expect(words.map { String($0.text.prefix(3)) } == labels.map { String($0.text.prefix(3)) })
    }

    @Test func sectionsHoldEveryShortLineWhole() {
        for height in 3...3000 {
            let rows = ScreenText.sectionRows(height: height)
            #expect(rows.first?.lowerBound == 0 && rows.last?.upperBound == height)
            #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.upperBound - $1.lowerBound >= ScreenText.overlap })
        }
    }

    @Test func withholdsWrappedValueBelowLabelAndCopyButton() throws {
        let image = picture([
            Label(text: "Public header", y: 25), Label(text: "Recovery phrase", y: 90),
            Label(text: "Copy", x: 620, y: 90), Label(text: "maple river cedar trail", y: 150),
            Label(text: "oak hill green field", y: 196), Label(text: "Outside the block", y: 400),
        ], height: 480)
        var reader = ScreenText()
        #expect(try reader.read(image, excluding: []).map(\.text) == ["Public header", "Outside the block"])
    }

    @Test func withholdsStackedAndSplitValues() throws {
        var reader = ScreenText()
        let image = picture([
            Label(text: "Meeting notes", y: 20), Label(text: "Recovery phrase", y: 80),
            Label(text: "maple river", y: 135), Label(text: "cedar trail", x: 540, y: 135),
            Label(text: "Recovery code", y: 200), Label(text: "apple", x: 385, y: 200),
            Label(text: "beach", x: 650, y: 200), Label(text: "Next steps", y: 260),
            Label(text: "End of notes", y: 460),
        ], height: 525)
        #expect(try reader.read(image, excluding: []).map(\.text) == ["Meeting notes", "End of notes"])
    }

    @Test func withholdsUnsafeText() throws {
        var reader = ScreenText()
        let image = picture([
            Label(text: "Meeting notes", y: 20), Label(text: "sample@example.com", y: 80),
            Label(text: "Recovery code", y: 140), Label(text: "maple river", x: 520, y: 140),
            Label(text: "Next steps", y: 200),
        ], height: 260)
        #expect(try reader.read(image, excluding: []).map(\.text) == ["Meeting notes"])
    }

    @Test func cancellationLeavesStateUntouched() async throws {
        let image = picture([Label(text: "Opening paragraph", y: 40)])
        var reader = ScreenText()
        let words = try reader.read(image, excluding: [])
        let before = reader
        let after = await Task {
            var reader = before
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) {
                try reader.read(picture([Label(text: "Other words", y: 40)]), excluding: [])
            }
            return reader
        }.value
        var resumed = after
        #expect(resumed.regionsRead == 1)
        #expect(try resumed.read(image, excluding: []) == words)
        #expect(resumed.regionsReused == 1)
    }

    @Test func ignoresBlankAndTinyImages() throws {
        var reader = ScreenText()
        #expect(try reader.read(picture([]), excluding: []).isEmpty)
        #expect(try reader.read(picture([], width: 1, height: 1), excluding: []).isEmpty)
    }
}
