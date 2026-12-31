import AppKit
import Testing
@testable import Volaire
import VolaireTransport
@testable import VolaireLive
import VolaireVoice

/// The first launch.
@MainActor struct WelcomeTests {
    /// What the Mac allows, and what was asked of it.
    @MainActor private final class Mac {
        var has: Set<Welcome.Step> = []
        var asked: [String] = []
        /// What a copy that opens now would have.
        var next: Set<Welcome.Step>? = []
        var refuses = false, starts = true, isLimited = false, lists = Lists()
        func leave() { asked.append("leave") }
        var access: Welcome.Access {
            .init(has: { [self] in has.contains($0) }, ask: { [self] in asked.append("\($0)\($1 ? " again" : "")") }, hasAfterReopening: { await self.next }, isLimited: { [self] in isLimited },
                  leaveList: { await self.leave() }, lists: lists, reopen: { [self] in asked.append("reopen"); return starts }, showImage: { [self] in asked.append("image") }, earsRefused: { [self] in refuses })
        }
    }

    private static let quick = Duration.milliseconds(20)

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition(), "waited in line \(line)")
    }

    @Test func oneThingAfterTheOther() {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        var fronts = 0, ready = 0
        (welcome.gotOn, welcome.whenReady) = ({ fronts += 1 }, { ready += 1 })
        #expect(welcome.page == .hello && welcome.passed == 0)
        welcome.go()
        for (index, step) in Welcome.Step.allCases.enumerated() {
            #expect(welcome.page == .need(step) && welcome.passed == index && ready == 0)
            welcome.go()
            // Asking is not having.
            #expect(welcome.page == .need(step))
            mac.has.insert(step)
            welcome.refresh()
            #expect(fronts == index + 1)
        }
        #expect(welcome.page == .ready && welcome.passed == 4 && ready == 1)
        #expect(mac.asked == ["hands", "eyes", "mind", "ears"])
    }

    @Test func theSecondClickLeadsToTheList() {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        welcome.go()
        let first = welcome.words
        for _ in 0..<3 { welcome.go() }
        #expect(mac.asked == ["hands", "hands again", "hands again"])
        #expect(welcome.words.button != first.button && welcome.words.title == first.title)
    }

    /// macOS quits an app when it gets to see the screen.
    @Test func afterARestartItGoesOnWhereItWas() {
        let mac = Mac()
        mac.has = [.hands, .eyes]
        #expect(Welcome(hears: true, access: mac.access).page == .need(.mind))
        // What was taken away meanwhile comes first.
        mac.has = [.eyes, .mind]
        #expect(Welcome(hears: true, access: mac.access).page == .need(.hands))
    }

    @Test func itAsksToReopenOnlyOnceTheScreenIsAllowed() async throws {
        let mac = Mac()
        mac.has = [.hands]
        let welcome = Welcome(hears: true, access: mac.access)
        welcome.start()
        defer { welcome.stop() }
        welcome.go()
        try await Task.sleep(for: .milliseconds(60))
        #expect(!welcome.mustReopen && mac.asked == ["eyes"])
        mac.next = [.hands, .eyes]
        try await until { welcome.mustReopen }
        // The new copy does not start, so there has to be another try.
        mac.starts = false
        welcome.go()
        #expect(welcome.isReopening && welcome.words.button.isEmpty)
        try await until { !welcome.isReopening }
        #expect(mac.asked == ["eyes", "reopen"] && welcome.page == .need(.eyes) && welcome.words.button == "Reopen Volaire")
        // Two new copies would close each other, whatever is clicked meanwhile.
        mac.starts = true
        for _ in 0..<3 { welcome.go() }
        try await Task.sleep(for: .milliseconds(60))
        welcome.go()
        try await Task.sleep(for: .milliseconds(60))
        #expect(mac.asked == ["eyes", "reopen", "reopen"] && welcome.isReopening)
    }

    /// The new copy starts and dies.
    @Test func itDoesNotWaitForeverForTheNewCopy() async throws {
        let mac = Mac()
        (mac.has, mac.next) = ([.hands], [.hands, .eyes])
        let welcome = Welcome(hears: true, access: mac.access)
        welcome.patience = .milliseconds(30)
        welcome.start()
        defer { welcome.stop() }
        welcome.go()
        try await until { welcome.mustReopen }
        welcome.go()
        #expect(welcome.isReopening)
        try await until { !welcome.isReopening }
        welcome.go()
        try await until { mac.asked == ["eyes", "reopen", "reopen"] }
    }

    /// macOS tells a running app about its hands, but that can get lost. Then the setup waited for ever.
    @Test func handsThatOnlyANewCopyHas() async throws {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        welcome.delay = Self.quick
        welcome.go()
        welcome.start()
        defer { welcome.stop() }
        // Nobody has asked for them so far.
        mac.next = [.hands]
        try await Task.sleep(for: .milliseconds(60))
        #expect(!welcome.mustReopen)
        welcome.go()
        try await until { welcome.mustReopen }
        #expect(welcome.page == .need(.hands) && welcome.words.button == "Reopen Volaire" && welcome.words.second == nil)
        welcome.go()
        try await until { mac.asked == ["hands", "reopen"] }
        #expect(welcome.isReopening)
    }

    /// Nearly always this copy hears of it a moment after the new one would.
    @Test func itDoesNotReopenWithoutNeed() async throws {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        welcome.delay = .milliseconds(150)
        for _ in 0..<2 { welcome.go() }
        welcome.start()
        defer { welcome.stop() }
        mac.next = [.hands]
        try await Task.sleep(for: .milliseconds(50))
        mac.has = [.hands]
        try await until { welcome.page == .need(.eyes) }
        try await Task.sleep(for: .milliseconds(250))
        #expect(!welcome.mustReopen && welcome.words.button == "Allow Screen Recording")
    }

    /// The list says "on" for a copy with another signature, and macOS says no to this one.
    @Test func whoIsStuckCanStartOver() async throws {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        (welcome.stuckAfter, welcome.patience) = (.milliseconds(700), Self.quick)
        for _ in 0..<2 { welcome.go() }
        welcome.start()
        defer { welcome.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!welcome.isStuck && welcome.words.second == nil)
        // Too early, so nothing happens.
        welcome.goAnotherWay()
        #expect(!welcome.isReopening && mac.asked == ["hands"])
        try await until { welcome.isStuck }
        #expect(welcome.words.second == "Start over" && welcome.words.text.contains("on already"))
        for _ in 0..<3 { welcome.goAnotherWay() }
        #expect(welcome.isReopening && welcome.words.button.isEmpty)
        try await until { mac.asked == ["hands", "leave", "reopen"] }
        // The new copy has not come, so there is another try.
        try await until { !welcome.isReopening }
        #expect(welcome.page == .need(.hands) && welcome.words.second == "Start over")
    }

    /// They find the switch just as the button to start over appears, and click it as well. What they have allowed must not go.
    @Test func startingOverLeavesWhatWorks() async throws {
        for (hears, next) in [(true, [.hands]), (false, [.hands]), (false, nil)] as [(Bool, Set<Welcome.Step>?)] {
            let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
            (welcome.stuckAfter, welcome.patience, welcome.delay) = (.zero, Self.quick, .seconds(60))
            for _ in 0..<2 { welcome.go() }
            welcome.start()
            defer { welcome.stop() }
            try await until { welcome.isStuck }
            // This copy hears of it, or only a new one would, or nobody could say.
            mac.next = next
            if hears { mac.has = [.hands] }
            welcome.goAnotherWay()
            try await Task.sleep(for: .milliseconds(150))
            #expect(mac.asked == (hears ? ["hands"] : ["hands", "reopen"]))
            #expect(welcome.page == .need(hears ? .eyes : .hands))
        }
    }

    /// Looking with another copy takes time, but the window goes on as soon as this one knows.
    @Test func itGoesOnAtOnce() async throws {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        welcome.delay = .seconds(60)
        for _ in 0..<2 { welcome.go() }
        mac.next = [.hands]
        welcome.start()
        defer { welcome.stop() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(!welcome.mustReopen && welcome.page == .need(.hands))
        mac.has = [.hands]
        try await until { welcome.page == .need(.eyes) }
        // Taken away again, it begins anew and does not say that it has them.
        mac.has = []
        mac.next = []
        welcome.refresh()
        #expect(welcome.page == .need(.hands) && !welcome.mustReopen && !welcome.isStuck)
    }

    /// Only a clear no may cost an entry in the list.
    @Test func onlyAClearNoCounts() throws {
        for text in ["", "Accessibility=false", "Accessibility=false ScreenRecording=false", "dyld: Library not loaded"] { #expect(Grant.Answer(text) == nil, "\(text)") }
        let no = try #require(Grant.Answer("Accessibility=false ScreenRecording=false SomeApps=false\n"))
        #expect(no.refuses(.hands) && no.refuses(.eyes) && no.allowed.isEmpty)
        let some = try #require(Grant.Answer("Accessibility=false ScreenRecording=true SomeApps=true\n"))
        #expect(!some.refuses(.hands) && !some.refuses(.eyes) && some.allowed == [.eyes])
        let all = try #require(Grant.Answer("Accessibility=true ScreenRecording=false SomeApps=true\n"))
        #expect(!all.refuses(.hands) && all.refuses(.eyes) && all.allowed == [.hands])
    }

    /// A list by a name that does not exist cannot be found.
    @Test func itCallsTheListsWhatTheMacCallsThem() {
        func system(_ major: Int, _ minor: Int) -> OperatingSystemVersion { .init(majorVersion: major, minorVersion: minor, patchVersion: 1) }
        let words: [String: Any] = [
            "en": ["ACCESSIBILITY": "Device Control and Data Access", "SCREENANDAUDIOCAPTURE": "Screen & System Audio Recording", "MICROPHONE": "Microphone"],
            "tr": ["ACCESSIBILITY": "Aygıt Denetimi ve Veri Erişimi", "SCREENANDAUDIOCAPTURE": "Ekran ve Sistem Sesi Kaydı"], "LocProvenance": 1]
        let turkish = Lists(system(27, 2), words: words, languages: ["tr-TR", "en-TR"])
        #expect(turkish.hands == "Aygıt Denetimi ve Veri Erişimi" && turkish.eyes == "Ekran ve Sistem Sesi Kaydı" && turkish.ears == "Microphone" && turkish.everything == nil)
        #expect(Lists(system(27, 2), words: words, languages: ["en-TR"]).hands == "Device Control and Data Access")
        // Without its words there are still the names of each macOS.
        #expect(Lists(system(15, 5), words: [:], languages: ["en"]) == Lists())
        #expect(Lists(system(27, 0), words: [:], languages: ["en"]).hands == "Device Control and Data Access")
        let split = Lists(system(27, 3), words: [:], languages: ["en"])
        #expect(split.hands == "System & App Protection Override" && split.everything == "Override System Protections")

        let mac = Mac()
        mac.lists = turkish
        let welcome = Welcome(hears: true, access: mac.access)
        for _ in 0..<2 { welcome.go() }
        #expect(welcome.words.note == "Privacy & Security → Aygıt Denetimi ve Veri Erişimi")
        mac.has = [.hands]
        welcome.refresh()
        welcome.go()
        #expect(welcome.words.note == "Privacy & Security → Ekran ve Sistem Sesi Kaydı")
    }

    /// Since macOS 27.3 the user puts the app on the list by hand and can keep it to some apps.
    @Test func onNewerSystemsItSaysHowToGetOnTheList() {
        let mac = Mac()
        mac.lists.everything = "Override System Protections"
        let welcome = Welcome(hears: true, access: mac.access)
        for _ in 0..<2 { welcome.go() }
        #expect(welcome.words.text.contains("Click +") && welcome.words.text.contains("“Override System Protections”"))
        mac.isLimited = true
        #expect(welcome.words.text.contains("some apps only") && welcome.words.text.contains("“Override System Protections”"))
    }

    /// It would come back at every start, and nobody could talk to Volaire while it is open.
    @Test func whoClosesTheLastPageIsThroughToo() {
        for isAlreadyThere in [false, true] {
            let defaults = Slate()
            let mac = Mac(), desktop = Desktop(studio: Studio(connection: FictionalPlan()), mind: { _ in AsyncThrowingStream { $0.finish() } })
            desktop.defaults = defaults
            mac.has = [.hands, .eyes, .mind]
            if isAlreadyThere { mac.has.insert(.ears) }
            let welcome = Welcome(hears: true, access: mac.access)
            desktop.begin(welcome, in: nil)
            #expect(defaults.bool(forKey: "welcomed") == isAlreadyThere)
            mac.has.insert(.ears)
            welcome.refresh()
            #expect(welcome.page == .ready && defaults.bool(forKey: "welcomed"))
        }
    }

    /// Until an older copy has gone, the shortcut may still be with that one.
    @Test func itNamesOnlyKeysThatWork() {
        var keys: String? = nil
        let mac = Mac()
        mac.has = [.hands, .eyes, .mind]
        let welcome = Welcome(hears: false, keys: { keys }, access: mac.access)
        #expect(welcome.page == .ready && welcome.words.text.contains("menu bar"))
        keys = "⌥⇧Space"
        #expect(welcome.words.text.contains("⌥⇧Space") && !welcome.words.text.contains("menu bar"))
    }

    @Test func onlyTheOlderCopyHasToGo() {
        let first = Date(timeIntervalSince1970: 100), second = Date(timeIntervalSince1970: 101)
        #expect(AppDelegate.isOlder((first, 9), than: (second, 5)) && !AppDelegate.isOlder((second, 5), than: (first, 9)))
        // Never both, even if they start at the same moment.
        #expect(AppDelegate.isOlder((first, 5), than: (first, 9)) && !AppDelegate.isOlder((first, 9), than: (first, 5)))
        // One that was started without macOS has no date.
        #expect(AppDelegate.isOlder((nil, 9), than: (second, 5)) && AppDelegate.isOlder((first, 5), than: (nil, 9)))
    }

    @Test func onlyTheEarsCanWait() {
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        welcome.goAnotherWay()
        #expect(welcome.page == .hello)
        welcome.go()
        for step in [Welcome.Step.hands, .eyes, .mind] {
            welcome.goAnotherWay()
            #expect(welcome.page == .need(step) && welcome.words.second == nil)
            mac.has.insert(step)
            welcome.refresh()
        }
        // The Mac may have said no already.
        mac.refuses = true
        welcome.refresh()
        #expect(welcome.earsRefused && welcome.words.button == "Open Settings")
        welcome.goAnotherWay()
        #expect(welcome.page == .ready && !welcome.done.contains(.ears))
        // Then it must not say that it listens.
        #expect(!welcome.words.note.contains("listens"))
    }

    @Test func anOlderMacIsNotAskedForEars() {
        let mac = Mac(), welcome = Welcome(hears: false, access: mac.access)
        #expect(!welcome.words.text.contains("ears"))
        welcome.go()
        mac.has = [.hands, .eyes, .mind]
        welcome.refresh()
        #expect(welcome.page == .ready && welcome.passed == 3)
    }

    @Test func fromTheDiskImageItOnlyShowsTheWay() {
        let mac = Mac()
        mac.has = [.hands, .eyes, .mind, .ears]
        let welcome = Welcome(hears: true, isAstray: true, access: mac.access)
        welcome.go()
        #expect(welcome.page == .astray && mac.asked == ["image"])
        #expect(Welcome.isAstray(URL(filePath: "/private/var/folders/x/T/AppTranslocation/6F/d/Volaire.app")))
        #expect(!Welcome.isAstray(URL(filePath: "/Applications/Volaire.app")))
        // Another drive, which can be written to or is not there.
        #expect(!Welcome.isAstray(URL(filePath: "/Volumes/Work \(UUID())/Volaire.app")))
    }

    @Test func whoHasEverythingNeverSeesIt() {
        func isDue(_ was: Bool, _ has: [Bool], begun: Bool = false, astray: Bool = false) -> Bool { Welcome.isDue(wasThrough: was, hasBegun: begun, isAstray: astray, hands: has[0], eyes: has[1], hasSignIn: has[2]) }
        #expect(!isDue(false, [true, true, true]))
        for missing in 0..<3 {
            var has = [true, true, true]
            has[missing] = false
            #expect(isDue(false, has))
            // The panel says what is missing to those who know Volaire.
            #expect(!isDue(true, has))
        }
        #expect(isDue(true, [true, true, true], astray: true))
        // With an old sign-in nothing is missing after the restart for the screen, but the ears and the end are still to come.
        #expect(isDue(false, [true, true, true], begun: true) && !isDue(true, [true, true, true], begun: true))
    }

    /// Signing in must not open the microphone behind the welcome, even if it was on in an earlier life.
    @Test func nobodyIsHeardBeforeTheEnd() async throws {
        let defaults = Slate()
        defaults.set(true, forKey: "voice")
        var opened = 0
        let voice = Voice(defaults: defaults, othersSound: { OtherSound() }, reader: { nil }, ear: { opened += 1; throw VoiceIssue.microphone })
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), desktop = Desktop(studio: studio, voice: voice, mind: { _ in AsyncThrowingStream { $0.finish() } })
        desktop.defaults = defaults
        let mac = Mac(), welcome = Welcome(hears: true, access: mac.access)
        desktop.begin(welcome, in: nil)
        studio.signIn()
        try await until { studio.signedIn }
        desktop.attend()
        desktop.summon()
        try await Task.sleep(for: .milliseconds(100))
        #expect(voice.wanted && voice.state == .off && opened == 0 && !desktop.panelVisible)
    }

    /// Whoever takes off and closes the lid must not be heard, but it listens when they are back.
    @Test func theMicrophoneWaitsForSomebodyToSeeIt() async throws {
        let defaults = Slate()
        var opened = 0
        let voice = Voice(defaults: defaults, othersSound: { OtherSound() }, reader: { nil }, ear: { opened += 1; throw VoiceIssue.microphone })
        voice.pauses = []
        voice.away(true)
        voice.toggle()
        try await Task.sleep(for: .milliseconds(100))
        #expect(voice.wanted && voice.state == .off && opened == 0 && defaults.bool(forKey: "voice"))
        guard Voice.isPossible else { return }
        voice.away(false)
        try await until { voice.state != .off }
        voice.close()
    }

    @Test func thePlaneFliesForward() {
        for count in 3...4 {
            let route = Route(stops: count), places = (0...count).map { route.place(passed: $0) }
            #expect(zip(places, places.dropFirst()).allSatisfy { $0 < $1 } && places[0] > 0 && places[count] < 1)
            for (index, stop) in route.stops.enumerated() {
                // Always between the stop it has passed and the next one, and never on top of either.
                #expect(route.point(places[index]).at.x < stop.x - 40 && route.point(places[index + 1]).at.x > stop.x + 40)
            }
            #expect(route.point(1).at.x > WelcomeWindow.size.width + 40)
        }
    }
}
