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

    @Test func onlyWhatChangesNothingMayRunEarly() throws {
        for line in ["open Spotify", "open Google Chrome", "open obilet.com", "open https://mail.google.com/", "open gemini.google.com in Google Chrome", "open obilet.com in Safari",
                     "wait 1", "look", "read", "scroll 10,10 down 100", "hover 1,1"] {
            #expect(Speech.mayRun(try Step.read(line).step) == true, "\(line)")
        }
        for line in ["open ~/Downloads", "open ~/Downloads/sales.csv in Numbers", "open sales.csv", "open obilet.com in Slack", "open obilet.com/seferler", "open obilet.com/seferler in Safari", "open https://a.com/?q=1",
                     "open https://a.com/#x", "open https://me@a.com", "open http://a.com:8080", "open mailto:a@b.com", "open /Applications/Notes.app",
                     "double 10,10 a", "right 10,10 a", "cmd+click 10,10 a", "type hello", "press return", "press cmd+q", "menu File > Close", "drag 1,1 2,2",
                     "circle 1,1 2,2", "clear", "note x", "say x", "done x"] {
            #expect(Speech.mayRun(try Step.read(line).step) == false, "\(line)")
        }
        // That depends on what is there.
        #expect(Speech.mayRun(try Step.read("click 10,10 Open").step) == nil)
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
            // Half a sentence that goes on for 0.3 s is worth a request by its length alone.
            await pause(0.08)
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
        let mind = FakeMind([.pause(.seconds(8)), .text("open Spotify")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Spotify now"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("Open Spotify now, please."), .paused)
        await pilot.hear(Spoken("Open Spotify now, please."), .ended)
        #expect(await eventually(4) { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.words(1) == ["Spoken: “Open Spotify now, please.”"] && mind.requests[1].history.isEmpty)
    }

    @Test func nothingElseRunsOnHalfASentenceWhateverTheModelWrites() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.note("Sure."), .text("click 100,50 Delete\nopen Spotify\nsay hello\ndone It is done")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("delete the files that", isMeant: true), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.4)
        #expect(world.state.steps.isEmpty)
        #expect(!log.ended && !log.events.contains { if case .said = $0 { true } else { false } })
        await pilot.hear(Spoken("Delete the files that I name later."), .ended)
        #expect(await eventually { log.ended })
        // What the first reply wanted is gone for good.
        #expect(world.state.steps.isEmpty)
        #expect(mind.words(1) == ["Spoken, now in full: “Delete the files that I name later.”"])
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
        await pilot.hear(Spoken("Open Notes to write milk."), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("Open Notes to write milk."), .ended)
        #expect(await eventually { log.ended })
        // The click belonged to the shorter request.
        #expect(world.state.steps == [.open("Notes"), .type("milk")])
        #expect(mind.requests[1].history.contains { if case .call = $0 { true } else { false } })
        #expect(mind.words(1) == ["Spoken, now in full: “Open Notes to write milk.”"])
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

    @Test(arguments: ["", "so I was thinking that", "and also add"]) func theWorkGoesOnWhileTheUserSpeaks(_ words: String) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type hello\n")], [.text("press tab\ndone Written.\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.listen(true, to: words)
        #expect(await eventually { world.state.steps.count == 3 })
        // The end would come too early for what they are about to say.
        await pause(0.4)
        #expect(!log.ended && mind.requests.count == 2)
        await pilot.listen(false)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 3)
    }

    @Test(arguments: ["no", "wait a second", "Hold on, I", "hayır öyle", "Stop", "please don't"]) func aStopIsHeardBeforeItIsOver(_ words: String) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type hello\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken(words), .speaking)
        await pause(0.7)
        #expect(world.state.steps.count == 1)
        // It was nothing, so nothing is lost.
        await pilot.unhear()
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2 && mind.requests.count == 2)
    }

    /// The step under way is finished, what is done stays, and the next request goes on from there.
    @Test func newWordsTurnTheWorkAtTheNextStep() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.delay = .milliseconds(400) }
        let mind = FakeMind([.text("click 100,50 Open\ntype wrong\npress tab\n"), .pause(.seconds(3))], [.text("type right\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write wrong")
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.25)
        let releases = world.state.releases
        await pilot.hear(Spoken("Make that right", isMeant: true), .paused)
        #expect(world.state.steps.isEmpty)
        #expect(await eventually(1.5) { mind.requests.count == 2 })
        // Nothing was let go of in the middle.
        #expect(world.state.steps.count == 1 && world.state.releases == releases)
        #expect(mind.words(1) == ["Spoken: “Make that right”"] && mind.text(1).contains("Cut short after 1 lines. Nothing after that ran."), "\(mind.text(1))")
        #expect(mind.requests[1].history.contains { if case .call = $0 { true } else { false } })
        // It is certain whom they are for, so the work does not wait for the silence after them.
        #expect(await eventually { world.state.steps.last == .type("right") })
        #expect(!log.ended)
        await pilot.hear(Spoken("Make that right", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Done." })
        #expect(world.state.steps.count == 2 && mind.requests.count == 3)
    }

    @Test func nobodyKnowsYetWhomTheWordsAreFor() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(3))], [.text("type right\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write something")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Make that right"), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pause(0.4)
        #expect(world.state.steps.count == 1)
        // The answer comes without new words.
        await pilot.hear(Spoken("Make that right", isMeant: true), .paused)
        #expect(await eventually { world.state.steps.count == 2 })
        await pilot.hear(Spoken("Make that right", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Done." })
        #expect(mind.requests.count == 3)
    }

    @Test func anAdditionLetsTheReplyFinish() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(500)), .text("type one\npress tab\ndone Written.\n")], [.text("type two\n")], [.answer("Both.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write one")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("And then write two", isMeant: true), .paused)
        await pilot.hear(Spoken("And then write two", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Both." })
        #expect(world.state.steps.count == 4 && world.state.steps.last == .type("two"))
        #expect(mind.requests.count == 3 && mind.words(1) == ["Spoken: “And then write two”"])
    }

    @Test func aReplyThatTakesTooLongIsNotWaitedForWithAnAddition() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(20)), .text("type one\n")], [.answer("Both.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write one")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("And then write two", isMeant: true), .paused)
        await pilot.hear(Spoken("And then write two", isMeant: true), .ended)
        #expect(await eventually(5) { log.finished == "Both." })
    }

    @Test func newWordsEndAWait() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 30\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("wait for it")
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.4)
        await pilot.hear(Spoken("What time is it"), .paused)
        #expect(await eventually(1) { mind.requests.count == 2 })
        await pilot.hear(Spoken("What time is it"), .ended)
        #expect(await eventually { log.finished == "Done." })
    }

    /// The user may be taking it back right now.
    @Test func whatMattersWaitsUntilTheUserHasFinished() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let mind = FakeMind([.pause(.milliseconds(200)), .text("click 100,50 Send\n"), .pause(.seconds(3))], [.answer("Not sent.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send it")
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.listen(true, to: "but only")
        await pause(0.7)
        #expect(log.question == nil)
        await pilot.hear(Spoken("But only if it is finished", isMeant: true), .paused)
        await pilot.hear(Spoken("But only if it is finished", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Not sent." })
        #expect(log.question == nil && world.state.steps.isEmpty)
    }

    @Test func overheardWordsLeaveTheWorkAlone() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(500)), .text("type hello\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello")
        #expect(await eventually { world.state.steps.count == 1 })
        // Nobody can tell from “and” whom it is for, and until the model knows the words, they change nothing.
        await pilot.hear(Spoken("And then she left him"), .paused)
        await pilot.unhear()
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2 && mind.requests.count == 2)
        #expect(!mind.text(1).contains("overheard") && !mind.text(1).contains("Cut short"))
    }

    // MARK: Before the sentence is over

    private static func page(_ role: String, _ name: String, _ window: String = "Fixture", _ page: String = "example.com") -> Target {
        var target = Target(app: "Safari", bundle: "com.apple.Safari", window: window, role: role, names: [name])
        target.page = page
        if role == "AXLink" { target.link = URL(string: "https://example.com/pages/12") }
        return target
    }

    @Test func aLinkIsClickedWhileTheUserIsStillSpeaking() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Self.page("AXLink", "All notebooks") }
        let mind = FakeMind([.text("click 100,50 All notebooks\ntype early\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("go to my notebooks"), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.3)
        // It could still be somebody else's talk.
        #expect(world.state.steps.isEmpty)
        await pilot.hear(Spoken("go to my notebooks", isMeant: true), .speaking)
        #expect(await eventually { world.state.steps.count == 1 })
        await pause(0.3)
        #expect(world.state.steps.count == 1 && mind.requests.count == 1)
        await pilot.hear(Spoken("Go to my notebooks and summarise the last one.", isMeant: true), .paused)
        await pilot.hear(Spoken("Go to my notebooks and summarise the last one.", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Done." })
        #expect(mind.text(1).contains("the user was still speaking") && world.state.steps.count == 1)
    }

    @Test(arguments: [page("AXButton", "Save"), page("AXLink", "Log out"), page("AXLink", "Add to basket"), page("AXCheckBox", "Newsletter"), page("AXLink", "Chat with Bob", "WhatsApp"),
                      page("AXGroup", "Notes"), Target(app: "Notes", bundle: "com.apple.Notes", role: "AXButton", names: ["Lock Note"])])
    func anythingElseWaitsForTheWholeSentence(_ target: Target) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = target }
        let mind = FakeMind([.text("click 100,50 \(target.names[0])\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("so on this page", isMeant: true), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.3)
        #expect(world.state.steps.isEmpty)
        await pilot.hear(Spoken("So on this page I want nothing.", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Done." })
        #expect(world.state.steps.isEmpty)
    }

    @Test func aLongSentenceIsFollowedAlong() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 1")], [.text("open Notes")], [.text("scroll 100,50 down 100")], [.text("type early")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        var words = "okay so can"
        await pilot.hear(Spoken(words, isMeant: true), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pause(0.1)
        for (count, more) in [" you maybe go over to my", " thing with all the text and", " then look a bit further down there"].enumerated() {
            words += more
            await pilot.hear(Spoken(words, isMeant: true), .speaking)
            #expect(await eventually(2) { mind.requests.count == count + 2 }, "\(more)")
            await pause(0.2)
        }
        #expect(world.state.steps.count == 2 && world.state.steps.first == .open("Notes"))
        // A word or two are not worth another request.
        await pilot.hear(Spoken(words + " and there", isMeant: true), .speaking)
        await pause(0.6)
        #expect(mind.requests.count == 4)
        await pilot.hear(Spoken(words + " and there.", isMeant: true), .ended)
        #expect(await eventually { log.finished == "Done." })
        #expect(world.state.steps.count == 2)
    }

    /// “And” leaves what comes before it as it is, so that part is as good as finished.
    @Test(arguments: [(" and then make", true), (" or maybe final", false), (" no wait", false)]) func whatStandsBeforeAnAndMayRun(_ more: String, _ runs: Bool) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(300)), .text("type report\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Call it report", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("Call it report" + more, isMeant: true), .speaking)
        await pause(0.8)
        #expect(world.state.steps.count == (runs ? 1 : 0), "\(more)")
        await pilot.stop()
    }

    @Test func aSentenceThatOnlyGoesOnLeavesTheStepInHandAlone() {
        for (told, words) in [("pull up Gemini and then", "look into my projects"), ("check the latest notebook", "open that and just summarize what I worked on"), ("dosyayı aç", "ve sonra yazdır"), ("open Mail", "and then the calendar")] {
            #expect(Speech.goesOn(words, after: told), "\(told) / \(words)")
        }
        for (told, words) in [("look up Ada Lovelace", "look up Grace Hopper"), ("open the first one", "the second one"), ("open the first one and then", "no, the second one"), ("open the moon page", "or not the moon, I mean Mars and then the sun"), ("open Mail", "")] {
            #expect(!Speech.goesOn(words, after: told), "\(told) / \(words)")
        }
    }

    @Test func whatPeopleSayWhileItWorks() {
        for words in ["no", "No, the other one", "wait", "hold on a second", "and don’t send it", "STOP", "actually no", "Hayır", "dur bir dakika", "gönderme onu"] { #expect(Speech.halts(words), "\(words)") }
        for words in ["now open it", "the notes", "nothing", "waiting for it", "stopwatch", "and another one", "", "durum nedir"] { #expect(!Speech.halts(words), "\(words)") }
        for words in ["and then open it", "also the second one", "And make a list", "after that close it", "ve sonra kapat", "bir de şunu ekle"] { #expect(Speech.adds(words), "\(words)") }
        for words in ["and", "and make it blue instead", "the second one", "and not that", "actually and", "and I mean the other", "ve yerine bunu", ""] { #expect(!Speech.adds(words), "\(words)") }
        #expect(Speech.rest(of: "Open Notes, and write", after: "open notes") == "and write")
        #expect(Speech.rest(of: "Open Votes and write", after: "open notes") == "Open Votes and write")
        #expect(Speech.rest(of: "Open", after: "open notes") == "Open" && Speech.rest(of: "Open notes.", after: "open Notes") == "")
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

    // MARK: Words that hold it back

    private func list(_ text: String) -> [String] { text.split { $0 == "|" || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) } }

    /// From a reviewer who looked for words that people use and Volaire missed.
    @Test func whatPeopleSayToStopHolds() {
        for words in list("""
            no no no|nah|nope not that one|hold up|hold it|not yet|not now|not so fast|one second|one sec|just a second|just a moment|one moment|give me a second|that's not right|that's not it|not her|not Anna|not me|I didn't mean that|I didn't say that
            I changed my mind|changed my mind|on second thought|forget about it|skip that|ignore that|drop it|abort|enough|that's enough|quit it|take that back|you shouldn't do that|easy easy|leave that|leave that alone|hey hey hey|stay there
            yok|yok yok|yok onu değil|onu değil diğerini|bunu değil|şunu değil|Ahmet değil|bir saniye|bi saniye|bir dakika|bi dakika|bir dk|boş ver|boş ver onu|vazgeçtim|vazgeçelim|bekler misin|bekleyin|durun|durur musun|dursana|durdurun|olmaz
            istemiyorum|onu istemiyorum|gerek yok|gerek kalmadı|bırak|bırak onu|kalsın|öyle kalsın|yeter|sakın|sakın gönderme|dokunma|girme|satın alma|alma|ekleme|seçme|paylaşma|yollama|atma|oynatma|kaydetme|kaldırma
            göndermesin|göndermeyin|açmasın|açmayın|silmeyin|yapmayın|yapmasana|yapmayalım|iptal edelim|yanlışlıkla dedim|unut gitsin|ya dur|dur dur
            hold|one minute|let me think|do nothing|undo that|bir bakayım|bi dur|yok ikincisi
            moment|moment mal|lass das|lass es|lieber nicht|detente|cancela|déjalo|olvídalo|un momento|pas celui-là|n'ouvre pas|annule|laisse tomber|un instant|fermati|lascia stare|un attimo
            """) { #expect(Speech.halts(words), "\(words)") }
    }

    /// Nothing that counts goes on while they say it was something else.
    @Test func whatPeopleSayToCorrectHoldsWhatCounts() {
        for words in list("sorry the other one|I mean the second one|the other one|actually the blue one|go back|öbürü|diğeri|pardon ikincisi|aslında mavi olsun|yani ikinciyi|geri dön|geri al|I said the second one|öteki|diğer dosya|ikincisini kastettim|ben ikinciyi demek istedim") {
            #expect(Speech.corrects(words) && !Speech.adds(words) && !Speech.explains(words), "\(words)")
        }
        #expect(!Speech.corrects("the second notebook from the top"))
    }

    @Test func wordsThatHoldNobodyBack() {
        for words in list("""
            no problem|no worries go on|there's no rush|don't forget to add the date|I'm not sure what they are called|not sure if it's a project|I don't remember the name|not only the first one|open a second tab|at the moment I'm on the first page
            why don't you open the latest one|I don't think they're called projects|I don't really know the name|there are no new messages so open the last one|look for non-profit jobs|find non-stop flights to Berlin|look what's wrong with my wifi
            wait until it has loaded and click the first one|that's not a problem|it's not urgent|I'm not in a hurry|hold the shift key
            sorun yok|acele yok|fikrim yok|önemli değil|defterler değil mi|fark etmez|ikinci defteri aç|Ayşe'nin olduğu sayfa|bir mesaj bırak|dosya var mı yok mu bak|içinde resim yok ama başlık var
            """) { #expect(!Speech.halts(words), "\(words)") }
    }

    /// Whoever says what to do with it has finished saying which one they were looking for.
    @Test func whatToDoWithItIsTheNextStep() {
        let told = "and then check the latest notebook I worked on"
        for words in list("open that and just summarize what I worked on|okay now open it|summarize it for me|read them to me|um open it") { #expect(Speech.startsOver(words, after: told), "\(words)") }
        for words in list("open that|open that one|open that one on the right|copy that and|send it to Bob|delete it|open the second one|open it instead|read it to me first|open it if you can|and Bob") { #expect(!Speech.startsOver(words, after: told), "\(words)") }
        for told in list("delete the last line|paste the text|close the window|send the second one|find the draft and delete it|check the one that you|find it if I|the second one|") { #expect(!Speech.startsOver("read it to me", after: told), "\(told)") }
    }

    /// What is heard differently at the end is something else, although it begins with “then”.
    @Test(arguments: [("Then type the total for me", "Then type the title for May."), ("Then type it", "Also type it on page two."), ("Write the total there", "Write the total there once you have checked the numbers"), ("Write the total there", "Write the total there after that heading")])
    func whatIsHeardDifferentlyIsNoAddition(_ first: String, _ second: String) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\nwait 20\n")], [.pause(.milliseconds(500)), .text("type wrong\n"), .pause(.seconds(2))], [.answer("Done.")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("open the sheet")
        #expect(await eventually { world.state.steps.count == 1 })
        await pause(0.2)
        await pilot.hear(Spoken(first, isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken(second, isMeant: true), .ended)
        #expect(await eventually(4) { mind.requests.count == 3 })
        #expect(!world.state.steps.contains(.type("wrong")), "\(first) → \(second)")
        await pilot.stop()
    }

    /// “Send it to Anna” is not finished before “and Bob”.
    @Test func whatGoesOnIsNoSecondRequest() {
        for words in list("and then save it|then close the window|and save it as well|and open the second one|and open the first one|and check the first notebook|also turn on the light|after that go to the next page|ve sonra kaydet|sonra pencereyi kapat|ve kaydet onu") { #expect(Speech.adds(words), "\(words)") }
        for words in list("next week|next Friday|next to the logo|and Bob|and Bob too|and accounts|then again maybe later|daha sonra yaparız|sonra bakarız|ve Ayşe|ve Ayşe'ye de|sonra hallederiz|y Bob|plus tax|and maybe do it tomorrow|and tomorrow|and then actually no|then later|then tomorrow|sonra yaparsın|and make it red|and type it in German|after that heading|after that one|after that email|when you're done with the table|when that's done tomorrow|once you have checked the numbers|once you have my okay|open that|open that one|open that one on the right|copy that|copy that and|email them|open the second one|open it instead|make it red|that and this|sonra gönder dersem|sonra gelirse") {
            #expect(!Speech.adds(words), "\(words)")
        }
        // “… first” turns the order around, and “… if I” is not over.
        for words in list("and read it to me first|and then translate it first|and save it before that|and then close it if it is empty|then do it once I am back") { #expect(!Speech.adds(words, after: "delete the last line"), "\(words)") }
        for told in list("delete the last line if I|delete the last line after you|write to Anna and the|type hello before you|son satırı silmeden|bitince|kapatırsan|sil ve") { #expect(!Speech.adds("and then save it", after: told), "\(told)") }
        for told in list("delete the last line|turn it on|log in|the notebook I worked on|open that|son satırı sil") { #expect(Speech.adds("and then save it", after: told), "\(told)") }
        #expect(Speech.goesOn("and Bob", after: "send it to Anna"), "What is being worked out for Anna is still of use")
    }

    /// Reasons and thanks leave a request as it is. Words that people start with say nothing about what comes after them.
    @Test func reasonsAndThanksChangeNothing() {
        for words in list("because it is empty anyway|um because it's old|since it is late|çünkü boş|please|thank you so much|okay great|okay|yeah perfect|lütfen|tamam süper|um") { #expect(Speech.explains(words), "\(words)") }
        for words in list("um in the second paragraph|well the first one|I want the one on page two|right above the table|that's on the second page|so the one with the date|okay in the second document|you know the blue one|şey ikinci satırı|evet ikinci satırı|tamam ikinci sayfadaki") {
            #expect(!Speech.explains(words) && !Speech.adds(words), "\(words)")
        }
    }

    /// Work runs, and the user takes it back in words that people use. Nothing more is typed.
    @Test(arguments: ["yok onu değil diğerini", "bir dakika bir dakika", "vazgeçtim boş ver", "sakın yapma", "hold up not that one", "sorry I mean the other one", "I changed my mind", "no"]) func aStopInOtherWords(_ words: String) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.milliseconds(300)), .text("type hello\n"), .pause(.milliseconds(300)), .text("press tab\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write hello")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken(words, isMeant: true), .speaking)
        try? await Task.sleep(for: .seconds(1))
        #expect(world.state.steps.count == 1, "ran on: \(world.state.steps)")
        await pilot.stop()
    }

    /// During a task, the model answers “Delete the last line”, and the user goes on.
    @Test(arguments: [(" of the other document", 1), (" actually the first one", 1), (" and then save it", 2), (" because it is empty anyway", 2), (" in the second", 1), ("", 2)]) func aStepOnHalfASentence(_ more: String, _ steps: Int) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\nwait 30\n")], [.pause(.milliseconds(500)), .text("press delete\n"), .pause(.seconds(3))], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("open the draft")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Delete the last line", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pilot.hear(Spoken("Delete the last line" + more, isMeant: true), .speaking)
        try? await Task.sleep(for: .seconds(1))
        #expect(world.state.steps.count == steps, "\(world.state.steps)")
        await pilot.stop()
    }

    /// The sentence goes on and is over before the model has answered its first part.
    @Test(arguments: [(" of the other document", false), (" on page two", false), (" and then save it", true), (" save it and close the window", false), (" read it to me first", false), (" and read it to me first", false), (" if I", false), ("", true)]) func aStepAfterTheEndOfTheSentence(_ more: String, _ runs: Bool) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\nwait 30\n")], [.pause(.milliseconds(1400)), .text("press delete\n"), .pause(.seconds(1))], [.pause(.seconds(1)), .text("press tab\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("open the draft")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Delete the last line", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        await pause(0.2)
        await pilot.hear(Spoken("Delete the last line" + more, isMeant: true), .speaking)
        await pause(0.4)
        await pilot.hear(Spoken("Delete the last line" + more, isMeant: true), .paused)
        await pause(0.5)
        await pilot.hear(Spoken("Delete the last line" + more, isMeant: true), .ended)
        await pause(1.5)
        #expect(world.state.steps.contains(.press(Chord("delete"))) == runs, "\(world.state.steps)")
        await pilot.stop()
    }

    /// Two additions have cut answers off. That is no reason to let the third one run into a correction.
    @Test func aCorrectionAfterTwoAdditionsComesInTime() async {
        let world = FakeWorld(), log = Log()
        let slow = [FakeMind.Part.pause(.milliseconds(700)), .text("click 100,50 First\n"), .pause(.seconds(2))]
        let mind = FakeMind([slow, slow, slow, [.pause(.milliseconds(300)), .text("press tab\n")], [.answer("Done.")]])
        let pilot = pilot(mind, world, log)
        await pilot.request("open the first one")
        #expect(await eventually { mind.requests.count == 1 })
        for number in 0..<2 {
            await pilot.hear(Spoken("It is the one with the picture \(number)", isMeant: true), .ended)
            #expect(await eventually(5) { mind.requests.count == number + 2 })
            await pause(0.2)
        }
        let before = world.state.steps.count
        await pilot.hear(Spoken("The second one instead", isMeant: true), .paused)
        await pilot.hear(Spoken("The second one instead", isMeant: true), .ended)
        await pause(1.2)
        #expect(!world.state.steps.dropFirst(before).contains { if case .click = $0 { true } else { false } }, "\(world.state.steps)")
        await pilot.stop()
    }

    /// A reply about half a sentence has opened something, was refused, and goes on writing.
    @Test func aRefusedReplyIsNotWaitedFor() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("open Notes\n"), .text("press cmd+n\n"), .text("type a long poem"), .pause(.seconds(6)), .text("\n")], [.text("press cmd+n\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Notes and write", isMeant: true), .speaking)
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Open Notes and write a poem", isMeant: true), .paused)
        #expect(await eventually(2) { mind.requests.count == 2 })
        #expect(mind.text(1).contains("the user was still speaking"), "It hears why")
        await pilot.stop()
    }

    /// The model has become slow, and somebody pauses after every few words.
    @Test func aSlowModelStillGetsSomewhere() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind(Array(repeating: [.pause(.seconds(3.2)), .text("press tab\n")], count: 30))
        let pilot = pilot(mind, world, log)
        await pilot.request("go through all fields")
        var words = ""
        for number in 1...9 {
            words += (number > 1 ? " " : "") + "because thing\(number) looks better"
            await pilot.hear(Spoken(words, isMeant: true), .speaking)
            await pause(0.8)
            await pilot.hear(Spoken(words, isMeant: true), .paused)
            await pause(0.7)
        }
        #expect(!world.state.steps.isEmpty, "Nothing in 13 s of talk")
        await pilot.stop()
    }

    /// The new words are there before the step has begun, because the app takes a moment to say what is at the point.
    @Test func aStepThatHadNotBegunIsLeftOut() async {
        let world = SlowWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\n"), .pause(.seconds(3))], [.answer("Done.")])
        let pilot = Pilot(model: "test", world: world, mind: mind.mind, report: log.add)
        await pilot.request("open the first")
        #expect(await eventually { world.isAsked })
        await pilot.hear(Spoken("The second one instead", isMeant: true), .paused)
        await pilot.hear(Spoken("The second one instead", isMeant: true), .ended)
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(world.inner.state.steps.isEmpty, "\(world.inner.state.steps)")
        await pilot.stop()
    }
}
