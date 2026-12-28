import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive
@testable import VolaireTransport

/// Written by a reviewer who tried to stall the work, lose words or answers.
struct SteeringTests {
    /// Whoever asks the next question while the answer is being written, or looked up on the web, gets both.
    @Test(arguments: [false, true]) func aQuestionDoesNotCostTheAnswerBeforeIt(_ isLookedUp: Bool) async {
        let log = Log(), first: [FakeMind.Part] = isLookedUp ? [.search, .pause(.seconds(4.2)), .answer("It came out in 2007.")] : [.pause(.seconds(2.2)), .answer("It came out "), .pause(.seconds(2)), .answer("in 2007.")]
        let mind = FakeMind([first, [.answer("Steve Jobs did.")], [.answer("Steve Jobs did.")]])
        let pilot = Pilot(model: "test", world: FakeWorld(), mind: mind.mind, report: log.add)
        await pilot.request("when did the first one come out")
        #expect(await eventually { mind.requests.count == 1 })
        // It has taken a while already, so asking again would seem the better choice.
        try? await Task.sleep(for: .seconds(2.4))
        for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("And who presented it on stage?", isMeant: true), stage) }
        #expect(await eventually(8) { log.ended })
        #expect(log.finished == "It came out in 2007.\n\nSteve Jobs did.")
        #expect(mind.requests.count == 2)
    }

    /// The model has not begun to answer. What was asked must not come back with the next words, let alone by itself.
    @Test(arguments: [false, true]) func aStopBeforeTheFirstWordEndsItForGood(_ isSpoken: Bool) async {
        let log = Log(), mind = FakeMind([.pause(.seconds(3)), .answer("Too late.")], [.answer("It is ten.")], [.answer("Again.")])
        let pilot = Pilot(model: "test", world: FakeWorld(), mind: mind.mind, report: log.add)
        if isSpoken { for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("Rename the file", isMeant: true), stage) } } else { await pilot.request("rename the file") }
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(150))
        await pilot.stop()
        #expect(await eventually(1) { await !pilot.working })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(mind.requests.count == 1 && log.has(.stopped) && log.finished == nil)
        await pilot.request("what time is it")
        #expect(await eventually { log.finished == "It is ten." })
        #expect(mind.requests.count == 2 && mind.words(1).last == "what time is it")
    }

    /// What was asked for with it at the end is no longer of interest, but the answer is.
    @Test func anAnswerThatEndsWithAQuestionStays() async {
        let log = Log(), mind = FakeMind([.answer("It came "), .pause(.seconds(1)), .answer("out in 2007. Do you want the exact date?")], [.answer("Steve Jobs did.")])
        let pilot = Pilot(model: "test", world: FakeWorld(), mind: mind.mind, report: log.add)
        await pilot.request("when did the first one come out")
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(300))
        for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("And who presented it on stage?", isMeant: true), stage) }
        #expect(await eventually { log.ended })
        #expect(log.finished == "It came out in 2007.\n\nSteve Jobs did.")
    }

    /// The next words cannot wait for all of a long one. What was there to read is still there afterwards.
    @Test func aLongAnswerEndsButStays() async {
        let long: [FakeMind.Part] = (1...20).flatMap { [.answer("Sentence \($0). "), .pause(.milliseconds(500))] }
        let log = Log(), mind = FakeMind([long, [.answer("Steve Jobs did.")], [.answer("Steve Jobs did.")]])
        let pilot = Pilot(model: "test", world: FakeWorld(), mind: mind.mind, report: log.add)
        await pilot.request("summarize this page")
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(300))
        for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("And who presented it on stage?", isMeant: true), stage) }
        #expect(await eventually(9) { log.ended })
        #expect(log.finished?.hasPrefix("Sentence 1. Sentence 2.") == true && log.finished?.hasSuffix(" …\n\nSteve Jobs did.") == true, "\(log.finished ?? "nothing")")
    }

    /// Only the search itself is worth waiting for. The work after it takes another direction at once.
    @Test func workAfterASearchTurnsAtOnce() async {
        let steps: [FakeMind.Part] = (1...12).flatMap { [.text("type old\($0)\n"), .pause(.milliseconds(400))] }
        let world = FakeWorld(), log = Log(), mind = FakeMind([[.search, .pause(.milliseconds(200))] + steps, [.answer("Done.")], [.answer("Done.")]])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("look up the capitals and write them down")
        #expect(await eventually { world.state.steps.count >= 2 })
        for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("Write them in German please", isMeant: true), stage) }
        #expect(await eventually(2) { mind.requests.count == 2 })
        await pilot.stop()
    }

    /// An addition had put the request back, to be asked again with it. Then the app hangs, and they stop.
    @Test func whatWasAskedTwiceStopsAllTheSame() async {
        let world = SlowWorld(), log = Log()
        world.hangs = true
        let mind = FakeMind([[.answer("Hello.")], [.pause(.seconds(5)), .answer("late")], [.pause(.milliseconds(100)), .text("click 100,50 Open\n"), .pause(.seconds(3))], [.text("click 100,50 Again\n")], [.answer("x")]])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("hello")
        #expect(await eventually { log.finished == "Hello." })
        #expect(await eventually { await !pilot.working })
        await pilot.request("rename the old draft")
        #expect(await eventually { mind.requests.count == 2 })
        try? await Task.sleep(for: .milliseconds(300))
        await pilot.hear(Spoken("Use the one in the second row instead", isMeant: true), .paused)
        #expect(await eventually(6) { mind.requests.count == 3 })
        #expect(await eventually(3) { world.isAsked })
        await pilot.hear(Spoken("Use the one in the second row instead no wait", isMeant: true), .paused)
        try? await Task.sleep(for: .milliseconds(100))
        await pilot.stop()
        try? await Task.sleep(for: .seconds(1.2))
        #expect(mind.requests.count == 3 && world.inner.state.steps.isEmpty && log.has(.stopped))
        await pilot.stop()
    }

    /// “Check the latest notebook … open that and …”: the click on it need not wait for the end, but nothing else goes ahead.
    @Test(arguments: [("click 100,50 Buses", "check the latest notebook", true), ("press delete", "check the latest notebook", false), ("click 100,50 Buses", "delete the latest notebook", false)])
    func aClickOnWhatTheyLookedForGoesAhead(_ line: String, _ told: String, _ runs: Bool) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Google Chrome", bundle: "com.google.Chrome", role: "AXGroup", names: ["Buses"]) }
        let mind = FakeMind([.pause(.milliseconds(500)), .text(line + "\n"), .pause(.seconds(3))], [.pause(.seconds(3))], [.pause(.seconds(3))])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.hear(Spoken(told, isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken(told + " open that and just tell", isMeant: true), .speaking)
        try? await Task.sleep(for: .seconds(1))
        #expect(world.state.steps.isEmpty != runs)
        await pilot.stop()
    }

    /// One that is wrong is not worth waiting for.
    @Test func aCorrectionEndsTheAnswer() async {
        let log = Log(), mind = FakeMind([.answer("It came out "), .pause(.seconds(3)), .answer("in 2007.")], [.answer("In 2010.")])
        let pilot = Pilot(model: "test", world: FakeWorld(), mind: mind.mind, report: log.add)
        await pilot.request("when did the first one come out")
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(200))
        await pilot.hear(Spoken("No, I mean the first iPad.", isMeant: true), .ended)
        #expect(await eventually(1.5) { mind.requests.count == 2 })
        #expect(await eventually { log.ended })
        #expect(log.finished == "In 2010.")
    }

    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot { Pilot(model: "test", world: world, mind: mind.mind, report: log.add) }
    private func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// words are paused, then the user goes on before the next request leaves.
    @Test func wordsBeforeAPauseReachTheNextRequestWhileAStepRuns() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.delay = .milliseconds(500) }
        let mind = FakeMind([.text("click 100,50 Open\ntype wrong\n"), .pause(.seconds(3))], [.text("type right\n")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.request("write wrong")
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.2)
        await p.hear(Spoken("Make that right", isMeant: true), .paused)
        await pause(0.1)
        await p.hear(Spoken("Make that right because it is", isMeant: true), .speaking)
        #expect(await eventually(3) { mind.requests.count >= 2 })
        await pause(1.2)
        #expect(mind.words(1).joined().contains("Make that right"))
        #expect(!world.state.steps.contains(.type("wrong")) && world.state.steps.contains(.type("right")))
        await p.stop()
    }
    @Test func wordsBeforeAPauseReachTheNextRequestAfterACut() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.seconds(1)), .text("type wrong\n")], [.pause(.milliseconds(300)), .text("type right\n")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.request("write wrong")
        #expect(await eventually { mind.requests.count == 1 })
        await p.hear(Spoken("Make that right", isMeant: true), .paused)
        await p.hear(Spoken("Make that right because it is", isMeant: true), .speaking)
        #expect(await eventually(3) { mind.requests.count >= 2 })
        await pause(1)
        #expect(mind.words(1).joined().contains("Make that right"))
        #expect(!world.state.steps.contains(.type("wrong")) && world.state.steps.contains(.type("right")))
        await p.stop()
    }

    /// first sentence, a pause, the model answers in words, the user goes on for long.
    @Test(arguments: [true, false]) func itGoesOnAfterAnAnswerInWords(_ inWords: Bool) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("open Notes\n")], inWords ? [.answer("Notes is open.")] : [.text("done Notes is open.\n")], [.text("scroll 100,50 down 100\n")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.hear(Spoken("okay open Notes", isMeant: true), .speaking)
        #expect(await eventually { world.state.steps.count == 1 })
        await p.hear(Spoken("Okay open Notes", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pause(0.3)
        var words = "Okay open Notes"
        for more in ["and look into my", "projects or whatever they are", "called and find the latest", "one that I worked on"] {
            words += " " + more
            await p.hear(Spoken(words, isMeant: true), .speaking)
            await pause(0.8)
        }
        #expect(mind.requests.count >= 3)
        await p.stop()
    }

    /// a remark before the call.
    @Test(arguments: [true, false]) func aRemarkDoesNotHoldTheWork(_ remark: Bool) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\nwait 20\n")], (remark ? [.note("Changing it.")] : []) + [.text("type right\n")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.request("write wrong")
        #expect(await eventually { world.state.steps.count == 1 })
        await pause(0.3)
        await p.hear(Spoken("Make that right", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await p.hear(Spoken("Make that right because I", isMeant: true), .speaking)
        await pause(1.5)
        #expect(world.state.steps.contains(.type("right")))
        await p.stop()
    }

    /// talk with a pause every `gap` seconds, and a model that needs one second to its first line.
    @Test(arguments: [0.8, 1.5, 2.5]) func manyPausesDoNotStopTheWork(_ gap: Double) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind(Array(repeating: [.pause(.seconds(1)), .text("press tab\n")], count: 60))
        let p = pilot(mind, world, log)
        await p.request("go through all fields")
        #expect(await eventually { world.state.steps.count == 1 })
        var words = "", n = 0
        let end = hostTime() + 6
        while hostTime() < end {
            n += 1
            words += (n > 1 ? " " : "") + "because thing\(n) looks better"
            await p.hear(Spoken(words, isMeant: true), .paused)
            await pause(gap)
        }
        #expect(world.state.steps.count > 2)
        await p.stop()
    }

    /// an addition arrives while the answer to a question is written.
    @Test func anAnswerIsNotLostToAnAddition() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(400)), .answer("Everest is 8,849 m high.")], [.answer("K2 is 8,611 m high.")])
        let p = pilot(mind, world, log)
        await p.request("How high is Everest?")
        #expect(await eventually { mind.requests.count == 1 })
        await p.hear(Spoken("And also K2", isMeant: true), .paused)
        await p.hear(Spoken("And also K2", isMeant: true), .ended)
        #expect(await eventually { log.ended })
        #expect(log.finished?.contains("8,849") == true)
    }

    /// the first words were carried out, the rest ends while the opened page loads.
    @Test func theRestOfASentenceIsMarkedAsTheRest() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.title = "New Tab" }
        let mind = FakeMind([.text("open gemini.google.com\n")], [.answer("Done.")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.hear(Spoken("Pull up Gemini", isMeant: true), .paused)
        #expect(await eventually { world.state.steps.count == 1 })
        await p.hear(Spoken("Pull up Gemini and look into my projects", isMeant: true), .speaking)
        await pause(0.3)
        await p.hear(Spoken("Pull up Gemini and look into my projects", isMeant: true), .paused)
        await pause(0.8)
        await p.hear(Spoken("Pull up Gemini and look into my projects", isMeant: true), .ended)
        #expect(await eventually(6) { log.ended })
        #expect(mind.words(1).joined().contains("now in full"))
    }

    /// the last answer arrives in the middle of a sentence.
    @Test func theEndWaitsForTheSentence() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(300)), .answer("All done.")])
        let p = pilot(mind, world, log)
        await p.request("do it")
        #expect(await eventually { mind.requests.count == 1 })
        await p.listen(true, to: "now look at the")
        await pause(0.8)
        #expect(!log.ended)
    }

    /// “no” somewhere in a sentence, while a long text is typed.
    @Test(arguments: ["there is no rush by the way", "there is time by the way"]) func aHarmlessNoCutsNothing(_ words: String) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.delay = .milliseconds(120) }
        let mind = FakeMind([.text("type one\\ntwo\\nthree\\nfour\\nfive\n")], [.answer("Done.")])
        let p = pilot(mind, world, log)
        await p.request("write a list")
        #expect(await eventually { world.state.steps.count == 2 })
        await p.listen(true, to: words)
        await pause(0.3)
        await p.hear(Spoken(words, isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        #expect(world.state.steps.filter { if case .type = $0 { true } else { false } }.count == 5)
        await p.stop()
    }
}
