import CoreGraphics
import Foundation
import Testing
import os
@testable import VolaireLive
@testable import VolaireTransport

/// Remembers what was drawn, on top of the scripted Mac.
final class Canvas: World, @unchecked Sendable {
    let mac = FakeWorld()
    private let state = OSAllocatedUnfairLock(initialState: (sketches: [Sketch](), clears: 0))
    var sketches: [Sketch] { state.withLock { $0.sketches } }
    var clears: Int { state.withLock { $0.clears } }

    func draw(_ sketch: Sketch) async { state.withLock { $0.sketches.append(sketch) } }
    func clear() async { state.withLock { $0.sketches = []; $0.clears += 1 } }
    var drawings: Int { get async { sketches.count } }
    func open() async throws { try await mac.open() }
    func close() {}
    func scene() async throws -> Scene { try await mac.scene() }
    var changes: Int { mac.changes }
    var news: Int { mac.news }
    var newsShown: TimeInterval { mac.newsShown }
    var stirred: TimeInterval { mac.stirred }
    func newest(in area: CGRect) -> TimeInterval { mac.newest(in: area) }
    func changed(within seconds: TimeInterval) async { await mac.changed(within: seconds) }
    func front() async -> (pid: pid_t, text: String) { await mac.front() }
    var frontPID: pid_t { mac.frontPID }
    func hasWindow(_ pid: pid_t) -> Bool { true }
    var frontWindow: CGRect? { nil }
    func reading() async throws -> Reading? { nil }
    func target(at point: CGPoint) async -> Target { await mac.target(at: point) }
    func raise(at point: CGPoint) async -> Bool { false }
    func find(_ name: String, scrolling: Bool) async -> Found { await mac.find(name, scrolling: scrolling) }
    func command(_ path: [String]) async -> Command { .silent }
    func focus(submitting: Bool) async -> Target { await mac.focus(submitting: submitting) }
    func selection(at point: CGPoint) async -> Target? { nil }
    func release() {}
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? { try await mac.perform(step, at: points) }
}

struct DrawingTests {
    @Test func readsWhatToDraw() throws {
        let cases: [(String, Drawing)] = [
            ("circle 10,20 300,200", Drawing(.circle, [Spot(10, 20)], size: CGSize(width: 300, height: 200))),
            ("circle \"Save\"", Drawing(.circle, [Spot(named: "Save")])),
            ("circle filled #F2A65A 640,300 80,80", Drawing(.circle, [Spot(640, 300)], size: CGSize(width: 80, height: 80), tint: .init("#f2a65a"), filled: true)),
            ("box red filled 1,2 3,4", Drawing(.box, [Spot(1, 2)], size: CGSize(width: 3, height: 4), tint: .init("red"), filled: true)),
            ("underline blue \"Total\"", Drawing(.underline, [Spot(named: "Total")], tint: .init("blue"))),
            ("arrow 1,2 to 3,4", Drawing(.arrow, [Spot(1, 2), Spot(3, 4)])),
            ("line 1,2 3,4 5,6", Drawing(.line, [Spot(1, 2), Spot(3, 4), Spot(5, 6)])),
            ("curve filled green 1,2 3,4 5,6 1,2", Drawing(.curve, [Spot(1, 2), Spot(3, 4), Spot(5, 6), Spot(1, 2)], tint: .init("green"), filled: true)),
            ("label 5,6 red panda", Drawing(.label, [Spot(5, 6)], text: "red panda")),
            ("point \"Export\" Click here", Drawing(.point, [Spot(named: "Export")], text: "Click here")),
            ("point 7,8", Drawing(.point, [Spot(7, 8)])),
            // A few words beside a mark, but not behind the parts of a picture.
            ("circle 10,20 300,200 Your balance", Drawing(.circle, [Spot(10, 20)], size: CGSize(width: 300, height: 200), text: "Your balance")),
            ("box \"Save\" Click here", Drawing(.box, [Spot(named: "Save")], text: "Click here")),
            ("arrow 1,2 3,4 The total", Drawing(.arrow, [Spot(1, 2), Spot(3, 4)], text: "The total")),
            ("circle filled red 1,2 3,4 left eye", Drawing(.circle, [Spot(1, 2)], size: CGSize(width: 3, height: 4), tint: .init("red"), filled: true)),
        ]
        for (line, drawing) in cases { #expect(try Step.parse(line) == .draw(drawing), "\(line)") }
        #expect(try Step.parse("clear") == .clear)
        for line in ["circle", "circle 1,2", "circle 1,2 0,5", "arrow 1,2", "line 1,2", "label 1,2", "curve #12 1,2 3,4"] {
            #expect(throws: Step.Unreadable.self, "\(line)") { try Step.parse(line) }
        }
        #expect(!Step.draw(Drawing(.point, [Spot(7, 8)])).acts && !Step.clear.acts)
    }

    @Test func drawsWithoutTouchingTheMac() async {
        let world = Canvas(), log = Log()
        world.mac.set { $0.names["Total"] = [.one(place: CGPoint(x: 100, y: 50), area: CGRect(x: 80, y: 40, width: 40, height: 20))] }
        // The screen has 640 × 400 points, twice as many as the picture has pixels.
        let mind = FakeMind([.text("circle red 10,20 30,40\nunderline \"Total\"\nlabel 5,6 Here\nlook 1,1 5,5\n")], [.answer("There it is.")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("where is it")
        #expect(await eventually { log.ended })
        #expect(world.mac.state.steps.isEmpty)
        #expect(world.sketches.map(\.shape) == [.circle, .underline, .label])
        #expect(world.sketches.first?.area == CGRect(x: 20, y: 40, width: 60, height: 80))
        #expect(world.sketches.dropFirst().first?.area.map { $0.contains(CGRect(x: 80, y: 40, width: 40, height: 20)) } == true)
        #expect(world.sketches.last?.text == "Here" && world.sketches.last?.points == [CGPoint(x: 10, y: 12)])
        // Pictures leave drawings out, so the model has to be told.
        #expect(mind.text(1).contains("still there (3 in all)"))
        #expect(log.finished == "There it is.")
    }

    @Test func drawsNothingInPlacesItCannotKnow() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.text("circle \"Nowhere\"\nlabel 5,6 Here\n")], [.answer("Not there.")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("where is it")
        #expect(await eventually { log.ended })
        #expect(world.sketches.isEmpty)
        #expect(mind.text(1).contains("Nowhere"))
    }

    /// While the user is shown how something is done, their click is what everyone waits for.
    @Test func theUsersClickIsPartOfALesson() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.text("point 10,10 Click this\nwait 60\n")], [.answer("Well done.")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("teach me")
        #expect(await eventually { !world.sketches.isEmpty })
        await pilot.took(.click)
        #expect(await eventually(6) { log.ended })
        #expect(mind.text(1).contains("The user did something themselves") && !mind.text(1).contains("stepped in"))
        #expect(log.finished == "Well done.")
    }

    @Test func anAnswerCanBeReadWhileItIsWritten() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.answer("It was released"), .pause(.milliseconds(120)), .answer(" in May 2024. ([ope"), .pause(.milliseconds(120)), .answer("nai.com](https://openai.com/a))")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("when was it released")
        #expect(await eventually { log.ended })
        let written = log.events.compactMap { if case .writing(let text) = $0 { text } else { nil } }
        #expect(written.first == "It was released" && written.contains("It was released in May 2024."))
        #expect(log.finished == "It was released in May 2024. [openai.com](https://openai.com/a)")
        #expect(mind.requests.first?.searches == true)
        #expect(world.state.steps.isEmpty)
    }

