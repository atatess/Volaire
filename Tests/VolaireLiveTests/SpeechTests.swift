import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive
@testable import VolaireTransport

/// Words that arrive while the user is still speaking.
struct SpeechTests {
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot {
        Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
    }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: What may run early

    @Test func onlyOpeningAnAppOrAFrontPageMayRunEarly() throws {
        for line in ["open Spotify", "open Google Chrome", "open obilet.com", "open https://mail.google.com/", "wait 1"] {
            #expect(Speech.mayRun(try Step.read(line).step, .speaking), "\(line)")
        }
        for line in ["look", "read"] {
            #expect(!Speech.mayRun(try Step.read(line).step, .speaking), "\(line)")
            #expect(Speech.mayRun(try Step.read(line).step, .paused), "\(line)")
        }
        for line in ["open ~/Downloads", "open ~/Downloads/sales.csv in Numbers", "open sales.csv", "open obilet.com in Safari", "open obilet.com/seferler", "open https://a.com/?q=1",
                     "open https://a.com/#x", "open https://me@a.com", "open http://a.com:8080", "open mailto:a@b.com", "open /Applications/Notes.app",
                     "click 10,10 Open", "double 10,10 a", "type hello", "press return", "press cmd+q", "menu File > Close", "scroll 10,10 down 100", "drag 1,1 2,2",
                     "hover 1,1", "note x", "say x", "done x", "final open Spotify"] {
            #expect(!Speech.mayRun(try Step.read(line).step, .paused) || line.hasPrefix("final"), "\(line)")
        }
    }

