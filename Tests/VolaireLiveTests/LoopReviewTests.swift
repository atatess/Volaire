import CoreGraphics
import Foundation
import Testing
import os
@testable import VolaireLive
@testable import VolaireTransport

/// What a second review of the loop found.
@Suite(.timeLimit(.minutes(1))) struct LoopReviewTests {
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log, trace: (@Sendable (String, String) -> Void)? = nil) -> Pilot {
        Pilot(model: "test", world: world, mind: mind.mind, trace: trace, report: log.add)
    }

    @Test func usingTheMacWhileAskedAlsoEndsTheRestOfTheSameLine() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Messages", bundle: "com.apple.MobileSMS", role: "AXTextField", names: ["iMessage"]) }
        let mind = FakeMind([.text("type Hi\\nSee you at 8\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("say hi, then see you at 8")
        #expect(await eventually { log.question != nil })
        await pilot.took(.click)
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.type("Hi"), .press(Chord("return"))], "\(world.state.steps)")
    }

    @Test func aWaitBetweenTwoStepsIsWaitedFor() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("press cmd+space\nwait 2\ntype Calculator\n")], [.answer("ok")])
        await pilot(mind, world, log).request("open calculator")
        #expect(await eventually { log.ended })
        let times = world.state.times
        #expect(times.count == 2)
        let gap = times.count == 2 ? times[1] - times[0] : -1
        #expect(gap > 0.5, "gap \(gap), told: \(mind.text(1).prefix(40))")
    }

    @Test func approvalSurvivesASlowerReadingOfThePage() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Google Chrome", bundle: "com.google.Chrome", window: "Shop", role: "AXTextField", names: ["Card holder"], text: "Ada", submits: nil) }
        let mind = FakeMind([.text("press return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("submit")
        #expect(await eventually { log.question != nil })
        // The same page, read a little faster the second time.
        world.set { $0.focus.submits = "Pay now" }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1, "told: \(mind.text(1))")
    }

    /// Something typed, one more click, then the button that posts it.
    @Test(arguments: ["click 40,50 Add emoji", "press tab", "press cmd+b"]) func aReplyIsStillAskedAboutAfterAnotherStep(between: String) async {
        let world = FakeWorld(), log = Log()
        let x: @Sendable (String, [String]) -> Target = { role, names in Target(app: "Google Chrome", bundle: "com.google.Chrome", window: "Ada on X / X", role: role, names: names) }
        world.set {
            $0.focus = x("AXTextArea", ["Post text"])
            $0.target = x("AXButton", ["Add emoji"])
            $0.after = { step, world in
                world.repaint()
                if step != .type("Great work") { world.set { $0.target = x("AXButton", ["Reply"]) } }
            }
        }
        let mind = FakeMind([.text("type Great work\n\(between)\nclick 100,50 Reply\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write a reply but let me check it")
        #expect(await eventually { log.ended || log.question != nil })
        #expect(log.question != nil, "ran \(world.state.steps.count) steps without a question")
        await pilot.stop()
    }

    /// Filling in a table.
    @Test func typingIntoATableDoesNotWaitForEveryCell() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Google Chrome", bundle: "com.google.Chrome", window: "Expenses - Google Sheets", role: "AXGrid", names: ["Sheet1"]) }
        let mind = FakeMind([.text((1...6).map { "type \($0)\npress tab\n" }.joined())], [.answer("ok")])
        await pilot(mind, world, log).request("fill in")
        #expect(await eventually(8) { log.ended })
        let times = world.state.times
        #expect(times.last! - times.first! < 1, "\(times.last! - times.first!) s for 6 cells")
    }

    /// A look is not a sign that the last wait was too short.
    @Test func aCloserLookDoesNotMakeTheNextWaitLong() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 20,50 Disc\nwait 3\n")], [.text("look 10,10 100,50\n")], [.text("click 60,50 Disc\nwait 3\n")], [.answer("ok")])
        await pilot(mind, world, log).request("play")
        #expect(await eventually(8) { log.ended })
        let gap = hostTime() - (world.state.times.last ?? 0)
        #expect(gap < 1.5, "\(gap) s")
    }

    /// The model asked for ten seconds.
    @Test func aWaitThatWasCutShortIsTold() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 20,50 Export\nwait 10\n")], [.answer("ok")])
        let start = hostTime()
        await pilot(mind, world, log).request("export")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).lowercased().contains("wait"), "after \(hostTime() - start) s, told: \(mind.text(1))")
    }

    @Test func aDropOnAPlaceThatChangedIsHeldBack() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Finder", bundle: "com.apple.finder", role: "AXRow", names: ["a.pdf"]) }
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(120)), .text("drag 20,20 250,150\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("move it")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 200, y: 110, width: 100, height: 80), 0xFFFF_FFFF)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
    }

    private static func row(_ names: [String], y: Double = 80, role: String = "AXButton") -> Target {
        var row = Target(app: "Google Chrome", bundle: "com.google.Chrome", role: role, names: names)
        row.extent = CGRect(x: 20, y: y, width: 600, height: 40)
        return row
    }
    private static let white: UInt32 = 0xFFFF_FFFF

    /// A list turned around between the picture and the click. Where the click lands, both rows are blank.
    /// 640 points are 320 pixels here, so the row is 10 to 310 wide and 40 to 60 high in pixels.
    @Test(arguments: [(["Copy"], 44.0, false), (["Release notes"], 44, false), ([], 44, false), (["Release"], 44, true), (["Copy"], 120, true)])
    func aClickDoesNotLandOnTheRowThatTookThePlace(names: [String], painted: Double, clicks: Bool) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Self.row(names) }
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(120)), .text("click 200,50 Release\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("choose Release")
        #expect(await eventually { mind.requests.count == 1 })
        world.set { $0.frame = VolaireLiveTests.frame(number: 2, paint: [(CGRect(x: 14, y: painted, width: 40, height: 12), Self.white)]); $0.news = 2 }
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty == !clicks)
        #expect(mind.text(1).contains("the screen changed there") == !clicks, "\(mind.text(1))")
    }

    /// A see-through background drifts all the time, by very little.
    @Test func aFaintChangeHoldsNothingBack() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Self.row(["Copy"]) }
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(120)), .text("click 200,50 Release\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("choose Release")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 14, y: 44, width: 200, height: 12), 0xFF30_3030)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    /// The model may describe a control in its own words. A second try goes through, but only for the same control and the same words.
    @Test(arguments: [([80.0, 80], ["Blinking button", "Blinking button"], 1), ([80, 120], ["Release", "Release"], 0), ([80, 80], ["Other", "Release"], 0)])
    func onlyTheSameTryIsAllowedTheSecondTime(rows: [Double], labels: [String], clicks: Int) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Self.row(["btn-7"], y: rows[0]) }
        let lines = zip(rows, labels).map { [FakeMind.Part.pause(.milliseconds(120)), .text("click 200,\(Int($0 / 2) + 10) \($1)\n")] }
        let mind = FakeMind(lines[0], lines[1], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("press it")
        for turn in 0...1 {
            #expect(await eventually { mind.requests.count == turn + 1 })
            let paint = [(CGRect(x: 14, y: rows[turn] / 2 + 4, width: 40, height: 12), turn == 0 ? Self.white : 0xFFFF_0000)]
            world.set { $0.target = Self.row(["btn-7"], y: rows[turn]); $0.frame = VolaireLiveTests.frame(number: turn + 2, paint: paint); $0.news = turn + 2 }
        }
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == clicks)
    }

    /// The model marked the whole line as final.
    @Test func aFinalLineAsksBeforeItsFirstReturn() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Unknown Chat", bundle: "org.example.chat", role: "AXTextArea", names: ["Message"]) }
        let mind = FakeMind([.text("final type Hello\\nBye\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello and bye")
        #expect(await eventually { log.ended || log.question != nil })
        #expect(!world.state.steps.contains(.press(Chord("return"))), "\(world.state.steps) before “\(log.question ?? "")”")
        await pilot.stop()
    }

    /// The marker that LiveSession.submit sends, with the pilot busy at that moment.
    @Test func anOldAnswerCannotSlipInAfterTheMarkerOfNewWords() async {
        let world = FakeWorld(), order = OSAllocatedUnfairLock(initialState: [String]())
        let reached = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        let mind = FakeMind([.answer("First answer")], [.answer("Second answer")])
        let pilot = Pilot(model: "m", world: world, mind: mind.mind, trace: { kind, text in
            // Stretches the moment between the end of a reply and the report about it.
            if kind == "done", text == "First answer" { reached.signal(); goOn.wait() }
        }) { event in if case .finished(let text) = event { order.withLock { $0.append(text) } } }
        await pilot.request("first")
        await withCheckedContinuation { done in DispatchQueue.global().async { reached.wait(); done.resume() } }
        let submit = Task { await pilot.request("second") { order.withLock { $0.append("marker") } } }
        try? await Task.sleep(for: .milliseconds(100))
        goOn.signal()
        await submit.value
        #expect(await eventually { order.withLock { $0.contains("Second answer") } })
        #expect(order.withLock { $0 }.first != "marker", "\(order.withLock { $0 })")
    }

    /// Words written in one app say nothing about a button in another.
    @Test func whatWasWrittenElsewhereDoesNotCount() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.focus = Target(pid: 7, app: "Notes", bundle: "com.apple.Notes", role: "AXTextArea")
            $0.target = Target(pid: 8, app: "Google Chrome", bundle: "com.google.Chrome", window: "Song", role: "AXButton", names: ["Share"])
        }
        let mind = FakeMind([.text("type Groceries\nclick 50,50 Share\n")], [.answer("ok")])
        await pilot(mind, world, log).request("note and share")
        #expect(await eventually { log.ended })
        #expect(log.question == nil && world.state.steps.count == 2)
    }

    /// Ten refusals in a row end in a question, also when each reply starts with a note.
    @Test func notesDoNotHideThatNothingRuns() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Safari", role: "AXTextField", secure: true) }
        let sent = OSAllocatedUnfairLock(initialState: 0)
        let mind: Mind = { _ in
            let n = sent.withLock { $0 += 1; return $0 }
            return AsyncThrowingStream { sink in
                sink.yield(.call(id: "c\(n)")); sink.yield(.commands("note signing in\ntype x\n")); sink.yield(.finished(LiveUsage())); sink.finish()
            }
        }
        let pilot = Pilot(model: "m", world: world, mind: mind, report: log.add)
        await pilot.request("go")
        _ = await eventually(9) { log.ended || sent.withLock { $0 } > 14 }
        await pilot.stop()
        #expect(sent.withLock { $0 } <= 10, "\(sent.withLock { $0 }) requests")
    }
}

