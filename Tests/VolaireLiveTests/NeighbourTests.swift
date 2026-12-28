import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive

/// On Hacker News, “click 188,97 new” hit the link “Hacker News”, a few points to the left of “new”.
struct NeighbourTests {
    typealias Place = (area: CGRect, target: Target)

    /// Things side by side at the height of 100 points. The model's 40,50 is at 80,100.
    private static func place(_ from: Double, _ to: Double, _ names: String..., role: String = "AXLink", _ change: (inout Target) -> Void = { _ in }) -> Place {
        let area = CGRect(x: from, y: 92, width: to - from, height: 16)
        var target = Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", role: role, names: names)
        (target.frame, target.extent, target.page) = (area, area, "news.ycombinator.com/news")
        if role == "AXLink" { target.link = URL(string: "https://news.ycombinator.com/newest") }
        change(&target)
        return (area, target)
    }

    private func world(_ places: Place...) -> FakeWorld {
        let world = FakeWorld()
        world.set {
            $0.target = Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", role: "AXWebArea")
            $0.target.page = "news.ycombinator.com/news"
            $0.places = places
        }
        return world
    }

    /// Where the clicks went, across.
    private func clicked(_ world: FakeWorld, _ line: String = "click 40,50 new") async -> [Double] {
        let log = Log(), mind = FakeMind([.text(line + "\n")], [.answer("ok")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("open the newest stories")
        #expect(await eventually { log.ended || log.question != nil })
        #expect(log.question == nil)
        return world.state.points.compactMap { $0.first.map { Double($0.x) } }
    }

    // MARK: A near miss

    /// The middle one has the measures of the real page: the miss was 13 points inside, and 5 points of nothing lie between the links.
    @Test(arguments: [(82.0, 0.0), (90, 0), (94, 5), (98, 12), (102, 0)]) func goesToTheLinkOfThatName(edge: Double, gap: Double) async {
        let new = edge + gap
        #expect(await clicked(world(Self.place(-5, edge, "Hacker News"), Self.place(new, new + 27, "new"), Self.place(new + 40, new + 70, "past"))) == [new + 13.5])
    }

    /// The cell around the links covers all of them, and Chrome names it again for the next place.
    @Test(arguments: [0.0, 1, 3, 5, 7, 9, 12, 13], [18.0, 27]) func inChromeAsWell(gap: Double, width: Double) async {
        let new = 90 + gap, world = world(Self.place(0, 90, "Hacker News"), Self.place(new, new + width, "new"), Self.place(new + width + 12, new + width + 40, "past"), Self.place(-20, 600, "", role: "AXCell"))
        world.set { $0.remembers = true }
        #expect(await clicked(world) == [new + width / 2])
    }

    /// The control reaches a little further than it says.
    @Test func overItsOwnBorder() async {
        var own = Self.place(0, 90, "Hacker News")
        own.area.size.width = 95
        #expect(await clicked(world(own, Self.place(95, 125, "new"))) == [110])
    }

    @Test func toTheLeftAsWell() async {
        #expect(await clicked(world(Self.place(40, 74, "new"), Self.place(74, 120, "past"))) == [57])
    }

    /// A small line between two links is no neighbour.
    @Test func overWhatCannotBePressed() async {
        #expect(await clicked(world(Self.place(0, 90, "Hacker News"), Self.place(90, 97, "|", role: "AXStaticText"), Self.place(97, 125, "new"))) == [111])
    }

    @Test func theNearerEdgeDecides() async {
        #expect(await clicked(world(Self.place(0, 40, "new"), Self.place(40, 90, "Hacker News"), Self.place(90, 120, "new"))) == [105])
    }

    // MARK: Everything else stays where it was

    @Test(arguments: [
        // The model's own word for what it saw.
        ("click 40,50 front page", "AXLink", "new"), ("click 40,50 News", "AXLink", "News"), ("click 40,50 Hacker News front page", "AXLink", "Hacker News front page"),
        // Only the very same name counts, and only on something to press.
        ("click 40,50 new", "AXLink", "newest"), ("click 40,50 new", "AXLink", "new, 3 comments"), ("click 40,50 new", "AXStaticText", "new"), ("click 40,50 new", "AXTextField", "new"), ("click 40,50 new", "AXPopUpButton", "new"),
        // Another kind of click.
        ("right click 40,50 new", "AXLink", "new"), ("double 40,50 new", "AXLink", "new"), ("cmd+click 40,50 new", "AXLink", "new"),
    ]) func otherwise(line: String, role: String, name: String) async {
        let points = await clicked(world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, name, role: role)), line)
        #expect(!points.isEmpty && points.allSatisfy { $0 == 80 }, "\(line): \(points)")
    }