    @Test func anAppOpensWhileTheUserIsStillSpeaking() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("open Spotify")], [.text("click 100,50 Search\n")], [.answer("Found them.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open"), .speaking)
        await pause(0.1)
        #expect(mind.requests.isEmpty)
        await pilot.hear(Spoken("open Spotify and"), .speaking)
        #expect(await eventually { world.state.steps == [.open("Spotify")] })
        #expect(mind.words(0) == [Prompt.unfinished("open Spotify and")])
        await pilot.hear(Spoken("open Spotify and find Duman"), .speaking)
        await pause(0.5)
        // Three more words are not worth another guess.
        #expect(mind.requests.count == 1)
        await pilot.hear(Spoken("Open Spotify and find Duman.", other: "Open Spotify and find the man."), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        #expect(mind.words(1) == ["Spoken, now in full: “Open Spotify and find Duman.” Also heard as: “Open Spotify and find the man.”"])
        #expect(mind.requests[1].chain == mind.requests[0].chain)
        await pause(0.4)
        #expect(world.state.steps == [.open("Spotify")])
        #expect(!log.ended)
        await pilot.hear(Spoken("Open Spotify and find Duman."), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
        #expect(log.finished == "Found them.")
        #expect(mind.requests.count == 3)
    }

    @Test func aPlaceNamedLaterOpensWhileTheUserIsStillSpeaking() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.text("open obilet.com")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("find a bus"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        for words in ["find a bus from Istanbul to Ankara", "find a bus from Istanbul to Ankara on obilet.com", "find a bus from Istanbul to Ankara on obilet.com and"] {
            await pilot.hear(Spoken(words), .speaking)
            await pause(0.15)
            // The name itself can still change.
            #expect(mind.requests.count == 1, "\(words)")
        }
        await pilot.hear(Spoken("find a bus from Istanbul to Ankara on obilet.com and stop"), .speaking)
        #expect(await eventually { world.state.steps == [.open("obilet.com")] })
        #expect(mind.requests.count == 2)
        await pilot.stop()
    }

    @Test func aPlaceNamedAtTheVeryEndCostsNoExtraRequest() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("find a bus"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.2)
        await pilot.hear(Spoken("find a bus on obilet.com for tomorrow evening"), .speaking)
        await pause(0.15)
        await pilot.hear(Spoken("Find a bus on obilet.com for tomorrow evening."), .paused)
        await pilot.hear(Spoken("Find a bus on obilet.com for tomorrow evening."), .ended)
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 2)
    }

    @Test func placesAreKnownByName() {
        for (text, places) in ["open the Calculator and add": ["calculator"], "a list of notes in Notes please": ["notes"], "look it up on YouTube.": ["youtube"],
                               "on obilet.com, stop": ["obilet.com"], "the numbers in sales.csv": [], "find the cheapest bus": [], "": []] as [String: Set<String>] {
            #expect(Speech.places(in: text) == places, "\(text)")
        }
    }

    @Test func anEarlyReplyMayStillOpenWhatItNamesAfterTheEnd() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(400)), .text("open Spotify\nclick 100,50 Play")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Spotify now"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("Open Spotify now, please."), .paused)
        #expect(await eventually { world.state.steps == [.open("Spotify")] })
        await pilot.hear(Spoken("Open Spotify now, please."), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.open("Spotify")])
        // The conversation goes on, so the next answer comes sooner.
        #expect(mind.requests.count == 2 && mind.requests[1].chain == mind.requests[0].chain)
    }

    @Test func anEarlyReplyThatTakesTooLongIsNotWaitedFor() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.seconds(4)), .text("open Spotify")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Spotify now"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("Open Spotify now, please."), .paused)
        await pilot.hear(Spoken("Open Spotify now, please."), .ended)
        #expect(await eventually(2) { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.words(1) == ["Spoken: “Open Spotify now, please.”"] && mind.requests[1].history.isEmpty)
    }

    @Test func nothingElseRunsOnHalfASentenceWhateverTheModelWrites() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.note("Sure."), .text("click 100,50 Delete\nopen Spotify\nsay hello\ndone It is done")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("delete the files that"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.4)
        #expect(world.state.steps.isEmpty)
        #expect(!log.ended && !log.events.contains { if case .said = $0 { true } else { false } })
        await pilot.hear(Spoken("Delete the files that I name later."), .ended)
        #expect(await eventually { log.ended })
        // What the first reply wanted is gone for good.
        #expect(world.state.steps.isEmpty)
        #expect(mind.words(1) == ["Spoken: “Delete the files that I name later.”"])
        #expect(mind.text(1).contains("the user was still speaking"))
    }

    // MARK: Pauses

    @Test func theFirstPauseStartsTheWorkAndTheEndLetsItAct() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\ntype hello\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Write hello."), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.4)
        #expect(world.state.steps.isEmpty)
        await pilot.hear(Spoken("Write hello."), .ended)
        #expect(await eventually(0.6) { world.state.steps.count == 2 })
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 2)
        #expect(mind.words(0) == ["Spoken: “Write hello.”"] && mind.words(1).isEmpty)
        #expect(mind.requests[1].chain == mind.requests[0].chain)
    }

    @Test func moreWordsReplaceWhatWasHeardBefore() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(3))], [.text("click 200,50 Open\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Click the first one"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.2)
        await pilot.hear(Spoken("Click the first one no the second one"), .speaking)
        await pause(0.2)
        #expect(mind.requests.count == 1)
        await pilot.hear(Spoken("Click the first one, no, the second one"), .paused)
        await pilot.hear(Spoken("Click the first one, no, the second one"), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.points.first == [CGPoint(x: 400, y: 100)])
        #expect(world.state.steps.count == 1)
        // The cut reply never happened: its words, its picture and its place in the conversation are all given back.
        #expect(mind.words(1) == ["Spoken: “Click the first one, no, the second one”"])
        #expect(mind.requests[1].history.isEmpty && mind.pictures(1) == 1)
        #expect(mind.requests[1].chain != mind.requests[0].chain)
    }

    @Test func whatWasOpenedForTheFirstWordsIsNotForgotten() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("open Notes\nclick 100,50 New\n"), .pause(.seconds(3))], [.text("type milk\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Notes"), .paused)
        #expect(await eventually { world.state.steps == [.open("Notes")] })
        await pause(0.3)
        await pilot.hear(Spoken("Open Notes and write milk."), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("Open Notes and write milk."), .ended)
        #expect(await eventually { log.ended })
        // The click belonged to the shorter request.
        #expect(world.state.steps == [.open("Notes"), .type("milk")])
        #expect(mind.requests[1].history.contains { if case .call = $0 { true } else { false } })
        #expect(mind.words(1) == ["Spoken, now in full: “Open Notes and write milk.”"])
    }

    @Test func aQuestionAboutHalfASentenceIsNotAsked() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.answer("What should I find?")], [.answer("Found it.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Find the"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.4)
        #expect(!log.ended)
        await pilot.hear(Spoken("Find the invoice."), .ended)
        #expect(await eventually { log.ended })
        #expect(log.finished == "Found it.")
    }

    @Test func aStepThatNeedsAYesAsksOnlyAfterTheEnd() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let mind = FakeMind([.text("click 100,50 Send\n")], [.answer("Sent.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Send it."), .paused)
        await pause(0.4)
        #expect(log.question == nil)
        await pilot.hear(Spoken("Send it."), .ended)
        #expect(await eventually { log.question != nil })
        #expect(world.state.steps.isEmpty)
        await pilot.stop()
    }

    @Test func aRequestIsNotLostWhenAnotherOneFollowsAtOnce() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.answer("Hello.")], [.pause(.milliseconds(300)), .text("click 100,50 Open\n"), .pause(.seconds(3))], [.answer("Both.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("hello")
        #expect(await eventually { log.ended })
        await pilot.hear(Spoken("Open the first one"), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("Open the first one"), .ended)
        // Before anything has run, the next sentence comes.
        await pilot.listen(true)
        await pause(0.5)
        await pilot.hear(Spoken("And the second one"), .paused)
        #expect(await eventually { mind.requests.count == 3 })
        await pilot.hear(Spoken("And the second one"), .ended)
        #expect(await eventually { log.finished == "Both." })
        let all = mind.requests[2].history + mind.requests[2].fresh
        #expect(all.contains(.user([.text("Spoken: “Open the first one”")])) && all.contains(.user([.text("Spoken: “And the second one”")])))
    }

    @Test func wordsThatWereTakenBackAreForgotten() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.seconds(3)), .text("click 100,50 Open\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Click the first one"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.request("write typed")
        #expect(await eventually { log.ended })
        #expect(mind.requests[1].history.isEmpty && mind.words(1) == ["write typed"])
    }

    @Test func aLateSecondHearingStillReachesTheModel() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open cities do CSV"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("Open cities do CSV", other: "Open cities.csv"), .ended)
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains("also heard as: “Open cities.csv”"))
    }

    @Test func lookingWaitsWhenTheUserGoesOnSpeaking() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(300)), .text("look\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("What is this"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("What is this no wait"), .speaking)
        await pause(0.7)
        #expect(mind.requests.count == 1)
        await pilot.stop()
    }

    @Test func anAppThatSomebodyMadeDoesNotStartEarly() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.application = URL(fileURLWithPath: "/Users/someone/Applications/Clean Up.app") }
        let mind = FakeMind([.text("open Clean Up\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Clean Up"), .paused)
        await pause(0.4)
        #expect(world.state.steps.isEmpty)
        await pilot.hear(Spoken("Open Clean Up"), .ended)
        #expect(await eventually { world.state.steps == [.open("Clean Up")] })
        await pilot.stop()
    }

    @Test func spokenWordsAfterAQuestionSpareNoQuestion() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "System Settings", bundle: "com.apple.systempreferences", window: "Displays", role: "AXSwitch", names: ["Night Shift"]) }
        let mind = FakeMind([.text("click 100,50 Night Shift\n")], [.text("click 100,50 Night Shift\n")])
        let pilot = pilot(mind, world, log)
        await pilot.request("have a look at my displays")
        #expect(await eventually { log.question != nil })
        let first = log.questions.last?.id
        await pilot.hear(Spoken("Yes, turn Night Shift off"), .paused)
        await pilot.hear(Spoken("Yes, turn Night Shift off"), .ended)
        #expect(await eventually { log.questions.count == 2 && log.questions.last?.id != first })
        #expect(world.state.steps.isEmpty)
        await pilot.stop()
    }

    @Test func aSpokenYesToAQuestionOfTheModelSparesNoQuestion() async {
        for answer in ["Yes, turn Night Shift off", "Turn Night Shift off, please"] {
            let world = FakeWorld(), log = Log()
            world.set { $0.target = Target(app: "System Settings", bundle: "com.apple.systempreferences", window: "Displays", role: "AXSwitch", names: ["Night Shift"]) }
            let mind = FakeMind([.text("ask Should I turn Night Shift off?\n")], [.text("wait 5\n")], [.text("click 100,50 Night Shift\n")])
            let pilot = pilot(mind, world, log)
            await pilot.request("have a look at my displays")
            #expect(await eventually { log.ended })
            // A sound that begins like words and comes to nothing changes nothing about that.
            await pilot.hear(Spoken("Well I think that"), .paused)
            #expect(await eventually { mind.requests.count == 2 })
            await pilot.unhear()
            #expect(await eventually { await !pilot.working })
            await pilot.hear(Spoken(answer), .paused)
            await pilot.hear(Spoken(answer), .ended)
            #expect(await eventually { log.question != nil }, "\(answer)")
            #expect(world.state.steps.isEmpty)
            await pilot.stop()
        }
    }

    /// Git runs what a repository tells it to, so even a look there takes the user's own word for it. Spoken words that sound like an answer are none.
    @Test func aSpokenRequestSparesTheQuestionButAYesNever() async {
        for (words, asks) in [("What has changed in the repo", false), ("Okay, look into the repo", true), ("Go ahead and look into the repo", true)] {
            let world = FakeWorld(), log = Log()
            world.set { $0.focus = Target(pid: 100, app: "Terminal", bundle: "com.apple.Terminal", window: "web", role: "AXTextArea", names: ["shell"], text: "ata@mac web % git status") }
            let pilot = pilot(FakeMind([.text("type git status\npress return\n")]), world, log)
            await pilot.hear(Spoken(words), .ended)
            #expect(await eventually { asks ? log.question != nil : world.state.steps.count == 2 }, "\(words)")
            #expect((log.question != nil) == asks, "\(log.question ?? "")")
            await pilot.stop()
        }
    }

    @Test(arguments: [["And the second one"], ["And the second", "And the second one"], []]) func anOlderReplyThatEndsLateKeepsItsRequest(_ pauses: [String]) async {
        let world = FakeWorld(), log = Log()
        // Another app takes its time to say what has the keyboard, and nothing can cut that short.
        world.set { $0.whenAsked = { world in world.set { $0.searches.append("asked") }; Thread.sleep(forTimeInterval: 0.4) } }
        let mind = FakeMind([.answer("Hello.")], [.text("type abc\n"), .pause(.seconds(3))], [.answer("Both.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("hello")
        #expect(await eventually { log.ended })
        await pilot.hear(Spoken("Open the first one"), .paused)
        await pilot.hear(Spoken("Open the first one"), .ended)
        #expect(await eventually { world.state.searches.contains("asked") })
        for words in pauses { await pilot.hear(Spoken(words), .paused) }
        if pauses.isEmpty {
            await pilot.hear(Spoken("He said that he"), .paused)
            await pilot.unhear()
        } else { await pilot.hear(Spoken("And the second one"), .ended) }
        #expect(await eventually { log.finished == "Both." })
        let all = mind.requests[2].history + mind.requests[2].fresh
        #expect(all.contains(.user([.text("Spoken: “Open the first one”")])) && all.contains(.user([.text("Spoken: “And the second one”")])) == !pauses.isEmpty)
    }

    // MARK: The picture

    /// A large screen that nobody touches, with something small that moves on it, such as a clock.
    private func show(_ world: FakeWorld, _ paint: [(CGRect, UInt32)]) {
        world.set {
            $0.news += 1
            $0.frame = frame(width: 1280, height: 800, number: $0.news, paint: paint)
            $0.newsShown = hostTime()
            $0.after = nil
        }
    }

    @Test func theRestOfASentenceBringsOnlyWhatHasChanged() async {
        let world = FakeWorld(), log = Log(), small = CGRect(x: 600, y: 400, width: 20, height: 20)
        show(world, [])
        let mind = FakeMind([.text("wait 1\n")], [.pause(.seconds(3))], [.text("wait 1\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Notes and"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.1)
        show(world, [(small, 0xFFFF_FFFF)])
        await pilot.hear(Spoken("Open Notes and write hello"), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        // The clock at 552,352 with its surroundings, in pixels of a picture that is a quarter as wide.
        #expect(mind.pictures(1) == 1 && mind.text(1).contains("Changed since the last picture, at 138,88 29,29."), "\(mind.text(1))")
        // That one is cut before it did anything, so the next is about the same picture.
        show(world, [(small, 0xFFFF_FFFF), (CGRect(x: 100, y: 100, width: 20, height: 20), 0xFFFF_FFFF)])
        await pilot.hear(Spoken("Open Notes and write hello there"), .ended)
        #expect(await eventually { mind.requests.count == 3 })
        #expect(mind.pictures(2) == 2 && !mind.text(2).contains("Picture "), "\(mind.text(2))")
        #expect(mind.requests[2].history.flatMap(\.parts).filter { if case .jpeg = $0 { true } else { false } }.count == 1)
        // From then on, every look is a whole one.
        show(world, [(small, 0xFFFF_FFFF)])
        #expect(await eventually { mind.requests.count == 4 })
        #expect(mind.pictures(3) == 1 && mind.text(3).contains("Picture 320x200:"), "\(mind.text(3))")
        // The older pictures are left out as soon as there is a newer whole one.
        #expect(await eventually { log.ended })
        await pilot.request("and now?")
        #expect(await eventually { mind.requests.count == 5 })
        let pictures = mind.requests[4].history.filter { item in item.parts.contains { if case .jpeg = $0 { true } else { false } } }
        #expect(pictures.count == 1)
    }

    @Test func aWholePictureComesWhereverItIsNeeded() async {
        // Nothing moved, a lot has changed, and something was opened meanwhile.
        for (paint, reply, pictures) in [([], "wait 1", 0), ([(CGRect(x: 0, y: 100, width: 900, height: 500), 0xFFFF_FFFF)], "wait 1", 1), ([(CGRect(x: 600, y: 400, width: 20, height: 20), 0xFFFF_FFFF)], "open Notes", 1)] as [([(CGRect, UInt32)], String, Int)] {
            let world = FakeWorld(), log = Log()
            show(world, [])
            let mind = FakeMind([.text(reply + "\n")], [.answer("Done.")])
            let pilot = pilot(mind, world, log)
            await pilot.hear(Spoken("Open Notes and"), .speaking)
            #expect(await eventually { mind.requests.count == 1 })
            await pause(0.15)
            show(world, paint)
            await pilot.hear(Spoken("Open Notes and write hello"), .paused)
            await pilot.hear(Spoken("Open Notes and write hello"), .ended)
            #expect(await eventually { log.ended })
            #expect(mind.pictures(1) == pictures && mind.text(1).contains(pictures == 0 ? "The screen looks the same as before." : "Picture 320x200:"), "\(reply) \(mind.text(1))")
        }
    }

    @Test func aClickInTheMiddleOfASentenceIsNotOverlooked() async {
        let world = FakeWorld(), log = Log(), mind = FakeMind([.text("wait 1\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Notes and"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.15)
        await pilot.took(.click)
        await pilot.hear(Spoken("Open Notes and write hello here"), .paused)
        await pause(0.3)
        #expect(mind.requests.count == 1)
        #expect(await eventually { mind.requests.count == 2 })
        #expect(mind.text(1).contains("The user stepped in"))
        await pilot.hear(Spoken("Open Notes and write hello here"), .ended)
        #expect(await eventually { log.ended })
    }

    // MARK: While it works

    @Test func aSoundHoldsTheWorkAndLosesNothing() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type hello\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.listen(true)
        await pause(0.7)
        #expect(world.state.steps.count == 1)
        await pilot.listen(false)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
        #expect(mind.requests.count == 2)
    }

    @Test func aSpokenCorrectionReplacesTheRestOfTheReply() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type wrong\n")], [.text("type right\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write wrong")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.listen(true)
        await pilot.hear(Spoken("no write"), .speaking)
        await pause(0.5)
        await pilot.hear(Spoken("No, write right."), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("No, write right."), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.map(\.acts) == [true, true])
        #expect(world.state.steps.last == .type("right"))
        #expect(mind.words(1) == ["Spoken: “No, write right.”"])
        #expect(mind.text(1).contains("Cut short after 1 lines"))
    }

    @Test func aStopWhileSpeakingEndsEverything() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Click the first one"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.stop()
        #expect(await eventually { log.has(.stopped) })
        await pause(0.2)
        #expect(world.state.steps.isEmpty)
        #expect(await !pilot.working)
    }

    @Test func wordsThatWereNotForItEndAGuess() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.text("type typed\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("so I told her"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.unhear()
        #expect(await eventually { await !pilot.working })
        #expect(world.state.steps.isEmpty)
        await pilot.request("write typed")
        #expect(await eventually { log.finished == "Done." })
        #expect(world.state.steps == [.type("typed")])
    }

    /// The model has read them, so silence about it would leave them standing as the newest request.
    @Test func wordsThatWereTakenBackDoNotCountAnyMore() async {
        for (reply, stays) in [("read\n", true), ("", false)] {
            let world = FakeWorld(), log = Log()
            let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type a\n")],
                                [.text(reply), .pause(.seconds(3)), .text("press cmd+a\n")], [.answer("Done.")])
            let pilot = pilot(mind, world, log)
            await pilot.request("write hello")
            #expect(await eventually { world.state.steps.count == 1 })
            await pilot.hear(Spoken("Move everything in Downloads to Documents"), .paused)
            #expect(await eventually { mind.requests.count == 2 })
            await pause(1)
            await pilot.unhear()
            #expect(await eventually { log.ended })
            #expect(mind.requests.count == 3 && world.state.steps.count == 1)
            #expect(mind.words(2).isEmpty)
            #expect(mind.text(2).contains("“Move everything in Downloads to Documents” was only overheard, so leave it and go on") == stays, "\(reply)")
            // Without a trace of it in the conversation, there is nothing to take back.
            #expect("\(mind.requests[2].history)".contains("Move everything") == stays, "\(reply)")
        }
    }

    @Test func wordsThatWereTakenBackBetweenTwoRepliesDoNotCountEither() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.text("type typed\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Move everything in Downloads"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.3)
        await pilot.request("write typed")
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.type("typed")])
        #expect(mind.words(1) == ["write typed"])
        // There is no other work it could go on with.
        #expect(mind.text(1).contains("“Move everything in Downloads” was only overheard, so leave it.\n"))
        #expect(!mind.text(2).contains("overheard"))
    }

    /// Someone switches the microphone off, finds the words in the field and presses Return.
    @Test func wordsThatAreSentAgainCountAgain() async {
        for isSpoken in [false, true] {
            let world = FakeWorld(), log = Log()
            let mind = FakeMind([.answer("Paris.")], [.answer("Paris it is.")])
            let pilot = pilot(mind, world, log)
            await pilot.hear(Spoken("What is the capital of France?"), .paused)
            #expect(await eventually { mind.requests.count == 1 })
            await pause(0.2)
            await pilot.unhear()
            #expect(await eventually { await !pilot.working })
            if isSpoken { await pilot.hear(Spoken("What is the capital of France"), .ended) } else { await pilot.request("What is the capital of France, please?") }
            #expect(await eventually { log.finished == "Paris it is." })
            #expect(!mind.text(1).contains("overheard") && mind.words(1).count == 1, "\(isSpoken)")
        }
    }

    @Test func wordsAfterAStopCanBeTakenBackWhileTheLastStepStillRuns() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.after = { _, world in usleep(300_000); world.repaint() } }
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(3))], [.text("look\n"), .pause(.seconds(3))])
        let pilot = pilot(mind, world, log)
        await pilot.request("open it")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.stop()
        await pilot.hear(Spoken("Move everything in Downloads"), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.unhear()
        #expect(await eventually { await !pilot.working })
        await pause(0.2)
        #expect(mind.requests.count == 2 && log.has(.withdrawn))
    }

    @Test func aTypedRequestReplacesUnfinishedWords() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(2))], [.text("type typed\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Click the first one"), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.request("write typed")
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.type("typed")])
    }

    @Test func theEndCanComeWithoutAPause() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.text("click 100,50 Open\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("click the first"), .speaking)
        await pilot.hear(Spoken("Click the first one."), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    @Test func aClickOfTheUserDoesNotLoseTheirWords() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(3))], [.text("click 100,50 Open\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("hello")
        _ = await eventually { mind.requests.count == 1 }
        await pilot.hear(Spoken("Click the first one"), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("Click the first one"), .ended)
        await pilot.took(.click)
        #expect(await eventually { mind.requests.count >= 3 })
        let all = mind.requests[2].history + mind.requests[2].fresh
        #expect(all.contains { $0 == .user([.text("Spoken: “Click the first one”")]) })
        await pilot.stop()
    }
}
