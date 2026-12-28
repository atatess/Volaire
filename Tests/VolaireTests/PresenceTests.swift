import AppKit
import Testing
import VolaireVoice
@testable import Volaire
@testable import VolaireLive

/// The bubble, the pointer and the drawings, without putting any of them on the screen.
@Suite @MainActor struct PresenceTests {
    private func answer(_ text: String, _ number: Int = 1) -> Bubble.Speech { .init(text: text, kind: .answer, number: number) }

    @Test func showsWhatIsNewAndNothingTwice() {
        var talk = Talk()
        #expect(talk.next(nil, isHearing: false) == .nothing)
        let first = Bubble.Speech(text: "It was", kind: .passing), whole = answer("It was May.")
        #expect(talk.next(first, isHearing: false) == .show(first))
        #expect(talk.next(first, isHearing: false) == .nothing)
        #expect(talk.next(whole, isHearing: false) == .show(whole))
        // Words that may become a request leave it open, and it is still wanted if they were nothing.
        #expect(talk.next(nil, isHearing: true) == .nothing)
        #expect(talk.next(whole, isHearing: false) == .nothing)
        // They became one, and that was taken back.
        #expect(talk.next(nil, isHearing: false) == .dismiss)
        #expect(talk.next(whole, isHearing: false) == .show(whole))
        // The same once it was read: it does not come back.
        talk.closed(whole, byUser: false)
        #expect(talk.next(nil, isHearing: false) == .dismiss)
        #expect(talk.next(whole, isHearing: false) == .nothing)
        // The same words for another request are new.
        #expect(talk.next(answer("It was May.", 2), isHearing: false) == .show(answer("It was May.", 2)))
        talk.again(whole)
        #expect(talk.wanted == whole)
    }

    @Test func aBubbleTheUserClosedStaysClosedUntilTheEnd() {
        var talk = Talk()
        let one = Bubble.Speech(text: "One", kind: .passing, number: 3), more = Bubble.Speech(text: "One two", kind: .passing, number: 3)
        _ = talk.next(one, isHearing: false)
        talk.closed(one, byUser: true)
        #expect(talk.next(more, isHearing: false) == .nothing)
        #expect(talk.next(answer("One two three.", 4), isHearing: false) == .show(answer("One two three.", 4)))
        // The clock closed it, so the next remark is new.
        var other = Talk()
        _ = other.next(one, isHearing: false)
        other.closed(one, byUser: false)
        #expect(other.next(more, isHearing: false) == .show(more))
    }

    @Test func leavesTimeToRead() throws {
        let short = try #require(Bubble.reading(answer("Done."))), long = try #require(Bubble.reading(answer(String(repeating: "word ", count: 60))))
        #expect(short >= 3 && short < 5 && long > 20 && long < 40)
        #expect(try #require(Bubble.reading(.init(text: "No access.", kind: .problem))) > short)
        // These wait for the user.
        #expect(Bubble.reading(.init(text: "Which one?", kind: .question)) == nil && Bubble.reading(.init(text: "Send it?", kind: .confirm(1))) == nil)
    }

    @Test func onlySourcesAreLinks() {
        let text = BubbleView.written(answer("Use *.txt and `a_b_c`. [apple.com](https://apple.com/x) 2 * 3 * 4"))
        #expect(String(text.characters) == "Use *.txt and `a_b_c`. apple.com 2 * 3 * 4")
        #expect(text.runs.compactMap(\.link) == [URL(string: "https://apple.com/x")!])
        #expect(BubbleView.written(answer("[x](javascript:alert)")).runs.allSatisfy { $0.link == nil })
        let planet = BubbleView.written(answer("[en.wikipedia.org](https://en.wikipedia.org/wiki/Mercury_(planet)?a=b)."))
        #expect(String(planet.characters) == "en.wikipedia.org." && planet.runs.compactMap(\.link) == [URL(string: "https://en.wikipedia.org/wiki/Mercury_(planet)?a=b")!])
    }

    /// The words come from a model that has just read a page, and the page can be anybody's.
    @Test func aLinkSaysWhereItLeads() {
        for text in ["[paypal.com](https://evil.example/a)", "[paypal.com]**(https://evil.example/a)**", "[[paypal.com](https://?)](https://evil.example/a)", "[www.paypal.com](https://paypal.com@evil.example/a)"] {
            for text in [text, Pilot.plain(text)] {
                let written = BubbleView.written(answer(text))
                #expect(written.runs.allSatisfy { $0.link == nil } || String(written.characters).contains("evil.example"), "\(text)")
            }
        }
        // In a question nothing is a link. Its names come from the screen.
        let question = "Press “Send [details](https://evil.example/a)” in Safari?"
        let written = BubbleView.written(.init(text: question, kind: .confirm(1)))
        #expect(String(written.characters) == question && written.runs.allSatisfy { $0.link == nil })
    }

    @Test func anAnsweredQuestionGoesAway() {
        var talk = Talk()
        let remark = Bubble.Speech(text: "Looking for Bob", kind: .passing), question = Bubble.Speech(text: "Send it?", kind: .confirm(1))
        _ = talk.next(remark, isHearing: false)
        talk.closed(remark, byUser: true)
        #expect(talk.next(question, isHearing: false) == .show(question))
        // After the yes, the last remark counts again. The user has closed that one already.
        #expect(talk.next(remark, isHearing: false) == .dismiss)
        #expect(talk.next(nil, isHearing: false) == .dismiss)
    }

