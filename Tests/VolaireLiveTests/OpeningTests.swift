import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive
@testable import VolaireTransport

/// “Pull up Gemini” opens as soon as it is said, without a picture and without the model.
struct OpeningTests {
    static let apps = ["spotify": "Spotify", "gemini": "Gemini", "notes": "Notes", "googlechrome": "Google Chrome", "chrome": "Google Chrome", "safari": "Safari", "calculator": "Calculator", "figma": "Figma", "photos": "Photos", "calendar": "Calendar", "messages": "Messages",
                       "systemsettings": "System Settings", "googledocs": "Google Docs", "claude": "Claude", "finder": "Finder", "home": "Home", "music": "Music", "applemusic": "Music", "terminal": "Terminal", "console": "Console", "screenshot": "Screenshot", "cursor": "Cursor", "visualstudiocode": "Visual Studio Code", "vscode": "Visual Studio Code"]
    private func lines(_ words: String, growing: Bool = false, front: String = "Finder — Desktop") -> [String] { Opening.all(in: words, isGrowing: growing, apps: Self.apps).map { $0.line(front: front) } }

    // MARK: What people say

    @Test func whatIsNamedOpens() {
        for (words, line) in [
            ("Okay, pull up Gemini on Google.", "open https://gemini.google.com"), ("pull up Gemini on Google and then look into my projects", "open https://gemini.google.com"), ("Can you open YouTube please", "open https://www.youtube.com"),
            ("open GitHub in Chrome", "open https://github.com in Google Chrome"), ("open Gemini and Chrome and then check my notebooks", "open https://gemini.google.com in Google Chrome"), ("Go to Hacker News", "open https://news.ycombinator.com"),
            ("um so let's go to hacker news and open the top story", "open https://news.ycombinator.com"), ("open github.com", "open https://github.com"), ("Open obilet.com and find a bus", "open https://www.obilet.com"), ("open Google Maps", "open https://maps.google.com"),
            ("open up Gmail for me", "open https://mail.google.com"), ("open my Gmail", "open https://mail.google.com"), ("open Google Docs", "open https://docs.google.com"), ("open Git Hub", "open https://github.com"), ("go to the YouTube website", "open https://www.youtube.com"),
            ("show me Twitter", "open https://x.com"), ("I want you to open Spotify", "open Spotify"), ("Open Spotify and play something calm", "open Spotify"), ("open Spotify on the web", "open https://open.spotify.com"), ("Launch Figma.", "open Figma"),
            ("open Figma in Safari", "open https://www.figma.com in Safari"), ("open Notes", "open Notes"), ("open the calculator", "open Calculator"), ("open the calendar app", "open Calendar"), ("open the photos app and find my dog", "open Photos"),
            ("open VS Code", "open Visual Studio Code"), ("open system settings", "open System Settings"), ("open Chrome", "open Google Chrome"), ("Okay thank you. Now open YouTube", "open https://www.youtube.com"), ("open Claude because I need it", "open Claude"), ("open the Gemini app", "open Gemini"),
            ("Gemini'yi aç", "open https://gemini.google.com"), ("YouTube’u açar mısın", "open https://www.youtube.com"), ("Chrome'da Gemini'yi aç ve son defterime bak", "open https://gemini.google.com in Google Chrome"), ("Spotify'ı aç", "open Spotify"), ("Tamam şimdi Trendyol'a gir", "open https://www.trendyol.com"),
            ("open Chrome, go to the second tab", "open Google Chrome"), ("Open Gemini, check my notebooks", "open https://gemini.google.com"), ("open YouTube search for cats", "open https://www.youtube.com"), ("I wanna open YouTube", "open https://www.youtube.com"),
            ("Open a new tab and go to Gemini", "open https://gemini.google.com"), ("go on YouTube", "open https://www.youtube.com"), ("open Apple Music", "open Music"), ("open Apple Music on the web", "open https://music.apple.com"), ("open terminal", "open Terminal"), ("switch to Spotify", "open Spotify"),
            ("Open Gmail and write an email to Bob. Please open GitHub and look at it.", "open https://mail.google.com"), ("YouTube'u açabilir misin", "open https://www.youtube.com"), ("Yeni sekmede Gemini'yi aç", "open https://gemini.google.com"),
            ("Hacker News aç", "open https://news.ycombinator.com"), ("hesap yapacağım. Google'a git", "open https://www.google.com"),
        ] { #expect(lines(words) == [line], "\(words)") }
        #expect(lines("open Chrome and go to Gemini and check my notebooks") == ["open Google Chrome", "open https://gemini.google.com in Google Chrome"])
        for words in ["open Chrome, go to Gemini", "Chrome'u açıp Gemini'ye gir", "open Chrome go to Gemini"] { #expect(lines(words) == ["open Google Chrome", "open https://gemini.google.com in Google Chrome"], "\(words)") }
        #expect(lines("open Gmail and then open Spotify") == ["open https://mail.google.com", "open Spotify"])
    }

    /// The model sees the screen and knows better.
    @Test func whateverElseIsMeantIsLeftToTheModel() {
        for words in ["open the GitHub page of the Swift project", "open Twitter's new logo", "open a GitHub issue", "open source GitHub", "I opened GitHub yesterday", "is GitHub open", "close Spotify", "don't open GitHub", "open GitHub no wait", "open Spotify, I mean Figma",
                      "open Gemini or ChatGPT", "open Slack", "open the latest notebook", "open my notes", "open the notes", "go to notes", "open photos", "open the photos", "go to home", "open messages", "open settings", "show me the calendar", "open Spotify when the build is done",
                      "open Gmail if there is something new", "open the file called GitHub", "search Google for buses", "look it up on YouTube", "open amazon", "open Gemini notebook", "open", "open the", "", "GitHub", "find a bus on obilet.com", "open github.com/a/b", "open gemini.google.com.example.org",
                      "Gemini'yi açma", "Gemini'yi kapat", "Gemini açık mı", "GitHub'daki son projeyi aç", "defteri aç", "Ayşe'nin GitHub'ını aç mı dedi", "start the Spotify timer", "open Finder's window",
                      "Write an email to Bob. Please open GitHub and look at the last one", "Reply to Anna. Go to YouTube and watch it.", "Ayşe'ye yaz. Trendyol'a gir ve bak.", "tell them to open GitHub and then look", "open the screenshot and tell me what it says", "open the console and tell me the error",
                      "show me the cursor", "open the terminal", "GitHub'da aç", "YouTube'dan aç", "Gemini'den git", "Spotify açar ve dinlerim", "switch to Gmail", "let me open Gmail", "jump to YouTube and pause it", "open Spotify, Slack and Figma", "open YouTube in a new window"] {
            #expect(lines(words).isEmpty, "\(words): \(lines(words))")
        }
    }

    /// The recogniser still changes its newest word.
    @Test func aNameCountsOnlyOnceItIsCertain() {
        for words in ["open", "open Google", "open YouTube", "open YouTube and", "pull up Gemini on", "pull up Gemini on Google", "pull up Gemini on Google and", "YouTube'u aç"] { #expect(lines(words, growing: true).isEmpty, "\(words)") }
        #expect(lines("open YouTube and look", growing: true) == ["open https://www.youtube.com"])
        #expect(lines("pull up Gemini on Google and then", growing: true) == ["open https://gemini.google.com"])
        #expect(lines("open YouTube. And then", growing: true) == ["open https://www.youtube.com"])
        #expect(lines("YouTube'u aç ve", growing: true) == ["open https://www.youtube.com"])
        #expect(lines("open Google Docs and", growing: true).isEmpty, "Nor is Google meant")
        #expect(lines("open Chrome and go to Gemini", growing: true) == ["open Google Chrome"])
    }

    @Test func aGuessWaitsForTheName() {
        for words in ["okay so", "open", "go to hacker", "pull up the", "can you open", "open my latest"] { #expect(Opening.isComing(in: words), "\(words)") }
        for words in ["find a bus", "open my latest notebook", "what is this", "okay so I was thinking"] { #expect(!Opening.isComing(in: words), "\(words)") }
    }

    @Test func itOpensWhereTheUserIs() {
        #expect(lines("open Gemini", front: "Safari — Start Page") == ["open https://gemini.google.com in Safari"])
        #expect(lines("open Gemini in Chrome", front: "Safari — Start Page") == ["open https://gemini.google.com in Google Chrome"])
        let gemini = Opening.all(in: "open Gemini", isGrowing: false, apps: [:])[0], google = Opening.all(in: "open Google", isGrowing: false, apps: [:])[0]
        #expect(gemini.isShown(front: "Google Chrome — Google Gemini") && !gemini.isShown(front: "Google Chrome — New Tab") && !gemini.isShown(front: "Notes — Gemini"))
        #expect(!google.isShown(front: "Google Chrome — New Tab - Google Chrome"))
        #expect(Opening.all(in: "open Spotify", isGrowing: false, apps: Self.apps)[0].isShown(front: "Spotify — Spotify Premium"))
    }

    /// All of them have to pass the check for what may run on half a sentence.
    @Test func everyOneIsAnAppOrAFrontPage() throws {
        for name in ["google", "gmail", "google docs", "gemini", "youtube", "github", "twitter", "reddit", "chatgpt", "claude", "hacker news", "notion", "trendyol", "obilet", "getir", "ekşi sözlük", "bbc", "icloud", "Spotify", "Notes"] {
            let found = lines("open \(name) in Chrome").first ?? lines("open \(name)").first ?? ""
            #expect(Speech.mayRun(try Step.read(found).step) == true, "\(name): \(found)")
        }
    }

    // MARK: In the pilot

    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot { Pilot(model: "test", world: world, mind: mind.mind, report: log.add) }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func world() -> FakeWorld { let world = FakeWorld(); world.set { $0.openable = Self.apps }; return world }
    private func hasPicture(_ request: LiveRequest) -> Bool { request.fresh.flatMap(\.parts).contains { if case .jpeg = $0 { true } else { false } } }

    @Test func itOpensWithoutTheModel() async {
        let world = world(), log = Log()
        let mind = FakeMind([.answer("Your latest notebook is about buses.")])
        let pilot = pilot(mind, world, log)
        for words in ["okay", "okay pull up", "okay pull up Gemini", "okay pull up Gemini on Google", "okay pull up Gemini on Google and"] {
            await pilot.hear(Spoken(words, isMeant: true), .speaking)
            await pause(0.06)
        }
        #expect(world.state.steps.isEmpty && mind.requests.isEmpty, "No request is wasted on a name that is about to come")
        await pilot.hear(Spoken("okay pull up Gemini on Google and then", isMeant: true), .speaking)
        #expect(await eventually(0.3) { world.state.steps == [.open("https://gemini.google.com")] })
        #expect(mind.requests.isEmpty)
        await pilot.hear(Spoken("Okay, pull up Gemini on Google and then check my latest notebook.", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        // The model knows that it is done, sees what came of it, and hears the rest.
        let request = mind.requests[0]
        #expect(hasPicture(request))
        #expect(request.history.contains { if case .call(_, let commands) = $0 { commands == "open https://gemini.google.com\n" } else { false } })
        #expect(mind.text(0).contains("All lines ran.") && mind.words(0) == ["Spoken, now in full: “Okay, pull up Gemini on Google and then check my latest notebook.”"])
        await pilot.hear(Spoken("Okay, pull up Gemini on Google and then check my latest notebook.", isMeant: true), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1 && log.finished == "Your latest notebook is about buses.")
    }

    @Test func twoOfThemOpenOneAfterTheOther() async {
        let world = world(), log = Log()
        let mind = FakeMind([.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Chrome and go to", isMeant: true), .speaking)
        #expect(await eventually(0.5) { world.state.steps == [.open("Google Chrome")] })
        await pilot.hear(Spoken("Open Chrome and go to Gemini.", isMeant: true), .paused)
        #expect(await eventually(3) { world.state.steps == [.open("Google Chrome"), .open("https://gemini.google.com in Google Chrome")] })
        await pilot.hear(Spoken("Open Chrome and go to Gemini.", isMeant: true), .ended)
        #expect(await eventually(3) { log.ended })
        #expect(world.state.steps.count == 2)
    }

    @Test func whatIsInFrontAlreadyIsLeftToTheModel() async {
        let world = world(), log = Log()
        world.set { $0.app = "Google Chrome"; $0.title = "Google Gemini" }
        let mind = FakeMind([.answer("It is open already.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Gemini.", isMeant: true), .paused)
        await pilot.hear(Spoken("Open Gemini.", isMeant: true), .ended)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty && mind.requests.count == 1)
        #expect(hasPicture(mind.requests[0]))
    }

    /// “Go to GitHub and then you click on …” can be said to anyone, and nothing closes it again.
    @Test func nothingOpensBeforeItIsKnownWhomTheyAreFor() async {
        let world = world(), log = Log()
        let mind = FakeMind([.pause(.seconds(5)), .text("wait 1\n")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("okay go to GitHub and then"), .speaking)
        await pause(0.3)
        #expect(world.state.steps.isEmpty && mind.requests.isEmpty)
        // Now it is, and nothing else has been said.
        await pilot.hear(Spoken("okay go to GitHub and then", isMeant: true), .speaking)
        #expect(await eventually(0.5) { world.state.steps == [.open("https://github.com")] })
        await pilot.stop()
    }

    @Test func theModelIsAskedWhenNobodyKnows() async {
        let world = world(), log = Log()
        let mind = FakeMind([.pause(.seconds(5)), .text("wait 1\n")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Go to GitHub and then look at it."), .paused)
        #expect(await eventually { mind.requests.count == 1 })
        #expect(world.state.steps.isEmpty)
        // It has done nothing yet, so this is quicker.
        await pilot.hear(Spoken("Go to GitHub and then look at it.", isMeant: true), .paused)
        #expect(await eventually(0.5) { world.state.steps == [.open("https://github.com")] })
        await pilot.stop()
    }

    /// What they want there is still to come, and a request that says nothing of it could do anything.
    @Test func theModelWaitsForTheWordsWhenItIsInFrontAlready() async {
        let world = world(), log = Log()
        world.set { $0.app = "Google Chrome"; $0.title = "New Tab" }
        let mind = FakeMind([.answer("Hello.")], [.answer("Your notebook is about buses.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("say hello")
        #expect(await eventually { log.finished == "Hello." })
        #expect(await eventually { await !pilot.working })
        await pilot.hear(Spoken("open Chrome and go", isMeant: true), .speaking)
        await pause(0.4)
        #expect(mind.requests.count == 1)
        for stage in [SpeechStage.paused, .ended] { await pilot.hear(Spoken("Open Chrome and go to my latest notebook.", isMeant: true), stage) }
        #expect(await eventually { log.finished == "Your notebook is about buses." })
        #expect(mind.requests.count == 2 && mind.words(1) == ["Spoken: “Open Chrome and go to my latest notebook.”"])
    }

    /// When it does not open after all, the model has not seen the screen yet.
    @Test(arguments: [true, false]) func whatDoesNotOpenIsFollowedByAPicture(_ fails: Bool) async {
        let world = world(), log = Log()
        if fails { world.set { $0.fails = .notFound("Spotify"); $0.delay = .milliseconds(300) } } else { world.set { $0.lateApplication = .milliseconds(300) } }
        let mind = FakeMind([.answer("Not there.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Spotify.", isMeant: true), .paused)
        #expect(await eventually { fails ? world.state.frontsAsked >= 2 : world.state.applicationsAsked > 0 })
        await pause(0.05)
        await pilot.hear(Spoken(fails ? "Open Spotify." : "Open Spotify. Find my latest playlist there.", isMeant: true), .ended)
        #expect(await eventually { log.ended })
        #expect(hasPicture(mind.requests[0]) && !mind.text(0).contains("looks the same"))
    }

    @Test(arguments: [("open Spotify and then", "open Spotify and then no wait", SpeechStage.speaking), ("Open Spotify.", "Open Spotify, I mean Figma.", .paused), ("Open Spotify.", "Open Spotify, I mean Figma.", .ended)])
    func aCorrectionInTheLastMomentCounts(_ first: String, _ second: String, _ stage: SpeechStage) async {
        let world = world(), log = Log()
        world.set { $0.lateFront = .milliseconds(100) }
        let mind = FakeMind([.pause(.seconds(1)), .answer("Okay.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken(first, isMeant: true), stage == .speaking ? .speaking : .paused)
        #expect(await eventually { world.state.frontsAsked == 1 })
        await pilot.hear(Spoken(second, isMeant: true), stage)
        await pause(0.7)
        #expect(!world.state.steps.contains(.open("Spotify")), "\(second)")
        await pilot.stop()
    }

    /// The model was asked about the first words, and knows nothing yet of what is named now.
    @Test func itDoesNotWaitForAGuess() async {
        let world = world(), log = Log()
        let mind = FakeMind([.pause(.seconds(5)), .text("wait 1\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("I was thinking about it.", isMeant: true), .speaking)
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.hear(Spoken("I was thinking about it. Open Spotify and play", isMeant: true), .speaking)
        #expect(await eventually(0.5) { world.state.steps == [.open("Spotify")] })
        await pilot.hear(Spoken("I was thinking about it. Open Spotify and play something.", isMeant: true), .paused)
        await pilot.hear(Spoken("I was thinking about it. Open Spotify and play something.", isMeant: true), .ended)
        #expect(await eventually(4) { log.ended })
        #expect(world.state.steps.count == 1)
        let said = (mind.requests[1].history + mind.requests[1].fresh).flatMap(\.parts).compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        #expect(said.components(separatedBy: "play something.").count == 2, "Told once: \(said)")
    }

    /// What the model has opened for these words does not open a second time.
    @Test func whatTheModelHasOpenedStaysOpen() async {
        let world = world(), log = Log()
        let mind = FakeMind([.text("open https://gemini.google.com\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("let me see that thing with Gemini", isMeant: true), .speaking)
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Let me see that thing with Gemini. Open Gemini.", isMeant: true), .paused)
        await pilot.hear(Spoken("Let me see that thing with Gemini. Open Gemini.", isMeant: true), .ended)
        #expect(await eventually(4) { log.ended })
        #expect(world.state.steps.count == 1)
    }

    /// During a task and for what is typed, the model decides. So it does when an app cannot be opened that way.
    @Test func onlyTheFirstWordsOfSomethingNewOpenByThemselves() async {
        let world = world(), log = Log()
        let mind = FakeMind([.text("click 100,50 Open\nwait 30\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("open Spotify")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hear(Spoken("Open Gemini.", isMeant: true), .paused)
        #expect(await eventually { mind.requests.count == 2 })
        #expect(!world.state.steps.contains(.open("https://gemini.google.com")))
        await pilot.stop()
    }

    @Test func whatCannotOpenIsLeftToTheModel() async {
        let world = world(), log = Log()
        world.set { $0.fails = .notFound("Spotify") }
        let mind = FakeMind([.answer("Spotify is not installed.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("Open Spotify.", isMeant: true), .paused)
        await pilot.hear(Spoken("Open Spotify.", isMeant: true), .ended)
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 1 && log.finished == "Spotify is not installed.")
    }

    /// Somebody made this one themselves, and it may do anything.
    @Test func aShortcutWaitsForTheEnd() async {
        let world = world(), log = Log()
        world.set { $0.application = URL(filePath: "/Users/somebody/Applications/Spotify.app") }
        let mind = FakeMind([.pause(.milliseconds(300)), .text("wait 1\n")], [.answer("Done.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Spotify and then", isMeant: true), .speaking)
        await pause(0.4)
        #expect(world.state.steps.isEmpty)
        await pilot.stop()
    }

    @Test func aNoStopsItAtTheLastMoment() async {
        let world = world(), log = Log()
        let mind = FakeMind([.answer("Okay.")])
        let pilot = pilot(mind, world, log)
        await pilot.hear(Spoken("open Spotify", isMeant: true), .speaking)
        await pilot.hear(Spoken("open Spotify no wait", isMeant: true), .speaking)
        await pause(0.3)
        #expect(world.state.steps.isEmpty)
        await pilot.stop()
    }
}
