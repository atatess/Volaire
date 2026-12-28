import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive

/// The user's pointer goes back to them, but not while something is open that closes without it.
@Suite(.timeLimit(.minutes(1))) struct PerchTests {
    private static let lens = Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 640, height: 400), picture: CGSize(width: 320, height: 200))
    /// A page of 640 by 400 points with something painted on it. A picture has half as many pixels.
    private static func page(_ paint: [CGRect] = [], fill: UInt32 = 0xFFF4_F4F4) -> Frame {
        frame(fill: fill, paint: paint.map { ($0.applying(.init(scaleX: 0.5, y: 0.5)), 0xFF30_3030) })
    }
    private func scene(_ paint: [CGRect] = [], fill: UInt32 = 0xFFF4_F4F4) -> Scene { Scene(shots: [.init(lens: Self.lens, frame: Self.page(paint, fill: fill))]) }
    private static let menu = CGRect(x: 80, y: 60, width: 160, height: 140), other = CGRect(x: 420, y: 250, width: 160, height: 100)
    private let button = CGPoint(x: 100, y: 50), window = CGRect(x: 0, y: 0, width: 640, height: 400)

    @Test func staysWhileAMenuIsOpen() throws {
        let perch = try #require(Perch(at: button, opens: true).kept(since: scene(), now: scene([Self.menu]), window: window))
        // Nothing new happens, but it is still open, also with another row lit.
        #expect(perch.kept(since: scene([Self.menu]), now: scene([Self.menu]), window: window) != nil)
        #expect(perch.kept(since: scene([Self.menu]), now: scene([Self.menu.insetBy(dx: 0, dy: 12)]), window: window) != nil)
        #expect(perch.kept(since: scene([Self.menu]), now: scene(), window: window) == nil)
        // It led to another window.
        #expect(perch.kept(since: scene([Self.menu]), now: scene([Self.menu]), window: CGRect(x: 40, y: 40, width: 300, height: 200)) == nil)
    }

    /// Ticking a box in it leaves it open. A click beside it closes it.
    @Test func staysForAClickInsideTheMenu() throws {
        let first = try #require(Perch(at: button, opens: true).kept(since: scene(), now: scene([Self.menu]), window: window))
        let ticked = scene([Self.menu.divided(atDistance: 20, from: .maxYEdge).remainder])
        #expect(Perch(at: CGPoint(x: 120, y: 190), opens: true, after: first).kept(since: scene([Self.menu]), now: ticked, window: window) != nil)
        #expect(Perch(at: CGPoint(x: 500, y: 50), opens: true, after: first).kept(since: scene([Self.menu]), now: scene(), window: window) == nil)
    }

    @Test func goesBackWhenNothingOpenedThere() {
        let row = CGRect(x: 20, y: 40, width: 500, height: 24)
        for (name, after) in [("nothing", scene()), ("a row that is lit", scene([row])), ("something far away", scene([Self.other])), ("a new page", scene(fill: 0xFF10_1010))] {
            #expect(Perch(at: button, opens: true).kept(since: scene(), now: after, window: window) == nil, "\(name)")
        }
        // Scrolling changes a lot and opens nothing.
        #expect(Perch(at: button, opens: false).kept(since: scene(), now: scene([Self.menu]), window: window) == nil)
    }

    private func world(after: @escaping @Sendable (Step, FakeWorld) -> Void) -> FakeWorld {
        let world = FakeWorld()
        world.set { $0.frame = Self.page(); $0.window = CGRect(x: 0, y: 0, width: 640, height: 400); $0.after = after }
        return world
    }
    private static func show(_ world: FakeWorld, _ paint: [CGRect]) { world.set { $0.frame = page(paint); $0.news += 1; $0.newsShown = hostTime() } }
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot { Pilot(model: "test", limits: .init(), world: world, mind: mind.mind, report: log.add) }

    /// A shop menu that closes as soon as the pointer leaves it.
    @Test func thePointerWaitsForTheChoice() async {
        let world = world { step, world in
            guard case let .click(_, _, _, label, _) = step else { return }
            Self.show(world, label == "Products" ? [Self.menu] : [])
        }
        let log = Log(), mind = FakeMind([.text("click 50,25 Products\n")], [.text("click 60,50 Lamps\n")], [.text("done Chosen.\n")])
        await pilot(mind, world, log).request("choose lamps")
        #expect(await eventually { log.finished == "Chosen." })
        #expect(await eventually { !world.state.returns.isEmpty })
        #expect(world.state.returns.first == 2)
    }

    /// Otherwise they have it back as soon as the picture is taken, and at once after a click into a field.
    @Test func thePointerGoesBackAfterOrdinaryClicks() async {
        for role in ["AXButton", "AXTextField"] {
            let world = world { _, world in Self.show(world, [Self.other]) }
            world.set { $0.target.role = role }
            let log = Log(), mind = FakeMind([.text("click 50,25 Name\n")], [.pause(.milliseconds(300)), .text("done Fine.\n")])
            await pilot(mind, world, log).request("go")
            #expect(await eventually { !world.state.returns.isEmpty })
            #expect(!log.ended && world.state.returns.first == 1)
            #expect(await eventually { log.ended })
        }
    }

    /// Another page or a filter looks like something that is open. That must not keep the pointer after the work.
    @Test(arguments: [true, false]) func thePointerIsBackInTheEnd(_ isMenu: Bool) async {
        let shop = [CGRect(x: 40, y: 90, width: 120, height: 100), CGRect(x: 200, y: 90, width: 120, height: 100), CGRect(x: 360, y: 90, width: 120, height: 100), CGRect(x: 40, y: 240, width: 440, height: 120)]
        let world = world { step, world in
            guard case let .click(_, _, _, label, _) = step else { return }
            Self.show(world, label == "Lamps" ? shop : isMenu ? [Self.menu] : [CGRect(x: 110, y: 40, width: 420, height: 330)])
        }
        let log = Log(), mind = FakeMind([.text("click 50,25 Products\n")], [.text(isMenu ? "click 60,50 Lamps\n" : "wait 0.2\n")], [.text("done Chosen.\n")])
        await pilot(mind, world, log).request("choose lamps")
        #expect(await eventually(10) { log.finished == "Chosen." })
        #expect(await eventually { !world.state.returns.isEmpty })
    }
}
