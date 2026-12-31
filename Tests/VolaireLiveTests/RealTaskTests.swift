import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive
@testable import VolaireTransport

/// What went wrong when Volaire did real tasks on a real Mac.
@Suite(.timeLimit(.minutes(1))) struct RealTaskTests {
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot {
        Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
    }
    private static func chrome(_ role: String, _ names: [String] = []) -> Target {
        Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", window: "Leads", role: role, names: names)
    }

    @Test func anAppThatHangsGetsNoBlindInput() async {
        let world = FakeWorld(), log = Log()
        let editor = Target(pid: 100, app: "TextEdit", bundle: "com.apple.TextEdit", role: "AXTextArea")
        world.set {
            $0.focus = editor
            $0.after = { _, world in
                world.repaint()
                world.set { $0.focus.unread = true; $0.focus.role = "" }
            }
        }
        let mind = FakeMind([.text("type Bursa\npress return\ntype Izmir\n")], [.answer("TextEdit hangs.")])
        await pilot(mind, world, log).request("list the cities")
        #expect(await eventually(8) { log.ended })
        #expect(world.state.steps == [.type("Bursa")], "\(world.state.steps)")
        #expect(mind.text(1).contains("TextEdit is not responding"), "\(mind.text(1))")
        #expect(log.question == nil)
    }

    @Test func anAppThatNeverAnswersIsStillUsable() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(pid: 100, app: "Old game", bundle: "test.game", unread: true) }
        let mind = FakeMind([.text("type a\npress right\n")], [.answer("ok")])
        await pilot(mind, world, log).request("play")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
    }

    @Test func aShortcutWaitsForTheLettersBeforeIt() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("type Bursa\npress cmd+shift+t\n")], [.answer("ok")])
        await pilot(mind, world, log).request("write it")
        #expect(await eventually { log.ended })
        let times = world.state.times
        #expect(times.count == 2 && times[1] - times[0] >= 0.06, "\(times)")
    }

    /// The first click only brought the browser's window forward.
    @Test func aFieldWithoutTheKeyboardIsClickedOnceMore() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.target = Self.chrome("AXTextField", ["Full name"])
            $0.focus = Self.chrome("AXWebArea")
            $0.after = { _, world in
                world.repaint()
                if world.state.steps.count == 2 { world.set { $0.focus = Self.chrome("AXTextField", ["Full name"]) } }
            }
        }
        let mind = FakeMind([.text("click 40,50 Full name\ntype Selin Kaya\n")], [.answer("ok")])
        await pilot(mind, world, log).request("add the lead")
        #expect(await eventually { log.ended })
        let steps = world.state.steps
        #expect(steps.count == 3 && steps.first == steps[1] && steps.last == .type("Selin Kaya"), "\(steps)")
    }

    @Test(arguments: ["type e", "press cmd+a"]) func nothingIsTypedIntoAPageInsteadOfItsField(next: String) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Self.chrome("AXTextField", ["Search mail"]); $0.focus = Self.chrome("AXWebArea") }
        let mind = FakeMind([.text("click 40,50 Search mail\n\(next)\n")], [.answer("ok")])
        await pilot(mind, world, log).request("find it")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
        #expect(mind.text(1).contains("did not take the keyboard"), "\(mind.text(1))")
    }

    /// A slow second click on a file name would start renaming it.
    @Test func aFileNameIsNotClickedTwice() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.target = Target(app: "Finder", bundle: "com.apple.finder", role: "AXTextField", names: ["notes.txt"])
            $0.focus = Target(app: "Finder", bundle: "com.apple.finder", role: "AXOutline")
        }
        let mind = FakeMind([.text("click 40,50 notes.txt\npress space\n")], [.answer("ok")])
        await pilot(mind, world, log).request("show it")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
    }

    @Test(arguments: [("make the window larger", true), ("Put it in full screen", false), ("tam ekran yap", false)])
    func theGreenButtonEnlarges(said: String, larger: Bool) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Numbers", bundle: "com.apple.Numbers", role: "AXButton"); $0.target.enlarges = true }
        let mind = FakeMind([.text("click 40,50 Zoom\n")], [.answer("ok")])
        await pilot(mind, world, log).request(said)
        #expect(await eventually { log.ended })
        guard case .click(_, _, _, _, let held)? = world.state.steps.first else { Issue.record("no click"); return }
        #expect(held == (larger ? [.option] : []))
    }

    @Test func anAppThatStartsIsLookedAtOnceItHasAWindow() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.opened = 100; $0.hasWindow = false }
        let mind = FakeMind([.text("open Numbers\n")], [.answer("ok")])
        let began = hostTime()
        await pilot(mind, world, log).request("open Numbers")
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(mind.requests.count == 1)
        world.set { $0.hasWindow = true }
        #expect(await eventually { log.ended })
        #expect(hostTime() - began < 2)
    }

    /// Reading eight files took one reply each.
    @Test func oneCallLooksAtSeveralThingsInARow() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.window = CGRect(x: 100, y: 40, width: 200, height: 160) }
        let mind = FakeMind([.text("press space\nlook\npress down\nlook 10,10 100,50\npress down\nwait 0.3\nlook\n")], [.answer("ok")])
        await pilot(mind, world, log).request("read them")
        #expect(await eventually { log.ended })
        #expect(mind.pictures(1) == 4)
        let told = mind.text(1)
        #expect(told.contains("Close-up 1 of 50,20 100,80, after Pressing space."), "\(told)")
        #expect(told.contains("Close-up 2 of 10,10 100,50, after Pressing down.") && told.contains("Close-up 3 of 50,20"), "\(told)")
        // Each picture is taken after its own step, not at the end of the call.
        #expect(Set(mind.jpegs(1)).count == 4)
    }

    @Test func closeUpsHaveALimitAndAreSentOnce() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text(String(repeating: "press down\nlook 10,10 100,50\n", count: 12))], [.text("click 40,50 Open\n")], [.answer("ok")])
        await pilot(mind, world, log).request("read them")
        #expect(await eventually(20) { log.ended })
        #expect(mind.pictures(1) == 11 && mind.text(1).contains("ten times at most"), "\(mind.pictures(1))")
        #expect(mind.pictures(2) == 1)
    }

    @Test func aCloseUpWithoutAWindowSaysSo() async {
        let world = FakeWorld(), log = Log(), mind = FakeMind([.text("look\n")], [.answer("ok")])
        await pilot(mind, world, log).request("read it")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains("no window in front"))
    }

    @Test func theModelLearnsTheDateAndHowNumbersAreWritten() async {
        let now = Date(timeIntervalSince1970: 1_798_326_000), zone = TimeZone(identifier: "Europe/Istanbul")!
        let here = Prompt.setting(now, Locale(identifier: "en_TR"), zone), there = Prompt.setting(now, Locale(identifier: "en_US"), zone)
        #expect(here.contains("2026") && here.contains("1.234,5") && here.contains(";"), "\(here)")
        #expect(there.contains("1,234.5") && !there.contains(";"), "\(there)")
        #expect(here.contains("Türkiye, metric units, °C, TRY, Europe/Istanbul") && there.contains("miles, °F, USD"), "\(here) \(there)")
        let world = FakeWorld(), log = Log(), mind = FakeMind([.text("click 40,50 Open\n")], [.answer("ok")])
        await pilot(mind, world, log).request("open it")
        #expect(await eventually { log.ended })
        #expect(mind.text(0).contains("It is ") && !mind.text(1).contains("It is "))
    }

    /// Clicks on Keynote's first slide did nothing, and the model tried the same place five times.
    /// The rest of a desktop moves nearly all the time, so only the window counts.
    @Test(arguments: [(CGRect(x: 250, y: 20, width: 40, height: 40), true), (CGRect(x: 60, y: 60, width: 40, height: 40), false)])
    func aClickThatChangedNothingIsReported(painted: CGRect, isMissed: Bool) async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.window = CGRect(x: 0, y: 0, width: 400, height: 400)
            $0.frame = VolaireLiveTests.frame(number: 1)
            $0.after = { _, world in
                let next = VolaireLiveTests.frame(number: 2, paint: [(painted, 0xFFFF_FFFF)])
                world.set { $0.news += 1; $0.frame = next; $0.newsShown = hostTime() }
            }
        }
        let mind = FakeMind([.text("click 40,50 slide 1\n")], [.answer("ok")])
        await pilot(mind, world, log).request("show the first slide")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains("The last click changed nothing in this window") == isMissed, "\(mind.text(1))")
        #expect(mind.pictures(1) == 1)
    }

    /// Chrome offers to fill in a name while it is typed. Its list lies over the next field, and the click chose one of the offers.
    @Test(arguments: [("Email", ["escape", "click"]), ("Ada Demir", ["click"]), ("first suggestion", ["click"])])
    func aListOverTheNextFieldIsClosedFirst(label: String, keys: [String]) async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.target = Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", role: "AXStaticText", names: ["Ada Demir"])
            $0.target.suggested = true
            $0.after = { step, world in
                guard step == .press(Chord("escape")) else { return }
                world.set { $0.target = Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", role: "AXTextField", names: ["Email"]) }
            }
        }
        let mind = FakeMind([.text("click 40,50 \(label)\n")], [.answer("ok")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("Fill in the form")
        #expect(await eventually { log.ended })
        let ran = world.state.steps.compactMap { step -> String? in switch step { case .press(let chord): chord.key; case .click: "click"; default: nil } }
        #expect(ran == keys, "\(ran)")
    }

    /// Keynote draws its first slide beneath the toolbar.
    @Test(arguments: [(12.0, 1), (60.0, 1)]) func aClickOnAToolbarGoesToWhatItCovers(edge: Double, count: Int) async {
        let world = CoveredWorld(edge: 100 + edge), log = Log()
        let mind = FakeMind([.text("click 40,50 slide 1\n")], [.answer("ok")])
        await Pilot(model: "test", world: world, mind: mind.mind, report: log.add).request("show the first slide")
        #expect(await eventually { log.ended })
        let points = world.inner.state.points.compactMap(\.first)
        #expect(points.count == count && points[0].x == 80 && points[0].y == (edge < 30 ? 100 + edge : 100), "\(points)")
    }

    /// Pictures of a sheet that was still opening cost a whole reply, because nothing stayed where it was.
    @Test func aWindowMayFinishOpening() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.after = { _, world in
                world.repaint()
                world.set { $0.opensUntil = hostTime() + 0.6 }
            }
        }
        let mind = FakeMind([.text("press cmd+s\n")], [.answer("ok")])
        await pilot(mind, world, log).request("save it")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains("Fixture — Window"), "\(mind.text(1))")
    }

    @Test(arguments: [("Save As", "Save As:", true), ("Save", "Don’t Save", false), ("Save As", "Tags:", false), ("", "Save As:", false)])
    func aPlaceThatChangedIsFineWhenTheNamedThingIsThere(label: String, name: String, runs: Bool) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(pid: 100, app: "TextEdit", bundle: "com.apple.TextEdit", role: "AXTextField", names: [name]) }
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(400)), .text("click 40,50 \(label)\n")], [.answer("ok")])
        await pilot(mind, world, log).request("name it")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 0, y: 0, width: 120, height: 120), 0xFFFF_FFFF)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == (runs ? 1 : 0), "\(mind.text(1))")
    }

    @Test func answersCarryNoMarkdown() {
        #expect(Pilot.plain(" No. It is **closed**.\n\nSource: [TÜBİTAK’s page](https://tubitak.gov.tr/tr/burslar). ") == "No. It is closed.\n\nSource: TÜBİTAK’s page [tubitak.gov.tr](https://tubitak.gov.tr/tr/burslar).")
        // As the web search writes it. The name is always that of the real site.
        #expect(Pilot.plain("In May. ([openai.com](https://www.openai.com/x?utm_source=openai))") == "In May. [openai.com](https://www.openai.com/x?utm_source=openai)")
        #expect(Pilot.plain("[apple.com](https://evil.example/a)") == "apple.com [evil.example](https://evil.example/a)")
        // While it is written, a link shows once it is whole.
        #expect(Pilot.settled("In May. ([openai.com](https://www.op") == "In May.")
        #expect(Pilot.settled("a[1] is (2)") == "a[1] is (2)")
        #expect(Pilot.plain("2 ** 3 and a[1](x)") == "2 ** 3 and a[1](x)")
    }

    /// The question about 18 percent of 2,350 was never answered, only the one before it.
    @Test func anAnswerInBetweenIsStillThereAtTheEnd() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("say 18 percent of 2,350 is 423.\nclick 40,50 Open\n")], [.answer("The cheapest copy costs 700 TL.")])
        await pilot(mind, world, log).request("find the book")
        #expect(await eventually { log.ended })
        #expect(log.finished == "18 percent of 2,350 is 423.\n\nThe cheapest copy costs 700 TL.", "\(log.finished ?? "")")
    }
}