    /// Whoever hits the middle of an icon means it. The model often has its own word for one, and the icon beside it may be called just that.
    @Test(arguments: [(66.0, 94.0), (68, 92), (60, 90)]) func theMiddleIsMeant(from: Double, to: Double) async {
        #expect(await clicked(world(Self.place(from, to, "Compose", role: "AXButton"), Self.place(to, to + 28, "New"))) == [80])
    }

    @Test func aWideOneIsMeantFarFromItsEdge() async {
        let world = world(Self.place(-300, 106, "Hacker News"), Self.place(106, 140, "new"))
        #expect(await clicked(world) == [80])
        #expect(world.state.looks < 4)
    }

    @Test func whatIsFurtherAwayDoesNotCount() async {
        #expect(await clicked(world(Self.place(0, 86, "Hacker News"), Self.place(104, 140, "new"))) == [80])
    }

    @Test func onlyTheVeryNextOneCounts() async {
        #expect(await clicked(world(Self.place(0, 86, "Hacker News"), Self.place(86, 96, "past"), Self.place(96, 130, "new"))) == [80])
    }

    /// Its value is not among its names, and neither is the meaning of a symbol.
    @Test(arguments: [("Filter", "AXPopUpButton"), ("Filter", "AXMenuButton"), ("+", "AXButton"), ("", "AXButton"), ("Create|+", "AXButton")]) func whatSaysTooLittleAboutItself(name: String, role: String) async {
        #expect(await clicked(world(Self.place(0, 90, name, role: role) { $0.names = name.split(separator: "|").map(String.init) }, Self.place(90, 120, "All")), "click 40,50 All") == [80])
    }

    /// Someone who names a field and hits it unnamed must not press the button beside it.
    @Test(arguments: ["AXTextField", "AXGroup", "AXStaticText"]) func onlyAWrongButtonOrLinkIsLeft(role: String) async {
        #expect(await clicked(world(Self.place(0, 90, "Address", role: role), Self.place(90, 120, "Look up")), "click 40,50 Look up") == [80])
    }

    /// The part of another site in a page, the page beside the browser's own buttons, a dialog, another window and another app.
    @Test(arguments: 0..<5) func itCrossesNoBorder(which: Int) async {
        let other = Self.place(90, 120, "new") {
            switch which {
            case 0: $0.page = "ads.example/frame"
            case 1: $0.page = ""
            case 2: $0.sheet = true
            case 3: $0.window = "Another"
            default: $0.pid = 200
            }
        }
        #expect(await clicked(world(Self.place(0, 90, "Hacker News"), other)) == [80])
    }

    @Test(arguments: [true, false]) func aSheetIsLeftAlone(both: Bool) async {
        #expect(await clicked(world(Self.place(0, 90, "Hacker News") { $0.sheet = true }, Self.place(90, 120, "new") { $0.sheet = both })) == [80])
    }