    @Test func tellsWhereTheNextStepIs() async {
        let world = FakeWorld(), log = Log()
        await Pilot(model: "test", world: world, mind: FakeMind([.text("click 100,50 Open\n")], [.answer("ok")]).mind, report: log.add).request("open it")
        #expect(await eventually { log.ended })
        #expect(log.has(.aims(CGPoint(x: 200, y: 100))))
    }
}

struct RoomTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000), size = CGSize(width: 300, height: 100)

    private func detail(_ busy: (CGPoint) -> Bool) -> Detail {
        let columns = 100, rows = 63
        return Detail(columns: columns, rows: rows, (0..<columns * rows).map { busy(CGPoint(x: Double($0 % columns) * 16 + 8, y: Double($0 / columns) * 16 + 8)) ? 0.6 : 0 })
    }

    @Test func staysNearOnACalmScreen() throws {
        let anchor = CGPoint(x: 700, y: 400), place = try #require(detail { _ in false }.room(for: size, near: anchor, in: screen, avoiding: []))
        #expect(!place.contains(anchor) && place.insetBy(dx: -40, dy: -40).contains(anchor))
        #expect(screen.contains(place) && place.size == size)
    }

    /// Text on the left, nothing on the right.
    @Test func prefersThePlainSide() throws {
        let place = try #require(detail { $0.x < 800 }.room(for: size, near: CGPoint(x: 700, y: 400), in: screen, avoiding: []))
        #expect(place.minX >= 784)
    }

    @Test func leavesFreeWhatMustBeSeen() throws {
        let anchor = CGPoint(x: 700, y: 400), taken = [CGRect(x: 690, y: 380, width: 400, height: 200), CGRect(x: 690, y: 200, width: 400, height: 180)]
        let place = try #require(detail { _ in false }.room(for: size, near: anchor, in: screen, avoiding: taken))
        #expect(!taken.contains { $0.intersects(place) })
    }

    @Test func staysOnTheScreenInACorner() throws {
        let place = try #require(detail { _ in true }.room(for: size, near: CGPoint(x: 1599, y: 999), in: screen, avoiding: []))
        #expect(screen.contains(place))
        #expect(detail { _ in false }.room(for: CGSize(width: 1700, height: 100), near: .zero, in: screen, avoiding: []) == nil)
    }

    @Test func seesHowBrightAPlaceIs() throws {
        let half = frame(width: 400, height: 200, fill: 0xFF00_0000, paint: [(CGRect(x: 200, y: 0, width: 200, height: 200), 0xFFFF_FFFF)])
        #expect(try #require(half.brightness(in: CGRect(x: 10, y: 10, width: 150, height: 100))) < 0.01)
        #expect(try #require(half.brightness(in: CGRect(x: 230, y: 10, width: 500, height: 100))) > 0.99)
        #expect(abs(try #require(half.brightness(in: CGRect(x: 100, y: 0, width: 200, height: 200))) - 0.5) < 0.05)
        #expect(half.brightness(in: CGRect(x: 500, y: 0, width: 50, height: 50)) == nil)
    }

    /// Letters are busy, a plain wall is not.
    @Test func countsWhatIsOnThePicture() {
        let letters = (0..<8).flatMap { row in (0..<10).map { (CGRect(x: 32 + $0 * 12, y: 32 + row * 18, width: 6, height: 12), UInt32(0xFFFF_FFFF)) } }
        let detail = frame(width: 400, height: 240, paint: letters).detail(scale: 1)
        #expect(detail.amount(in: CGRect(x: 40, y: 40, width: 96, height: 110)) > 0.2)
        #expect(detail.amount(in: CGRect(x: 240, y: 40, width: 96, height: 110)) == 0)
    }
}