    @Test func itsSizeFollowsTheWords() {
        let small = BubbleView.size(of: answer("Done.")), wide = BubbleView.size(of: answer(String(repeating: "Quite a few words. ", count: 12)))
        let endless = BubbleView.size(of: answer(String(repeating: "Quite a few words. ", count: 400))), asks = BubbleView.size(of: .init(text: "Send it?", kind: .confirm(1), key: "⌥⇧↩"))
        #expect(small.width < 200 && small.height < 80)
        #expect(wide.width <= 380 && wide.height > small.height)
        #expect(endless.height < 420)
        #expect(asks.width > 230 && asks.height > small.height)
    }

    @Test func withoutAPictureItGoesBesideThePoint() {
        let bounds = CGRect(x: 0, y: 30, width: 1600, height: 900), size = CGSize(width: 300, height: 100)
        for anchor in [CGPoint(x: 800, y: 500), CGPoint(x: 5, y: 35), CGPoint(x: 1595, y: 925), CGPoint(x: 1595, y: 35), CGPoint(x: 5, y: 925)] {
            let place = Presence.beside(anchor, size, in: bounds, avoiding: [CGRect(origin: anchor, size: .zero).insetBy(dx: -10, dy: -10)])
            #expect(bounds.contains(place) && !place.contains(anchor), "\(anchor)")
        }
        // Below right is taken.
        let place = Presence.beside(CGPoint(x: 800, y: 500), size, in: bounds, avoiding: [CGRect(x: 810, y: 510, width: 300, height: 300)])
        #expect(!place.intersects(CGRect(x: 810, y: 510, width: 300, height: 300)))
    }

    /// A click there is meant for Volaire, or has to go through both of its windows.
    @Test func theBubblesPlaceCountsLikeThePills() {
        let place = PanelPlace()
        place.update(frame: CGRect(x: 0, y: 0, width: 100, height: 20), key: false)
        place.update(bubble: CGRect(x: 500, y: 500, width: 100, height: 20))
        #expect(place.covers(CGPoint(x: 50, y: 10)) && place.covers(CGPoint(x: 550, y: 510)) && !place.covers(CGPoint(x: 300, y: 300)))
        place.update(bubble: .null)
        #expect(!place.covers(CGPoint(x: 550, y: 510)))
    }

    @Test func clearingNeedsNoModel() {
        for words in ["Clear that.", "clear", "Temizle!", "Remove the drawing"] { #expect(LiveSession.isClear(words), "\(words)") }
        for words in ["clear my calendar", "remove that row", "clear the cart", ""] { #expect(!LiveSession.isClear(words), "\(words)") }
    }

    @Test func everyShapeBecomesSomethingToSee() {
        let size = CGSize(width: 1000, height: 800), points = [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 200, y: 400)]
        for shape in Drawing.Shape.allCases {
            for filled in [false, true] {
                let sketch = Sketch(shape, points: points, area: CGRect(x: 100, y: 100, width: 200, height: 80), text: "Words", filled: filled)
                let layers = Sketching.layers(for: sketch, at: { $0 }, size: size)
                #expect(!layers.isEmpty, "\(shape)")
                for case let layer as CAShapeLayer in layers { #expect(layer.path?.isEmpty == false && CGRect(origin: .zero, size: size).contains(layer.path!.boundingBox), "\(shape)") }
            }
        }
        // A label at the edge moves in, so all of it can be read.
        let label = Sketching.layers(for: Sketch(.label, points: [CGPoint(x: 995, y: 795)], text: "A few more words"), at: { $0 }, size: size)
        #expect(label.first.map { CGRect(origin: .zero, size: size).contains($0.frame) } == true)
    }

    @Test func aCurveGoesThroughAllItsPlaces() {
        let points = (0..<8).map { CGPoint(x: 100 + cos(Double($0) / 8 * 2 * .pi) * 50, y: 100 + sin(Double($0) / 8 * 2 * .pi) * 50) }
        let box = Sketching.smooth(points + [points[0]], closed: true).boundingBoxOfPath
        // Close to a circle, although only eight places were given.
        #expect(abs(box.width - 100) < 3 && abs(box.height - 100) < 3 && abs(box.midX - 100) < 1)
    }
}

@Suite @MainActor struct PillTests {
    @Test func standsBesideWhatIsInTheMenuBarAlready() {
        let screen = NSRect(x: 0, y: 0, width: 3440, height: 1440), pill = NSRect(x: 1640, y: 1413, width: 160, height: 24)
        #expect(QuickPanel.clear(pill, of: [], in: screen) == 1640)
        #expect(QuickPanel.clear(pill, of: [NSRect(x: 100, y: 1411, width: 136, height: 29)], in: screen) == 1640)
        let timer = NSRect(x: 1652, y: 1411, width: 136, height: 29)
        #expect(QuickPanel.clear(pill, of: [timer], in: screen) == 1796)
        // The same start, whatever it says.
        #expect(QuickPanel.clear(NSRect(x: 1560, y: 1413, width: 320, height: 24), of: [timer], in: screen) == 1796)
        // Two in a row.
        let second = NSRect(x: 1790, y: 1411, width: 120, height: 29)
        #expect(QuickPanel.clear(pill, of: [timer, second], in: screen) == 1918)
        // Too far to the right it would be on the symbols there.
        #expect(QuickPanel.clear(NSRect(x: 1360, y: 1413, width: 720, height: 24), of: [NSRect(x: 1652, y: 1411, width: 300, height: 29)], in: screen) == 924)
    }
}