/// A screen whose news passes through the real comparison, as in `Feed`.
final class SeeingWorld: World, @unchecked Sendable {
    struct State {
        var frame = VolaireLiveTests.frame(width: 640, height: 384)
        var watch = Watch()
        var steps: [(step: Step, at: TimeInterval)] = []
        var log: [String] = []
    }
    let lock = OSAllocatedUnfairLock(uncheckedState: State())
    var state: State { lock.withLockUnchecked { $0 } }
    let after: @Sendable (Step, SeeingWorld) -> Void
    init(after: @escaping @Sendable (Step, SeeingWorld) -> Void) { self.after = after }

    func show(_ paint: [(CGRect, UInt32)], fill: UInt32 = 0xFF20_2020) {
        show(VolaireLiveTests.frame(width: 640, height: 384, fill: fill, paint: paint))
    }
    func show(_ next: Frame) {
        let time = hostTime()
        lock.withLockUnchecked { state in
            _ = state.watch.note(next.change(from: state.frame), columns: next.columns, scale: 1, at: time)
            state.frame = next
        }
    }
    func open() async throws {}
    func close() {}
    func scene() async throws -> Scene {
        Scene(shots: [.init(lens: Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 640, height: 384), picture: CGSize(width: 640, height: 384)), frame: state.frame)])
    }
    var changes: Int { state.watch.changes }
    var news: Int { lock.withLockUnchecked { $0.watch.rest(at: hostTime()); return $0.watch.news } }
    var newsShown: TimeInterval { state.watch.newsShown }
    var stirred: TimeInterval { state.watch.stirred }
    func changed(within seconds: TimeInterval) async {
        let before = news, end = hostTime() + seconds
        while news == before, hostTime() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
    }
    func front() async -> (pid: pid_t, text: String) { (1, "Slides — Deck") }
    var frontPID: pid_t { 1 }
    func hasWindow(_ pid: pid_t) -> Bool { true }
    let frontWindow: CGRect? = nil
    func reading() async throws -> Reading? { nil }
    func target(at point: CGPoint) async -> Target { Target(pid: 1, app: "Slides", bundle: "test.slides", role: "AXButton", names: ["Next"]) }
    func raise(at point: CGPoint) async -> Bool { false }
    func focus(submitting: Bool) async -> Target { Target(pid: 1, app: "Slides", bundle: "test.slides", role: "AXTextField") }
    func selection(at point: CGPoint) async -> Target? { Target() }
    func release() {}
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        lock.withLockUnchecked { $0.steps.append((step, hostTime())); $0.watch.expect() }
        after(step, self)
        return nil
    }
}