    /// Two windows can have the same title.
    @Test func whatIsBesideTheWindowIsNotClicked() async {
        let world = world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, "new"))
        world.set { $0.window = CGRect(x: 0, y: 0, width: 90, height: 400) }
        #expect(await clicked(world) == [])
    }

    /// Whoever answers a question must have read it, wherever the link leads.
    @Test(arguments: ["OK", "Yes", "Evet"]) func anAnswerIsNotGuessed(name: String) async {
        #expect(await clicked(world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, name)), "click 40,50 \(name)").allSatisfy { $0 == 80 })
    }

    @Test func whatIsBehindAnotherAppIsLeftAlone() async {
        let world = world(Self.place(0, 90, "Hacker News") { $0.pid = 200 }, Self.place(90, 120, "new") { $0.pid = 200 })
        #expect(await clicked(world).allSatisfy { $0 == 80 })
    }

    /// A guess must never do more than show something.
    @Test(arguments: ["AXLink", "AXButton"], ["Delete", "Send", "Buy now", "OK", "Yes", "Like", "Follow", "Log out", "Download", "Sil", "Gönder"])
    func nothingThatDoesSomethingIsGuessed(role: String, name: String) async {
        // Unlike the pages of Hacker News, this address does not say what it is.
        func there(_ target: inout Target) { target.page = "example.com/x"; if target.role == "AXLink" { target.link = URL(string: "https://example.com/pages/12") } }
        let world = world(Self.place(0, 90, "Archive view") { there(&$0) }, Self.place(90, 120, name, role: role) { there(&$0) }), log = Log()
        let mind = FakeMind([.text("click 40,50 \(name)\n")], [.answer("ok")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("go on")
        #expect(await eventually { log.ended || log.question != nil })
        if log.question != nil { await pilot.decide(true) }
        #expect(await eventually { log.ended })
        #expect(world.state.points.compactMap(\.first).allSatisfy { $0.x == 80 }, "\(world.state.points)")
    }

    @Test func norAButtonThatDoesNotSayWhatItDoes() async {
        #expect(await clicked(world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, "new", role: "AXButton"))) == [80])
    }

    @Test(arguments: ["https://news.ycombinator.com/vote?id=1&how=up", "https://example.com/logout", "javascript:void(0)"]) func norALinkThatLeadsToADeed(address: String) async {
        #expect(await clicked(world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, "new") { $0.link = URL(string: address) })) == [80])
    }

    // MARK: Time

    @Test func anAppThatIsSlowToAnswerIsAskedOnce() async {
        let world = world(Self.place(0, 90, "Hacker News"), Self.place(90, 130, "") { $0.unread = true }), start = hostTime()
        #expect(await clicked(world) == [80])
        #expect(hostTime() - start < 1.2)
    }

    @Test func aSlowAnswerCostsAThirdOfASecondAtMost() async {
        let world = world(Self.place(0, 90, "Hacker News"), Self.place(90, 130, "", role: "AXStaticText"))
        world.set { $0.lateLook = .milliseconds(120) }
        #expect(await clicked(world) == [80])
        let plain = self.world(Self.place(-200, 300, "Hacker News"))
        #expect(await clicked(plain) == [80])
        #expect(world.state.looks - plain.state.looks <= 3, "\(world.state.looks), \(plain.state.looks)")
    }

    @Test func itLooksAFewTimesAtMost() async {
        let near = world(Self.place(0, 90, "Hacker News")), far = world(Self.place(0, 200, "Hacker News"))
        #expect(await clicked(near, "click 40,50 front page") == [80])
        #expect(await clicked(far, "click 40,50 front page") == [80])
        #expect(near.state.looks - far.state.looks == 6, "\(near.state.looks), \(far.state.looks)")
    }

    // MARK: What changes

    /// The new place has to look the way the model saw it, just like the old one, and however often the model tries.
    @Test func anotherRowIsNotTakenOnTheSecondTry() async {
        let world = world(Self.place(66, 96, "hide")), log = Log()
        let first = world.state.news
        // Each reply comes once the screen has changed after its picture.
        let mind = FakeMind([.until { world.state.news > first }, .text("click 40,50 hide\n")], [.until { world.state.news > first + 1 }, .text("click 40,50 hide\n")], [.answer("ok")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("hide the first story")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 0, y: 0, width: 320, height: 200), 0xFF90_9090)])
        #expect(await eventually { mind.requests.count == 2 })
        // The second picture showed “hide” in this place. Now there is another row.
        world.set { $0.places = [Self.place(0, 90, "3 hours ago"), Self.place(90, 120, "hide")] }
        world.repaint([(CGRect(x: 0, y: 0, width: 320, height: 200), 0xFFFF_FFFF)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty, "\(world.state.points)")
    }

    /// Between two looks, “New” becomes something else or moves on. The last look comes right before the click, as with every other click.
    /// What was hit by mistake is not clicked either once it is known that something else is meant.
    @Test(arguments: [("Delete all", 84.0, 1, [350.0, 80]), ("Delete all", 84, 2, [350]), ("New", 86, 2, [350]), ("New", 84, 2, [350, 99])])
    func whatChangesBetweenTwoLooks(name: String, from: Double, after: Int, clicks: [Double]) async {
        let world = world(Self.place(300, 400, "Start"), Self.place(0, 84, "Hacker News"), Self.place(84, 114, "New"))
        world.set {
            $0.after = { _, world in
                world.repaint()
                guard world.state.steps.count == 1 else { return }
                let start = world.state.looks
                world.set { $0.whenLooked = { count, world in if count == start + after { world.set { $0.places[2] = Self.place(from, from + 30, name, role: name == "New" ? "AXLink" : "AXButton") } } } }
            }
        }
        #expect(await clicked(world, "click 175,50 Start\nclick 40,50 New") == clicks)
    }

    /// Both only show something, so nothing has to wait for the end of the sentence.
    @Test func itWorksWhileSomeoneSpeaks() async {
        let world = world(Self.place(0, 90, "Hacker News"), Self.place(90, 120, "new")), log = Log()
        let mind = FakeMind([.text("click 40,50 new\n")], [.answer("ok")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.hear(Spoken("look at the newest stories and then", isMeant: true), .speaking)
        #expect(await eventually { !world.state.steps.isEmpty })
        #expect(world.state.points.map { $0[0].x } == [105], "\(world.state.points)")
        await pilot.stop()
    }
}