/// A window whose toolbar reaches down to `edge`.
final class CoveredWorld: World, @unchecked Sendable {
    let inner = FakeWorld(), edge: Double, below: String, names: [String], reaches: Bool, bundle: String
    /// `reaches` means that what is below goes on beneath the toolbar.
    init(edge: Double, below: String = "AXScrollArea", names: [String] = ["Untitled"], reaches: Bool = true, bundle: String = "com.apple.Keynote") {
        (self.edge, self.below, self.names, self.reaches, self.bundle) = (edge, below, names, reaches, bundle)
    }
    func open() async throws { try await inner.open() }
    func close() {}
    func scene() async throws -> Scene { try await inner.scene() }
    var changes: Int { inner.changes }
    var news: Int { inner.news }
    var newsShown: TimeInterval { inner.newsShown }
    var stirred: TimeInterval { 0 }
    func changed(within seconds: TimeInterval) async { await inner.changed(within: seconds) }
    func front() async -> (pid: pid_t, text: String) { await inner.front() }
    var frontPID: pid_t { inner.frontPID }
    func hasWindow(_ pid: pid_t) -> Bool { true }
    var frontWindow: CGRect? { nil }
    func reading() async throws -> Reading? { nil }
    func raise(at point: CGPoint) async -> Bool { false }
    func target(at point: CGPoint) async -> Target {
        var target = Target(pid: 100, app: "Fixture", bundle: bundle, role: point.y < edge ? "AXToolbar" : below, names: point.y < edge ? ["Untitled"] : names)
        target.frame = point.y < edge ? CGRect(x: 0, y: 0, width: 640, height: edge) : CGRect(x: 0, y: reaches ? 0 : edge, width: 640, height: 300)
        return target
    }
    func focus(submitting: Bool) async -> Target { await inner.focus(submitting: submitting) }
    func selection(at point: CGPoint) async -> Target? { await inner.selection(at: point) }
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? { try await inner.perform(step, at: points) }
    func release() { inner.release() }
}