@Suite(.timeLimit(.minutes(1))) struct WaitingTests {
    /// A slide fades in over `frames` pictures, 33 ms apart, and ends as an area of `color`.
    private static func slide(_ world: SeeingWorld, color: UInt32, frames: Int = 8) {
        // Made ahead, so the fade takes its real 0.27 s.
        let pictures = (1...frames).map { frame(width: 640, height: 384, paint: [(CGRect(x: 0, y: 0, width: 512, height: 256), color &+ UInt32(frames - $0))]) }
        Task {
            let start = hostTime()
            for picture in pictures { world.show(picture); try? await Task.sleep(for: .milliseconds(33)) }
            world.lock.withLockUnchecked { $0.log.append(String(format: "%.2f", hostTime() - start)) }
        }
    }

    /// Five slides, one click per reply, as a model does that looks at each one. A reply takes one second.
    @Test func goingThroughSlidesIsNotTakenForAStuckButton() async {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let world = SeeingWorld { _, world in
            let n = count.withLock { $0 += 1; return $0 }
            Self.slide(world, color: 0xFF00_0000 &+ UInt32(n * 0x30_1050))
        }
        let next: [FakeMind.Part] = [.pause(.milliseconds(1000)), .text("click 600,300 Next\n")]
        let mind = FakeMind(next, next, next, next, next, [.answer("ok")]), log = Log()
        await Pilot(model: "m", world: world, mind: mind.mind, report: log.add).request("go through the slides")
        #expect(await eventually(20) { log.ended })
        let told = (1..<mind.requests.count).map { mind.text($0).split(separator: "\n").first.map(String.init) ?? "" }
        #expect(world.state.steps.count == 5, "\(world.state.steps.count) clicks, fades \(world.state.log), news \(world.news), changes \(world.changes), told \(told)")
    }

    /// The same with a wait after the click. The wait should end soon after the slide is there.
    @Test func aWaitSeesTheSecondSlide() async {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let world = SeeingWorld { _, world in
            let n = count.withLock { $0 += 1; return $0 }
            Self.slide(world, color: 0xFF00_0000 &+ UInt32(n * 0x30_1050))
        }
        let next: [FakeMind.Part] = [.pause(.milliseconds(1000)), .text("click 600,300 Next\nwait 4\n")]
        let mind = FakeMind(next, next, [.answer("ok")]), log = Log()
        await Pilot(model: "m", world: world, mind: mind.mind, report: log.add).request("two slides")
        #expect(await eventually(20) { mind.requests.count == 3 })
        let gap = hostTime() - (world.state.steps.last?.at ?? 0)
        // The whole wait would take four.
        #expect(gap < 3 && !mind.text(2).contains("nothing changed"), "\(gap) s, told: \(mind.text(2))")
        #expect(await eventually { log.ended })
    }

    /// Content that loads after an opening animation.
    @Test func contentAfterAnAnimationIsNews() {
        var ambience = Ambience(), last = frame(width: 640, height: 384), news: [Double] = []
        func show(_ paint: [(CGRect, UInt32)], _ time: Double) {
            let next = frame(width: 640, height: 384, paint: paint), change = next.change(from: last)
            if change.matters(scale: 1, besides: ambience.busy(in: change, columns: next.columns, at: time)) { news.append(time) }
            last = next
        }
        for step in 1...5 { show([(CGRect(x: 0, y: 0, width: 640, height: 384), 0xFF20_2020 + UInt32(step * 0x101010))], Double(step) * 0.033) }
        let after = news.count
        // Two seconds later the whole page appears.
        show([(CGRect(x: 0, y: 0, width: 640, height: 384), 0xFFFF_FFFF)], 2)
        #expect(news.count == after + 1, "news at \(news)")
    }

    /// A spinner turns into a tick of about the same size, after twelve turns a second for three seconds.
    @Test func theEndOfASpinnerEndsAWait() async {
        let world = SeeingWorld { _, _ in }
        let mind = FakeMind([.pause(.milliseconds(1000)), .text("wait 8\n")], [.answer("ok")]), log = Log()
        let spinner = Task {
            for step in 0..<50 {
                world.show([(CGRect(x: 300 + (step % 4) * 6, y: 200, width: 8, height: 20), 0xFFFF_FFFF)])
                try? await Task.sleep(for: .milliseconds(80))
            }
            world.show([(CGRect(x: 296, y: 196, width: 80, height: 28), 0xFF00_FF00)])
            return hostTime()
        }
        // The spinner has been turning for a while.
        try? await Task.sleep(for: .milliseconds(1200))
        await Pilot(model: "m", world: world, mind: mind.mind, report: log.add).request("tell me when it is finished")
        let ready = await spinner.value
        #expect(await eventually(15) { log.ended })
        #expect(hostTime() - ready < 2, "\(hostTime() - ready) s after the result, told: \(mind.requests.count > 1 ? mind.text(1) : "")")
    }
}
