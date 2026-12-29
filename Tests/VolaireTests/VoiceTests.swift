import CoreGraphics
import CoreVideo
import Foundation
import Testing
import VolaireTransport
import os
@testable import Volaire
@testable import VolaireLive
@testable import VolaireVoice

/// Speech on its way from the microphone to the pilot, without either.
@MainActor @Suite(.timeLimit(.minutes(1))) struct VoiceTests {
    private func session(_ replies: [String], world: StillWorld = StillWorld()) async throws -> (live: LiveSession, asked: Asked) {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), asked = Asked(replies)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        return (LiveSession(studio: studio, world: world, mind: asked.mind, reading: 0), asked)
    }

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition(), "waited in line \(line)")
    }

    /// Replies in order, and what each request said.
    private final class Asked: Sendable {
        private let state: OSAllocatedUnfairLock<(left: [String], words: [String])>
        init(_ replies: [String]) { state = OSAllocatedUnfairLock(initialState: (replies, [])) }
        var words: [String] { state.withLock { $0.words } }
        var mind: Mind {
            { [state] request in
                let said = request.fresh.compactMap { item in
                    if case .user(let parts) = item, case .text(let text)? = parts.first, !text.hasPrefix("The Mac now") { text } else { nil }
                }
                let reply = state.withLock { state in
                    state.words.append(said.joined(separator: "\n"))
                    return state.left.isEmpty ? "done checked" : state.left.removeFirst()
                }
                return AsyncThrowingStream { sink in
                    sink.yield(.call(id: UUID().uuidString))
                    sink.yield(.commands(reply + "\n"))
                    sink.yield(.finished(LiveUsage()))
                    sink.finish()
                }
            }
        }
    }

    // MARK: The session

    @Test func aSpokenRequestStartsBeforeItEnds() async throws {
        let world = StillWorld(), (live, asked) = try await session(["open Notes", "click 10,10 Open"], world: world)
        var spoken = 0
        var sure = false
        live.spoken = { (spoken, sure) = (spoken + 1, $0) }
        live.hear(.began)
        live.hear(.words("Open Notes"))
        #expect(!live.running)
        live.hear(.words("Open Notes and"))
        #expect(live.running && live.status == "Listening…" && spoken == 1 && !sure)
        try await until { world.steps == [.open("Notes")] }
        live.hear(.words("Open Notes and press open"))
        live.hear(.paused(Words("Open Notes and press Open.", other: "Open notes and press open it.")))
        #expect(live.request == "Open Notes and press Open.")
        try await until { asked.words.count == 2 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(world.steps.count == 1)
        live.hear(.ended(Words("Open Notes and press Open.", other: "Open notes and press open it.")))
        try await until { !live.running }
        #expect(live.phase == .finished && world.steps.count == 2 && spoken == 2 && sure)
        #expect(asked.words[0] == "Still speaking: “Open Notes and …”")
        #expect(asked.words[1] == "Spoken, now in full: “Open Notes and press Open.” Also heard as: “Open notes and press open it.”")
    }

    @Test func aShortRequestWaitsForItsPause() async throws {
        let (live, asked) = try await session([])
        live.hear(.words("Open Notes"))
        #expect(!live.running)
        live.hear(.paused(Words("Open Notes")))
        #expect(live.running)
        live.hear(.ended(Words("Open Notes")))
        try await until { !live.running }
        #expect(asked.words == ["Spoken: “Open Notes”"])
    }

    @Test func stopIsHeardAtThePauseAndNothingFollows() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 5\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("Stop"))
        #expect(live.running)
        live.hear(.paused(Words("Stop.")))
        #expect(live.phase == .stopped)
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.steps.count == 1 && asked.words.count == 1)
    }

    @Test func aCorrectionIsAddedToTheRequest() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 5\nclick 20,20 Open", "type yellow"], world: world)
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("No, make it yellow"))
        #expect(live.request == "make it blue")
        live.hear(.paused(Words("No, make it yellow.")))
        live.hear(.ended(Words("No, make it yellow.")))
        try await until { !live.running }
        #expect(live.request == "make it blue\nNo, make it yellow.")
        #expect(world.steps.last == .type("yellow"))
        #expect(asked.words[1] == "Spoken: “No, make it yellow.”")
    }

    @Test func aSoundWithoutWordsHoldsNothingButTheEnd() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 0.3\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        try await until { world.steps.count == 2 }
        try await Task.sleep(for: .milliseconds(400))
        #expect(live.running)
        live.hear(.nothing)
        try await until { !live.running }
        #expect(world.steps.count == 2 && asked.words.dropFirst().allSatisfy(\.isEmpty))
    }

    /// The pause that would settle the words takes a moment, and until then nobody wants it to go on.
    @Test func aNoHoldsTheWorkBeforeItsPause() async throws {
        let world = StillWorld(), (live, _) = try await session(["click 10,10 Open\nwait 0.3\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("no not"))
        try await Task.sleep(for: .milliseconds(700))
        #expect(world.steps.count == 1 && live.request == "go")
        live.hear(.nothing)
        try await until { !live.running }
        #expect(world.steps.count == 2)
    }

    /// Whom the words are for can be known before they are over, and then more of them happens at once.
    @Test func whatIsMeantForItNeedNotEnd() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 30", "type yellow"], world: world)
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        live.hear(.paused(Words("Make it yellow")))
        try await until { asked.words.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.steps.count == 1)
        live.meant()
        try await until { world.steps.last == .type("yellow") }
        #expect(live.running && live.request == "make it blue\nMake it yellow")
        live.hear(.ended(Words("Make it yellow")))
        try await until { !live.running }
        #expect(world.steps.count == 2)
    }

    @Test func aSpokenYesCountsOnlyWhereItCanOnlyBeTheUsers() async throws {
        let send = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]), buy = Target(app: "Shop", bundle: "test.shop", role: "AXButton", names: ["Buy now"])
        for (target, words, after, company, counts) in [
            (send, Words("Yes."), 1.0, false, true), (send, Words("evet", other: "Evet."), 1, false, true), (send, Words("okay", other: "OK"), 1, false, true),
            // It was said before anyone could have read the question, other sound is on, or it may have been the opposite.
            (send, Words("Yes."), -1, false, false), (send, Words("Yes."), 1, true, false), (send, Words("go ahead", other: "don't go ahead"), 1, false, false), (send, Words("evet", other: "hayır"), 1, false, false),
            (send, Words("Yes, send it.", mayBeNo: true), 1, false, false),
            // Anyone nearby can say it.
            (buy, Words("Yes."), 1, false, false),
        ] {
            let world = StillWorld()
            world.point(at: target)
            let (live, _) = try await session(["click 10,10 \(target.names[0])"], world: world)
            live.hasCompany = { company }
            live.submit("do it")
            try await until { if case .confirming = live.phase { true } else { false } }
            live.hear(.began, began: Date(timeIntervalSinceNow: after))
            live.hear(.paused(words))
            live.hear(.ended(words))
            if counts { try await until { !live.running } } else { try await Task.sleep(for: .milliseconds(60)) }
            #expect(world.steps.count == (counts ? 1 : 0) && live.hint.isEmpty == counts, "\(target.names) \(words) \(after) \(company)")
            live.stop()
        }
    }

    @Test func aYesThatCameTooEarlyDoesNotCountAndANoAlwaysDoes() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began, began: Date(timeIntervalSinceNow: -5))
        for words in ["Yes.", "Yes, send it!", "Go ahead", "Evet"] {
            live.hear(.paused(Words(words)))
            live.hear(.ended(Words(words)))
        }
        try await Task.sleep(for: .milliseconds(100))
        guard case .confirming = live.phase else { Issue.record("\(live.phase)"); return }
        #expect(!live.hint.isEmpty && world.steps.isEmpty)
        live.hear(.paused(Words("No.")))
        live.hear(.ended(Words("No.")))
        try await until { !live.running }
        #expect(world.steps.isEmpty)
        // The no has had its effect, so it is not said to the model as well.
        #expect(asked.words.allSatisfy { !$0.contains("No.") })
    }

    @Test func aSpokenYesDoesNotHoldUpWhatFollowsTheRealOne() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send\nwait 0.1\nscroll 50,50 down 100"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began)
        live.hear(.paused(Words("Yes.")))
        live.decide(true)
        live.hear(.ended(Words("Yes.")))
        try await until { !live.running }
        #expect(world.steps.count == 2)
        #expect(asked.words.allSatisfy { !$0.contains("Yes") })
    }

    @Test func aYesThatIsSaidWithTheClickChangesNothing() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send\nwait 0.1\nscroll 50,50 down 100"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began)
        live.decide(true)
        live.hear(.paused(Words("Yes.")))
        live.hear(.ended(Words("Yes.")))
        try await until { !live.running }
        #expect(world.steps.count == 2 && live.request == "send it")
        #expect(asked.words.allSatisfy { !$0.contains("Yes") })
    }

    @Test func whatFollowsANoIsHeardOut() async throws {
        for (next, stops) in [("No. The second one below it.", false), ("No. 20", false), ("No. Cancel that.", true)] {
            let world = StillWorld()
            world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
            let (live, asked) = try await session(["click 10,10 Send", "wait 0.1\nscroll 50,50 down 100"], world: world)
            live.submit("send it")
            try await until { if case .confirming = live.phase { true } else { false } }
            live.hear(.began)
            live.hear(.paused(Words("No.")))
            // Whoever goes on speaking holds the next step.
            live.hear(.words(next))
            try await Task.sleep(for: .milliseconds(400))
            #expect(world.steps.isEmpty, "\(next)")
            live.hear(.paused(Words(next)))
            live.hear(.ended(Words(next)))
            try await until { !live.running }
            #expect((live.phase == .stopped) == stops, "\(next)")
            #expect(asked.words.contains { $0.contains(next) } == !stops, "\(next)")
        }
    }

    @Test(arguments: [false, true]) func wordsThatWereNothingLeaveTheQuestionThere(theModelWasAsked: Bool) async throws {
        let (live, asked) = try await session(["ask Which of the two?"] + (theModelWasAsked ? ["wait 5"] : []))
        live.submit("open the report")
        try await until { live.phase == .asking }
        live.hear(.began)
        live.hear(.words("and then he said"))
        #expect(live.running && live.message.isEmpty)
        if theModelWasAsked { try await until { asked.words.count == 2 } }
        live.hear(.nothing)
        #expect(live.phase == .asking && live.message == "Which of the two?" && live.request == "open the report" && live.time != nil)
        live.hear(.began)
        live.hear(.paused(Words("The first one.")))
        live.hear(.ended(Words("The first one.")))
        try await until { live.phase == .finished }
        #expect(asked.words.contains { $0.contains("The first one.") })
    }

    @Test func aWholeRequestSurvivesTheWordsAfterItThatWereNothing() async throws {
        let (live, asked) = try await session(["done checked"])
        // Such as a sign-in that is still being picked up.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(100)) }
        live.hear(.began)
        live.hear(.paused(Words("Open Notes.")))
        live.hear(.ended(Words("Open Notes.")))
        for words in ["and then he said", "that it was fine"] {
            live.hear(.began)
            live.hear(.paused(Words(words)))
            live.hear(.nothing)
        }
        #expect(live.running && live.request == "Open Notes.")
        try await until { !live.running }
        #expect(live.phase == .finished && live.message == "checked")
        #expect(asked.words.contains { $0.contains("Open Notes.") } && asked.words.allSatisfy { !$0.contains("said") && !$0.contains("fine") })
    }

    @Test func aQuestionComesBackWhenTheWordsWereNothing() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, _) = try await session(["click 10,10 Send", "done checked"], world: world)
        var open: [Bool] = []
        live.confirming = { open.append($0) }
        live.submit("send it")
        var isAsking: Bool { if case .confirming = live.phase { true } else { false } }
        try await until { isAsking }
        let question = live.phase
        live.stepAside = { try? await Task.sleep(for: .milliseconds(150)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        #expect(!isAsking)
        live.hear(.nothing)
        try await until { isAsking }
        #expect(live.phase == question && live.request == "send it" && open == [true, false, true])
        #expect(world.steps.isEmpty)
        live.decide(true)
        try await until { !live.running }
        #expect(world.steps.count == 1 && live.phase == .finished)
    }

    @Test func aQuestionThatComesWhileSuchWordsAreOnTheirWayIsAsked() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["wait 0.3\nclick 10,10 Send", "done checked"], world: world)
        live.submit("send it")
        try await until { asked.words.count == 1 }
        live.stepAside = { try? await Task.sleep(for: .milliseconds(900)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        live.hear(.nothing)
        try await until { if case .confirming = live.phase { true } else { false } }
        #expect(world.steps.isEmpty && live.running)
        live.decide(false)
        live.stop()
    }

    @Test func aCorrectionThatWasTakenBackNeverArrives() async throws {
        let (live, asked) = try await session(["wait 0.6", "wait 0.6", "done checked"])
        live.submit("go")
        try await until { asked.words.count == 1 }
        // The words are still on their way when they turn out to be nothing.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(150)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        live.hear(.nothing)
        try await until { !live.running }
        #expect(live.phase == .finished && live.request == "go")
        #expect(asked.words.allSatisfy { !$0.contains("told") })
    }

    @Test func wordsThatWereNothingAtTheVeryEndLeaveTheAnswer() async throws {
        let (live, asked) = try await session(["done It is 42.", "wait 5"])
        live.submit("go")
        try await until { asked.words.count == 1 }
        live.stepAside = { try? await Task.sleep(for: .milliseconds(500)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        try await until { asked.words.count == 2 }
        #expect(live.running)
        live.hear(.nothing)
        try await until { !live.running }
        #expect(live.phase == .finished && live.message == "It is 42.", "\(live.phase) \(live.message)")
    }

    @Test func aTypedRequestMakesRoomForTheNextStop() async throws {
        let (live, _) = try await session(["wait 5", "wait 5"])
        live.submit("go")
        live.hear(.paused(Words("Stop")))
        #expect(live.phase == .stopped)
        // Music hides the end of that and the beginning of the next one.
        live.submit("go on")
        live.hear(.paused(Words("Stop")))
        #expect(live.phase == .stopped)
    }

    @Test func aStopAfterAPauseCountsAtTheEndOnly() async throws {
        let world = StillWorld(), (live, _) = try await session(["wait 5"], world: world)
        live.hear(.began)
        live.hear(.paused(Words("Open Notes.")))
        live.hear(.paused(Words("Open Notes. Stop.")))
        // “Stop before the second page” can still follow.
        #expect(live.running)
        live.hear(.ended(Words("Open Notes. Stop.")))
        #expect(live.phase == .stopped)
        // Nothing runs any more, so there is nothing to ask for either.
        live.hear(.began)
        live.hear(.paused(Words("Stop")))
        live.hear(.ended(Words("Stop")))
        #expect(!live.running && live.phase == .stopped)
        #expect(LiveSession.isStop(Words("Stock", other: "Stop."), after: []))
        #expect(!LiveSession.isStop(Words("Find a bus. Stop before choosing a seat."), after: [3]))
        #expect(LiveSession.isStop(Words("la la la stop"), after: [2, 3]) && !LiveSession.isStop(Words("la la la stop"), after: [2]))
    }

    @Test func thanksThatComeWordByWordStartNothing() async throws {
        let (live, asked) = try await session([])
        for event in [Heard.began, .words("Thank"), .words("Thank you"), .words("Thank you very"), .words("Thank you very much"), .paused(Words("Thank you very much.")), .ended(Words("Thank you very much."))] {
            live.hear(event)
            #expect(!live.running)
        }
        #expect(asked.words.isEmpty)
    }

    @Test func thanksAreNoRequest() async throws {
        let (live, asked) = try await session([])
        for event in [Heard.began, .words("Thank you very much"), .paused(Words("Thank you very much.")), .ended(Words("Thank you very much."))] { live.hear(event) }
        #expect(!live.running && asked.words.isEmpty)
    }

    @Test func wordsThatWereNothingLeaveNothingBehind() async throws {
        let (live, _) = try await session(["wait 1"])
        live.hear(.began)
        live.hear(.words("so I told"))
        #expect(live.running)
        live.hear(.nothing)
        #expect(live.phase == .idle && live.request.isEmpty)
    }

    @Test func typingTakesTheWordsBack() async throws {
        let (live, _) = try await session(["wait 1"])
        var changes: [Bool] = []
        live.changed = { changes.append($0) }
        live.hear(.words("so I told her"))
        #expect(live.running)
        live.unhear()
        #expect(live.phase == .idle && live.request.isEmpty && changes == [true, false])
        live.submit("something else")
        try await until { !live.running }
        #expect(live.phase == .finished)
    }

    @Test func wordsAfterTheEndAreANewRequest() async throws {
        let (live, asked) = try await session(["done one", "done two"])
        for words in ["First one", "Second one"] {
            live.hear(.began)
            live.hear(.paused(Words(words)))
            live.hear(.ended(Words(words)))
            try await until { !live.running }
            #expect(live.request == words)
        }
        #expect(asked.words == ["Spoken: “First one”", "Spoken: “Second one”"])
        #expect(live.message == "two")
    }

    @Test func wordsWithOneMeaningAreKnownHoweverTheyAreWritten() {
        for text in ["stop", "Stop.", " Stop, stop! ", "Never mind.", "Dur!", "İptal", "Vazgeç.", "cancel that", "wait, stop", "No no no stop!", "okay stop it please", "Volaire, stop.", "Stop, Volaire.", "Hey Volaire, stop", "stop stop stop", "Stop everything.", "hayır dur", "Tamam, dur artık"] { #expect(LiveSession.isStop(text), "\(text)") }
        for text in ["Stop before choosing a seat", "Don't stop", "durum", "", "cancel my order", "wait", "no", "hold on", "stop there and click it", "stop the music", "bekle", "hayır", "okay please"] { #expect(!LiveSession.isStop(text), "\(text)") }
        for text in ["No.", "Don’t", "No, don't.", "Hayır"] { #expect(LiveSession.isNo(text), "\(text)") }
        for text in ["No, the other one", "yes", "nobody"] { #expect(!LiveSession.isNo(text), "\(text)") }
    }

    // MARK: The microphone

    private func voice(_ other: Bool = false, _ ear: @escaping @MainActor () throws -> any Ear) -> Voice {
        let name = "volaire.test.\(UUID().uuidString)"
        return Voice(defaults: UserDefaults(suiteName: name)!, othersSound: { OtherSound(playing: other ? ["com.spotify.client"] : []) }, reader: { nil }, ear: ear)
    }

    @Test func theUsersLanguagesAreHeardWithoutASetting() {
        let voice = voice { throw VoiceIssue.microphone }
        func one(_ name: String, _ ready: Bool = true) -> Voice.Language { .init(locale: Locale(identifier: name), ready: ready, used: false) }
        func used() -> [String] { voice.languages.filter(\.used).map(\.locale.identifier) }
        voice.arrange([one("tr_TR"), one("en_US")])
        #expect(used() == ["tr_TR", "en_US"] && voice.language?.identifier == "tr_TR")
        // One that the Mac has yet to load is offered, but not listened for.
        voice.arrange([one("tr_TR", false), one("en_US")])
        #expect(used() == ["en_US"] && voice.language?.identifier == "en_US" && voice.languages.count == 2)
        // More than three cost too much.
        voice.arrange([one("tr_TR"), one("en_US"), one("de_DE"), one("fr_FR")])
        #expect(used() == ["tr_TR", "en_US", "de_DE"])
        // What the user left out stays out.
        voice.choose(Locale(identifier: "en_US"))
        #expect(used() == ["tr_TR", "de_DE"])
        voice.arrange([one("tr_TR"), one("en_US"), one("de_DE")])
        #expect(used() == ["tr_TR", "de_DE"])
        // One always stays, and if the chosen ones are gone, another takes their place.
        voice.choose(Locale(identifier: "de_DE"))
        voice.choose(Locale(identifier: "tr_TR"))
        #expect(used() == ["tr_TR"])
        voice.arrange([one("tr_TR", false), one("en_US")])
        #expect(used() == ["en_US"])
    }

    @Test func theMicrophoneOpensOnlyOnceTheUserWantsVoice() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice { try FileEar([], silence: 60, opened: { opened.withLock { $0 += 1 } }) }
        voice.summon()
        #expect(voice.state == .off)
        voice.toggle()
        #expect(voice.state == .opening && voice.wanted)
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 1)
        voice.summon()
        #expect(voice.state == .on)
        voice.close()
        #expect(voice.state == .off && voice.wanted)
        voice.summon()
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 2)
        voice.toggle()
        #expect(voice.state == .off && !voice.wanted)
        voice.summon()
        #expect(voice.state == .off)
    }

    /// The wrong microphone would be for nothing again and again. But nobody is told twice, and listening goes on.
    @Test func aMicrophoneWithoutWordsIsMentionedOnce() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let voice = voice { try FileEar([], silence: 60) }
        voice.patience = 0.3
        voice.toggle()
        try await until { voice.doubt != nil }
        #expect(voice.state == .on)
        voice.close()
        // There is time to read it.
        #expect(voice.doubt != nil)
        voice.summon()
        try await until { voice.state == .on }
        try await Task.sleep(for: .milliseconds(800))
        #expect(voice.doubt == nil && voice.state == .on)
        voice.close()
    }

    /// Someone who has spoken into it before is only thinking.
    @Test func aMicrophoneThatBroughtWordsIsNotDoubted() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let name = "volaire.test.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        func opened() async throws -> Voice {
            let voice = Voice(defaults: defaults, othersSound: { OtherSound() }, reader: { nil }) { try FileEar([], silence: 60) }
            voice.patience = 0.3
            if voice.wanted { voice.summon() } else { voice.toggle() }
            try await until { voice.state == .on }
            return voice
        }
        let first = try await opened()
        try await until { first.doubt != nil }
        first.hear(.began)
        #expect(first.doubt != nil)
        first.hear(.words("Open Notes"))
        #expect(first.doubt == nil)
        first.close()
        let second = try await opened()
        try await Task.sleep(for: .milliseconds(800))
        #expect(second.doubt == nil && second.state == .on)
        second.close()
    }

    @Test func aMicrophoneThatFailsSaysSo() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let voice = voice { throw VoiceIssue.denied }
        voice.toggle()
        try await until { voice.state == .failed(.denied) }
        #expect(!voice.isOpen)
    }

    @Test func otherSoundIsNotTakenForTheUserUnlessTheyAskedForIt() async {
        for (other, addressed, expected) in [(true, true, true), (true, false, false), (false, false, true)] {
            let voice = voice(other) { throw VoiceIssue.microphone }
            var heard: [Heard] = []
            voice.heard = { heard.append($0) }
            if addressed { voice.addressed = .distantFuture }
            for event in [Heard.began, .words("play it louder"), .paused(Words("Play it louder")), .ended(Words("Play it louder"))] { voice.hear(event) }
            #expect(heard.contains(.ended(Words("Play it louder"))) == expected, "\(other) \(addressed)")
            #expect(voice.words.isEmpty)
            // The shortcut covers one request, and a clear stop always gets through.
            heard = []
            for event in [Heard.began, .words("Stop"), .paused(Words("Stop")), .ended(Words("Stop"))] { voice.hear(event) }
            #expect(heard.contains(.paused(Words("Stop"))))
            if other { #expect(!heard.contains(.began)) }
        }
    }

    @Test func aVideoThatTalksOnNeverBecomesARequest() {
        let voice = voice(true) { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        for line in ["Turn it off", "And delete the rest", "Thank you"] {
            for event in [Heard.began, .words(line), .paused(Words(line)), .ended(Words(line))] { voice.hear(event) }
        }
        #expect(heard.isEmpty && voice.words.isEmpty)
        // Someone says stop while it talks.
        voice.hear(.began)
        voice.hear(.paused(Words("and that is why")))
        voice.hear(.paused(Words("and that is why stop")))
        #expect(heard == [.paused(Words("Stop"))])
    }

    @Test func theShortcutCoversOnlyTheNextFewSeconds() {
        let voice = voice(true) { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.addressed = Date() - 1
        voice.hear(.began)
        #expect(heard.isEmpty && voice.ignores)
    }

    @Test func theShortcutDoesNotBringAlongWhatWasSaidBefore() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice(true) { try FileEar([], silence: 60, opened: { opened.withLock { $0 += 1 } }) }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.toggle()
        try await until { voice.state == .on }
        voice.addressed = .distantPast
        heard = []
        // A call goes on in the background, and the user wants to say something into it.
        for event in [Heard.began, .words("and I told her"), .paused(Words("and I told her"))] { voice.hear(event) }
        #expect(heard.isEmpty && voice.ignores)
        voice.summon()
        #expect(voice.state == .opening && !voice.ignores)
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 2)
        voice.hear(.began)
        voice.hear(.words("Make it yellow"))
        #expect(heard == [.ready, .began, .words("Make it yellow")])
        // Without words to keep out, the microphone just stays on.
        voice.summon()
        #expect(voice.state == .on)
        voice.close()
    }

    @Test func theStopKeyAlsoStopsWhatIsBeingSaid() async throws {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), voice = voice { throw VoiceIssue.microphone }, asked = Asked([])
        let desktop = Desktop(studio: studio, voice: voice, mind: asked.mind)
        studio.signIn()
        try await until { studio.signedIn }
        voice.hear(.began)
        voice.hear(.words("Delete the"))
        desktop.stop()
        for event in [Heard.words("Delete the old ones"), .paused(Words("Delete the old ones")), .ended(Words("Delete the old ones"))] { voice.hear(event) }
        #expect(!desktop.live.running && desktop.live.phase == .idle && desktop.goal.isEmpty)
    }

    @Test func theMicrophoneGoesOffWhenTheSignInCannotBePickedUp() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let plan = SavedPlan()
        plan.resumeWith = { try await Task.sleep(for: .milliseconds(600)); return nil }
        let voice = voice { try FileEar([], silence: 60) }
        let desktop = Desktop(studio: Studio(connection: plan), voice: voice)
        desktop.studio.resume()
        desktop.toggleVoice()
        #expect(voice.isOpen && desktop.usesLive)
        try await until { !desktop.studio.resuming }
        #expect(!desktop.usesLive && voice.state == .off)
        // The same when the user signs in again instead of waiting for it.
        plan.resumeWith = { throw PlanError.network }
        plan.connectWith = { try await Task.sleep(for: .seconds(30)); return [] }
        plan.saved = true
        desktop.studio.resume()
        try await until { desktop.studio.signInIssue != nil }
        desktop.toggleVoice()
        #expect(voice.isOpen && desktop.studio.resuming)
        desktop.studio.signIn()
        #expect(!desktop.usesLive && voice.state == .off)
        desktop.studio.stop()
    }

    @Test func closingTheMicrophoneGivesBackWhatWasSaid() {
        let voice = voice { throw VoiceIssue.microphone }
        var heard: [Heard] = [], left: [String] = []
        voice.heard = { heard.append($0) }
        voice.left = { left.append($0) }
        voice.hear(.began)
        voice.close()
        #expect(heard == [.began, .nothing] && left.isEmpty)
        for event in [Heard.began, .words("Move everything in Downloads"), .paused(Words("Move everything in Downloads."))] { voice.hear(event) }
        voice.close()
        // Someone who switches it off in the middle of a sentence may have thought better of it.
        #expect(heard.last == .nothing && left == ["Move everything in Downloads."])
        for event in [Heard.began, .words("Open")] { voice.hear(event) }
        voice.close()
        #expect(heard.last == .nothing && left.last == "Open")
        heard = []
        // The user started to type instead.
        for event in [Heard.began, .words("Open Notes")] { voice.hear(event) }
        voice.drop()
        voice.close()
        #expect(heard == [.began, .words("Open Notes")] && left.count == 2)
    }

    @Test func droppedWordsStayDroppedUntilSomeoneSpeaksAgain() {
        let voice = voice { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.hear(.began)
        voice.hear(.paused(Words("Open Notes")))
        voice.drop()
        voice.hear(.words("Open Notes and write"))
        #expect(voice.ignores && !voice.hearsCall)
        voice.hear(.ended(Words("Open Notes and write")))
        #expect(heard == [.began, .paused(Words("Open Notes"))])
        voice.hear(.began)
        voice.hear(.ended(Words("Again")))
        #expect(heard.last == .ended(Words("Again")))
    }
}
