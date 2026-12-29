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
        var sees = false, refuses = false, starts = true
        var access: Welcome.Access {
            .init(has: { [self] in has.contains($0) }, ask: { [self] in asked.append("\($0)\($1 ? " again" : "")") }, seesAfterReopening: { await self.sees },
                  reopen: { [self] in asked.append("reopen"); return starts }, showImage: { [self] in asked.append("image") }, earsRefused: { [self] in refuses })
        }
    }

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
        mac.sees = true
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
        (mac.has, mac.sees) = ([.hands], true)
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

    /// It would come back at every start, and nobody could talk to Volaire while it is open.
    @Test func whoClosesTheLastPageIsThroughToo() {
        for isAlreadyThere in [false, true] {
            let name = "volaire.test.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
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
        welcome.skip()
        #expect(welcome.page == .hello)
        welcome.go()
        for step in [Welcome.Step.hands, .eyes, .mind] {
            welcome.skip()
            #expect(welcome.page == .need(step) && welcome.words.second == nil)
            mac.has.insert(step)
            welcome.refresh()
        }
        // The Mac may have said no already.
        mac.refuses = true
        welcome.refresh()
        #expect(welcome.earsRefused && welcome.words.button == "Open Settings")
        welcome.skip()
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
        let name = "volaire.test.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defaults.set(true, forKey: "voice")
        defer { defaults.removePersistentDomain(forName: name) }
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
        let name = "volaire.test.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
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
