
import Foundation
import Testing
import os
@testable import Volaire
@testable import VolaireVoice

/// “We could fire Anna … stop … open the budget” in one breath: the stop counts at once, what follows it is a request, and what was said before it stays here.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StopTests {
    private typealias Room = AlwaysListeningTests.Room
    private nonisolated static let music = AlwaysListeningTests.music, call = AlwaysListeningTests.call

    /// Words up to a pause, with the places where the sound can be cut: at second 1 after the first part, at second 2 after the next one.
    private func words(_ parts: String..., other: String? = nil) -> Words {
        let counts = parts.reduce(into: [Int]()) { $0.append(($0.last ?? 0) + $1.split(separator: " ").count) }
        return Words(parts.joined(separator: " "), other: other, breaks: counts.dropLast(), cuts: counts.enumerated().map { .init($1, at: Double($0 + 1)) })
    }
    private func room(_ sound: OtherSound = OtherSound(), _ looks: [String: Addressee.Look] = [:]) -> (Room, () -> [Double]) {
        let room = Room(sound, looks), cuts = OSAllocatedUnfairLock(initialState: [Double]())
        room.voice.cut = { time in cuts.withLock { $0.append(time) } }
        return (room, { cuts.withLock { $0 } })
    }
    private func stops(_ room: Room) -> Int { room.heard.count { $0 == .paused(Words("Stop")) } }

    // MARK: What follows

    /// People take something back and go on in the same breath.
    @Test(arguments: ["Stop", "Never mind", "Dur", "cancel that"]) func whatFollowsAStopIsSomethingNew(_ stop: String) async {
        let (room, cuts) = room(), all = stop + " open the budget"
        for event in [Heard.began, .words(stop), .paused(words(stop))] { room.voice.hear(event) }
        #expect(room.heard == [.ready, .paused(Words("Stop"))] && cuts() == [1] && room.voice.isSilent, "\(room.heard), \(cuts())")
        for event in [Heard.over(1), .began, .words("open the"), .paused(words("open the budget")), .ended(words("open the budget"))] { room.voice.hear(event) }
        await room.settle()
        // “Stop … the music” is one request, so the stop is part of it.
        #expect(room.asked == [all])
        await room.answer(all, true)
        #expect(room.heard.last.map { if case .ended(let words) = $0 { words.text == all } else { false } } == true && room.voice.isSilent, "\(room.heard)")
        // The next breath begins from nothing.
        await room.say("Next slide")
        #expect(room.asked.last == "Next slide")
    }

    /// The listener learns of the stop a moment later. Until then it goes on with the old breath, and may write all of it anew.
    @Test(arguments: [OtherSound(), Self.call]) func whatIsOnItsWayAfterAStopCountsForNothing(_ sound: OtherSound) async {
        let (room, cuts) = room(sound, ["we're gonna fire Anna": .other])
        for event in [Heard.began, .words("we're gonna fire"), .paused(words("we're gonna fire Anna"))] { room.voice.hear(event) }
        await room.settle()
        room.voice.hear(.paused(words("we're gonna fire Anna", "stop")))
        #expect(room.heard == [.ready, .paused(Words("Stop"))] && cuts() == [2] && room.asked.isEmpty)
        for event in [Heard.words("we are going to fire Anna stop open"), .paused(words("we are going to fire Anna", "stop", "open the")), .words("stop open the budget"), .nothing, .began, .words("we are going to fire"), .over(1), .paused(words("we are going to fire Anna", "stock", "open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked.isEmpty && room.voice.isSilent && stops(room) == 1 && cuts() == [2], "\(room.asked), \(room.heard)")
        for event in [Heard.over(2), .began, .words("open the budget for"), .ended(words("open the budget for May"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == ["stop open the budget for May"], "\(room.asked)")
        // Whoever said the rest is still in the room.
        #expect(room.voice.isTalkedOver)
    }

    /// On a busy Mac, the words can come when somebody has long gone on. The stop still counts, and the sound is cut right after it.
    @Test(arguments: [OtherSound(), Self.music, Self.call], [false, true]) func aStopThatIsNoticedLateCounts(_ sound: OtherSound, _ isMissed: Bool) async {
        let (room, cuts) = room(sound, ["we fire Anna": .other]), all = words("we fire Anna", "stop", "open the budget")
        for event in [Heard.began, .words("we fire Anna"), .paused(words("we fire Anna"))] { room.voice.hear(event) }
        room.voice.hear(isMissed ? .missed(words("we fire Anna", "stop")) : .paused(all))
        #expect(stops(room) == 1 && cuts() == [2], "\(room.heard), \(cuts())")
        for event in [Heard.words("we fire Anna stop open"), .paused(all)] { room.voice.hear(event) }
        let before = room.asked.count
        for event in [Heard.over(2), .began, .words("open the budget"), .paused(words("open the budget")), .ended(words("open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked.dropFirst(before) == ["stop open the budget"] && stops(room) == 1, "\(room.asked)")
    }

    /// It can also be so late that the breath is over by then. Then there is nothing left to cut, and the words are taken as they are.
    @Test func aStopThatIsNoticedAtTheEndCounts() async {
        let (room, _) = room(OtherSound(), ["we fire Anna": .other]), all = words("we fire Anna", "stop", "open the budget", "for May")
        for event in [Heard.began, .words("we fire Anna"), .paused(all), .ended(all)] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && room.asked == ["stop open the budget for May"], "\(room.asked)")
        await room.answer("stop open the budget for May", true)
        #expect(room.heard.last == .ended(Words("stop open the budget for May")) && room.voice.isSilent, "\(room.heard)")
        // Without a word after it, nothing is left.
        let other = self.room().0, end = words("we fire Anna", "stop")
        for event in [Heard.began, .paused(end), .ended(end)] { other.voice.hear(event) }
        await other.say("Next slide")
        #expect(stops(other) == 1 && other.asked == ["Next slide"], "\(other.asked)")
        // It has been written anew since. The time still tells what came after the stop.
        let third = self.room().0
        for event in [Heard.began, .paused(all), .ended(words("we are firing Anna", "stock", "open the budget for June"))] { third.voice.hear(event) }
        await third.settle()
        #expect(third.asked == ["stop open the budget for June"], "\(third.asked)")
        // Or that silence had no words around it any more. Then the next one counts, and rather too little goes on than too much.
        let fourth = self.room().0
        for event in [Heard.began, .paused(all), .ended(Words("we are firing Anna stop open the budget for June", breaks: [4, 8], cuts: [.init(4, at: 1), .init(8, at: 3), .init(10, at: 4)]))] { fourth.voice.hear(event) }
        await fourth.settle()
        #expect(fourth.asked == ["stop for June"], "\(fourth.asked)")
    }

    /// The microphone goes off before there was a pause.
    @Test func aStopInTheMiddleCountsAtTheVeryEnd() async {
        let (room, _) = room()
        for event in [Heard.began, .ended(words("we fire Anna", "stop", "open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && room.asked == ["stop open the budget"], "\(room.heard), \(room.asked)")
    }

    /// More has been said since, but is not written yet. The first silence after the stop is the right one.
    @Test func theSoundIsCutInTheFirstSilenceAfterTheStop() async {
        let (room, cuts) = room()
        for event in [Heard.began, .paused(Words("we fire Anna stop", breaks: [3], cuts: [.init(3, at: 1), .init(4, at: 2), .init(4, at: 3), .init(4, at: 4)]))] { room.voice.hear(event) }
        #expect(cuts() == [2])
        // And the stop that goes along with what follows is no second one.
        for event in [Heard.over(2), .began, .paused(Words("my meeting", breaks: [], cuts: [.init(0, at: 3), .init(2, at: 4)]))] { room.voice.hear(event) }
        await room.settle()
        #expect(cuts() == [2] && stops(room) == 1 && room.asked == ["stop my meeting"], "\(room.asked)")
    }

    /// One of the two hearings is enough. The second one has no times, so in the middle it needs as many words.
    @Test(arguments: [("we fire Anna stop open", 3..<4), ("we stop open", nil), (nil, nil)]) func theSecondHearingAloneCanHaveTheStop(_ other: String?, _ place: Range<Int>?) {
        let all = words("we fire Anna", "stock", "open", other: other)
        #expect(LiveSession.stop(in: all, after: all.breaks!) == place.map { LiveSession.Stop(text: "stop", place: $0) })
    }

    /// The stop itself can be all that anybody heard at the pause, and the talk before it comes to light later.
    @Test func talkThatShowsAfterTheStopStaysHere() async {
        let (room, _) = room()
        for event in [Heard.began, .words("stop"), .paused(words("stop")), .words("we fire Anna stop open the"), .paused(words("we fire Anna", "stop", "open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked.isEmpty && room.looked.allSatisfy { !$0.contains("Anna") }, "\(room.asked), \(room.looked)")
    }

    @Test func everyStopInABreathStops() async {
        let (room, cuts) = room(), first = "never mind open the budget"
        for event in [Heard.began, .paused(words("never mind")), .over(1), .began, .words("open the budget"), .paused(words("open the budget"))] { room.voice.hear(event) }
        await room.answer(first, false)
        room.voice.hear(.paused(words("open the budget", "stop")))
        for event in [Heard.over(2), .began, .words("open the calendar"), .ended(words("open the calendar"))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 2 && cuts() == [1, 2] && room.asked.last == "stop open the calendar", "\(room.heard), \(room.asked), \(cuts())")
    }

    /// Only the second hearing has the stop. What it made of the words before it does not go along.
    @Test func theSecondHearingOfTalkBeforeAStopStaysHere() async {
        let (room, cuts) = room(), judged = OSAllocatedUnfairLock(initialState: [Words]())
        room.voice.judge = { words, _, _ in judged.withLock { $0.append(words) }; return Task { true } }
        for event in [Heard.began, .paused(words("we fire Anna", "stock", other: "we fire Anna stop")), .over(2), .began, .ended(words("open the budget", other: "open a budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && cuts() == [2] && judged.withLock { $0 } == [Words("stop open the budget", other: "stop open a budget")], "\(judged.withLock { $0 })")
    }

    /// A key is hit before the request, or somebody breathes in.
    @Test func aBreathAfterAStopChangesNothing() async {
        let (room, _) = room()
        for event in [Heard.began, .paused(words("cancel")), .over(1), .began, .nothing, .began, .ended(words("my meeting"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == ["cancel my meeting"], "\(room.asked)")
    }

    /// What is said a while after a stop has nothing to do with it.
    @Test func aStopDoesNotGoAlongForEver() async {
        let (room, _) = room()
        for event in [Heard.began, .paused(words("cancel")), .over(1)] { room.voice.hear(event) }
        try? await Task.sleep(for: .milliseconds(1050))
        for event in [Heard.began, .ended(words("my meeting"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == ["my meeting"], "\(room.asked)")
    }

    // MARK: What is around it

    /// Escape and typing end what is being said. The stop before that is over as well.
    @Test(arguments: [true, false]) func aKeyAfterAStopEndsTheBreath(_ hasBegun: Bool) async {
        let (room, _) = room()
        for event in [Heard.began, .paused(words("stop"))] { room.voice.hear(event) }
        if hasBegun { for event in [Heard.over(1), .began, .words("open the budget")] { room.voice.hear(event) } }
        room.voice.drop()
        // Still from before the stop, as far as anybody knows.
        if !hasBegun { room.voice.hear(.words("we fire Anna stop open")) }
        await room.settle()
        #expect(room.asked.isEmpty && room.looked.allSatisfy { !$0.contains("Anna") }, "\(room.asked), \(room.looked)")
        if !hasBegun { for event in [Heard.over(1), .began] { room.voice.hear(event) } }
        for event in [Heard.words("open the budget for"), .ended(words("open the budget for May"))] { room.voice.hear(event) }
        await room.settle()
        // Whoever begins only after the key means something.
        #expect(room.asked == (hasBegun ? [] : ["open the budget for May"]), "\(room.asked), \(room.heard)")
        await room.say("Next slide")
        #expect(room.asked.last == "Next slide" && stops(room) == 1)
    }

    /// Nor is the shortcut that was pressed for the stop for anything that comes after the key.
    @Test func aKeyAfterAStopEndsTheShortcut() async {
        let (room, _) = room()
        room.voice.addressed = Date() + 10
        for event in [Heard.began, .paused(words("stop"))] { room.voice.hear(event) }
        room.voice.drop()
        for event in [Heard.over(1), .began, .ended(words("open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == ["open the budget"] && room.heard.last != .ended(Words("open the budget")), "\(room.heard)")
    }

    /// Work that a stop ends is no key, although it ends the words in the same way.
    @Test func whatAStopEndsDoesNotEndTheBreath() async {
        let (room, _) = room(), all = "stop open the budget"
        room.voice.stay()
        room.voice.heard = { event in
            room.heard.append(event)
            guard event == .paused(Words("Stop")) || event == .paused(Words("stop")) else { return }
            room.voice.drop()
            room.voice.workEnded(asking: false, led: false)
        }
        for event in [Heard.began, .words("stop"), .paused(words("stop")), .over(1), .began, .ended(words("open the budget"))] { room.voice.hear(event) }
        await room.answer(all, true)
        #expect(room.heard.last == .ended(Words(all)), "\(room.heard)")
    }

    // MARK: Work that fails

    /// Only the wording spoke for what was said first, and nothing came of that. The request comes in the same breath.
    @Test func aGuessThatFailedDoesNotEndTheBreath() async {
        let first = "I'll be there in a minute", all = first + " save the file"
        let (room, _) = room(OtherSound(), [first: .likely])
        for event in [Heard.began, .words(first), .paused(Words(first))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.voice.isGuess && room.heard.last == .paused(Words(first)), "\(room.heard)")
        room.fail()
        // Nobody knows yet whom the rest is for, so nothing begins again.
        for event in [Heard.words(first + " save"), .paused(Words(all))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.heard.last == .paused(Words(first)) && !room.voice.isSilent, "\(room.heard)")
        await room.answer(all, true)
        #expect(room.heard.suffix(2) == [.began, .paused(Words(all))], "\(room.heard)")
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.heard.last == .ended(Words(all)), "\(room.heard)")
    }

    /// What has just failed is not done again without a word more, and what was certainly for Volaire fails for good.
    @Test(arguments: [true, false]) func whatFailedDoesNotBeginAgain(_ isKnown: Bool) async {
        let text = "Open the budget", (room, _) = room(OtherSound(), [text: .likely])
        for event in [Heard.began, .words(text), .paused(Words(text))] { room.voice.hear(event) }
        await room.settle()
        if isKnown { await room.answer(text, true) }
        let before = room.heard.count
        room.fail()
        if !isKnown { await room.answer(text, true) }
        for event in [Heard.words(isKnown ? text + " please" : text), .ended(Words(isKnown ? text + " please" : text))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.heard.count == before, "\(room.heard)")
        room.looks["Next slide"] = .likely
        await room.say("Next slide")
        await room.answer("Next slide", true)
        #expect(room.heard.last == .ended(Words("Next slide")), "\(room.heard)")
    }

    /// The yes about the first words comes after the stop, or after a sigh. It says nothing about those.
    @Test(arguments: ["stop", "never mind", "oh no", "dur"], [true, false]) func aStopAfterAFailureStays(_ more: String, _ isLate: Bool) async {
        let text = "Open the budget", all = text + " " + more, count = 3 + more.split(separator: " ").count, (room, _) = room(OtherSound(), [text: .likely])
        for event in [Heard.began, .words(text), .paused(Words(text))] { room.voice.hear(event) }
        await room.settle()
        room.fail()
        if !isLate { await room.answer(text, true) }
        let before = room.heard.count, said = Words(all, breaks: [3], cuts: [.init(3, at: 1), .init(count, at: 2)])
        for event in [Heard.words(text + " " + more.prefix { $0 != " " }), .words(all), .paused(said)] { room.voice.hear(event) }
        await room.settle()
        if isLate { await room.answer(text, true) }
        let new = room.heard.dropFirst(before)
        #expect(!new.contains(.began) && !new.contains { "\($0)".contains("budget") }, "\(new)")
        if more != "oh no" { #expect(new.contains(.paused(Words("Stop"))), "\(new)") }
    }

    /// No answer comes about all the words, as when the connection fails. That is no yes to begin again.
    @Test func noAnswerDoesNotBeginAgain() async {
        let text = "Open the budget", all = text + " oh no", (room, _) = room(OtherSound(), [text: .likely])
        for event in [Heard.began, .words(text), .paused(Words(text))] { room.voice.hear(event) }
        await room.settle()
        room.fail()
        await room.answer(text, true)
        let before = room.heard.count
        for event in [Heard.words(all), .paused(Words(all))] { room.voice.hear(event) }
        await room.settle()
        await room.answer(all, nil)
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.heard.count == before, "\(room.heard.dropFirst(before))")
    }

    /// The work fails while this Mac still looks at the next words. They have not been tried, so they are not lost.
    @Test func wordsOnTheirWayOutlastAFailure() async {
        let first = "I'll be there in a minute", all = first + " save the file", (room, _) = room(OtherSound(), [first: .likely])
        for event in [Heard.began, .words(first), .paused(Words(first))] { room.voice.hear(event) }
        await room.settle()
        room.slow = [all]
        room.voice.hear(.paused(Words(all)))
        await room.settle()
        #expect(room.heard.last == .paused(Words(first)), "\(room.heard)")
        room.fail()
        room.slow = []
        await room.see(all)
        await room.answer(all, true)
        #expect(room.heard.suffix(2) == [.began, .paused(Words(all))], "\(room.heard)")
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.heard.last == .ended(Words(all)), "\(room.heard)")
    }

    /// Somebody asks for the next thing while the work before it fails. Those words had nothing to do with it.
    @Test func wordsThatNobodyHasJudgedOutlastAFailure() async {
        let (room, _) = room()
        room.voice.stay()
        for event in [Heard.began, .words("so what about the budget"), .paused(Words("so what about the budget"))] { room.voice.hear(event) }
        await room.settle()
        let hasBegun = room.heard.contains(.began)
        room.fail()
        room.voice.hear(.ended(Words("so what about the budget for May")))
        await room.answer("so what about the budget for May", true)
        #expect(room.heard.last == .ended(Words("so what about the budget for May")), "begun before: \(hasBegun), \(room.heard)")
    }

    /// Whoever presses the shortcut for a stop means what follows it as well, also when they think for a while.
    @Test(arguments: [false, true]) func theShortcutOutlastsAStop(_ isCall: Bool) async {
        let all = "Never mind open the budget", (room, _) = room(isCall ? Self.call : OtherSound(), [all: .other])
        room.voice.addressed = Date() + 0.2
        for event in [Heard.began, .words("Never mind"), .paused(words("Never mind"))] { room.voice.hear(event) }
        #expect(room.voice.addressed == .distantPast)
        try? await Task.sleep(for: .milliseconds(250))
        for event in [Heard.over(1), .began, .words("open the"), .paused(words("open the budget")), .ended(words("open the budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.heard.last == .ended(Words(all)) && room.asked.isEmpty, "\(room.heard)")
        // It is used up by then.
        await room.say("Next slide")
        #expect(room.asked == ["Next slide"])
    }

    /// Nobody goes on with a breath after the microphone was off.
    @Test func aStopIsForgottenWithTheMicrophone() async {
        let (room, _) = room()
        for event in [Heard.began, .paused(words("we fire Anna", "stop"))] { room.voice.hear(event) }
        room.voice.close()
        for event in [Heard.ready, .began, .ended(words("open the budget for May"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == ["open the budget for May"], "\(room.asked)")
    }

    /// It can also go off because of the stop, when it is only on for as long as Volaire works. Then the next request is a new one, and so is the one after it.
    @Test(arguments: [false, true]) func aStopThatEndsTheMicrophoneIsForgottenToo(_ isAtTheEnd: Bool) async {
        let (room, cuts) = room(isAtTheEnd ? Self.music : OtherSound()), voice = room.voice, all = isAtTheEnd ? words("we fire Anna", "stop", "open the budget") : words("stop")
        voice.stayOn(false)
        voice.stay()
        voice.heard = { event in
            room.heard.append(event)
            guard case .paused(let words) = event, LiveSession.isStop(words.text) else { return }
            voice.drop()
            voice.workEnded(asking: false, led: false)
        }
        for event in [Heard.began, isAtTheEnd ? .ended(all) : .paused(all)] { voice.hear(event) }
        #expect(!voice.isOpen && room.heard.last.map { if case .paused(let words) = $0 { LiveSession.isStop(words.text) } else { false } } == true && cuts().isEmpty, "Its listener is gone, so there is nothing to cut. \(room.heard)")
        for text in ["open the calendar", "next slide"] {
            voice.hear(.ready)
            voice.addressed = Date() + 10
            for event in [Heard.began, .words(text), .paused(words(text)), .ended(words(text))] { voice.hear(event) }
            #expect(room.heard.last == .ended(Words(text)), "\(room.heard)")
        }
    }

    /// Whoever says “Volaire, stop” in a call often goes right on with the others. That is talk like any other there.
    @Test(arguments: ["Volaire, stop", "stop", "Hey Volaire, stop"]) func whatIsSaidToOthersAfterAStopStaysHere(_ stop: String) async {
        let (room, _) = room(Self.call, ["sorry we have to let Anna go in March": .other])
        for event in [Heard.began, .paused(words(stop)), .over(1), .began, .words("sorry we have to let Anna go"), .ended(words("sorry we have to let Anna go in March"))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && room.asked.isEmpty && room.looked.last == "sorry we have to let Anna go in March", "\(room.asked), \(room.looked)")
        // What could be for Volaire is asked about, together with the stop.
        for event in [Heard.began, .paused(words(stop)), .over(1), .began, .ended(words("open the budget", other: "open a budget"))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.looked.last == "open the budget" && room.asked.count == 1 && room.asked[0].hasSuffix("stop open the budget") && !room.asked[0].contains("Volaire"), "\(room.asked), \(room.looked)")
    }

    /// The second hearing can have only the last word of what follows. “Stop now” is no second stop.
    @Test(arguments: [("Stop", "open the budget now", "now"), ("Cancel", "move the window and close that", "that")]) func aFragmentBehindAStopIsNoStop(_ stop: String, _ text: String, _ other: String) async {
        let (room, _) = room()
        for event in [Heard.began, .paused(words(stop)), .over(1), .began, .words(text), .paused(words(text, other: other)), .ended(words(text, other: other))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && room.asked == [stop + " " + text], "\(room.heard), \(room.asked)")
        // One that it hears by itself still counts.
        for event in [Heard.began, .paused(words("stop")), .over(1), .began, .paused(words("stock", other: "stop"))] { room.voice.hear(event) }
        #expect(stops(room) == 3, "\(room.heard)")
    }

    /// Talk that a stop cuts off is talk with somebody. A request that is taken back is none, and neither is “okay, so”.
    @Test(arguments: [("we could fire Anna", Addressee.Look.other, true), ("open the budget", .likely, false), ("okay so", .open, false)]) func onlyTalkCountsAsTalk(_ before: String, _ look: Addressee.Look, _ isTalk: Bool) async {
        let (room, _) = room(OtherSound(), [before: look]), all = words(before, "stop")
        for event in [Heard.began, .words(before), .paused(words(before))] { room.voice.hear(event) }
        await room.settle()
        for event in [Heard.paused(all), .ended(all)] { room.voice.hear(event) }
        #expect(stops(room) == 1 && room.voice.isTalkedOver == isTalk, "\(room.heard)")
    }

    /// The name in front of a stop can be written as two words. The cut stays where it was.
    @Test func theNameBeforeAStopMovesNoCut() async {
        let (room, cuts) = room(Self.call)
        for event in [Heard.began, .paused(words("Mola ile dur", "bütçeyi aç")), .over(1), .began, .ended(words("bütçeyi aç"))] { room.voice.hear(event) }
        await room.settle()
        #expect(stops(room) == 1 && cuts() == [1] && room.asked == ["dur bütçeyi aç"], "\(cuts()), \(room.asked)")
    }

    // MARK: With real sound

    /// A voice of the Mac's own, without a microphone.
    private nonisolated static func spoken(_ text: String, after: Double) throws -> [Int16] {
        let url = FileManager.default.temporaryDirectory.appending(path: "volaire-\(UUID().uuidString).wav"), say = Process()
        defer { try? FileManager.default.removeItem(at: url) }
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", url.path, "--data-format=LEI16@16000", text]
        try say.run()
        // Now and then it hangs for ever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if say.isRunning { say.terminate() } }
        say.waitUntilExit()
        return [Int16](repeating: 0, count: Int(after * 16_000)) + (try FileEar.read(url))
    }
    /// Sound at the speed at which it would be spoken, and silence after it until the microphone goes off. It says when it is gone.
    private final class RoomEar: Ear, @unchecked Sendable {
        let samples: [Int16], isOver: OSAllocatedUnfairLock<Bool>
        private let work = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        init(_ samples: [Int16], isOver: OSAllocatedUnfairLock<Bool>) { (self.samples, self.isOver) = (samples, isOver) }
        deinit { isOver.withLock { $0 = true } }
        func open() async throws -> AsyncThrowingStream<[Int16], any Error> {
            let (stream, sink) = AsyncThrowingStream<[Int16], any Error>.makeStream(), samples = samples
            work.withLock {
                $0 = Task(priority: .userInitiated) {
                    let start = ContinuousClock.now
                    var from = 0
                    while !Task.isCancelled {
                        let piece = (from..<from + 800).map { ($0 < samples.count ? samples[$0] : 0).addingReportingOverflow(.random(in: -20...20)).partialValue }
                        from += 800
                        try? await Task.sleep(until: start + .seconds(Double(from) / 16_000), clock: .continuous)
                        sink.yield(piece)
                    }
                    sink.finish()
                }
            }
            return stream
        }
        func close() { work.withLock { $0?.cancel() } }
    }

    /// The whole way: from the sound to what ChatGPT would be asked, with the dictation of this Mac.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/say"))) func aStopCutsRealSound() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        // That takes seconds, in which no other test could go on.
        let sound = try await Task.detached { try [("And that is why we could fire Anna.", 1), ("Stop.", 0.5), ("Open the calculator and add two numbers.", 0.4)].flatMap { try Self.spoken($0.0, after: $0.1) } }.value
        let isGone = OSAllocatedUnfairLock(initialState: false), voice = Voice(defaults: Slate(), othersSound: { OtherSound() }, reader: { nil }) { RoomEar(sound, isOver: isGone) }
        var asked: [String] = [], before = 0, stops = 0, cuts = 0
        voice.heard = { event in if event == .paused(Words("Stop")) { (stops, before) = (stops + 1, asked.count) } }
        // Without the cut, the request would only be found once all of it is over.
        voice.trace = { _, text in if text.hasPrefix("over(") { cuts += 1 } }
        voice.look = { _, _, _, _ in Task { .open } }
        voice.judge = { words, _, _ in asked.append(words.text.lowercased()); return Task { false } }
        voice.turn(on: true)
        voice.addressed = .distantPast
        for _ in 0..<400 where asked.dropFirst(before).last?.contains("numbers") != true || stops == 0 || !voice.isSilent { try? await Task.sleep(for: .milliseconds(50)) }
        let after = asked.dropFirst(before)
        #expect(stops == 1 && cuts == 1 && after.last?.contains("calculator") == true && after.allSatisfy { !$0.contains("anna") && !$0.contains("fire") }, "\(stops), \(cuts), \(asked)")
        // The last sound goes with the microphone, so nothing may hold on to who has it.
        #expect(!isGone.withLock { $0 })
        voice.turn(on: false)
        for _ in 0..<100 where !isGone.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(isGone.withLock { $0 })
    }

    // MARK: With a recogniser that changes its mind

    /// Somebody talks to others, says stop and goes on with a request, some of it more than once. Plays the sound of that to the turn taker, imitates what recognisers make of it, and tells `Voice`.
    @MainActor private final class Play {
        enum Kind { case talk, stop, request }
        struct Word { var text: String, kind: Kind, from: Double, to: Double }
        var turns: Turns, log: [String] = []
        let room: Room, reads: Bool
        /// How long everything takes: to settle words, to read, and until the listener knows of a stop.
        let settling: Double, reading: Double, telling: Double
        private var settled = 0.0, given = 0
        private(set) var said: [Word] = []
        /// Until where everything has been cut off by a stop.
        private(set) var over = 0.0
        private var due: [(at: Double, what: Due)] = []
        private enum Due { case settle(Double), read(Range<Double>), cut(Double) }
        private var isReading = false

        init(_ room: Room, reads: Bool, settling: Double, reading: Double, telling: Double) {
            (self.room, self.reads, self.settling, self.reading, self.telling) = (room, reads, settling, reading, telling)
            turns = Turns(tongues: 1, reader: reads ? 0 : nil)
            room.voice.cut = { [weak self] time in guard let self else { return }; over = time; due.append((turns.time + self.telling, .cut(time))) }
        }

        private func tell(_ heard: [Heard]) {
            for event in heard { log.append(String(format: "%.2f %@", turns.time, "\(event)")); room.voice.hear(event) }
            if let until = turns.settle { turns.settle = nil; due.append((turns.time + settling, .settle(until))) }
        }
        /// Not always the same twice.
        private func write(_ word: Word) -> String {
            switch word.kind {
            case .talk: word.text + (Int.random(in: 0..<8) == 0 ? ["a", "b", "c"].randomElement()! : "")
            case .stop: ["stop", "stop", "Stop.", "stop", "stock"].randomElement()!
            case .request: word.text
            }
        }

        func play(_ seconds: Double, _ level: Double) async {
            let end = turns.time + seconds
            while turns.time < end - 0.001 {
                tell(turns.sound(level, lasting: 0.02))
                while let next = due.firstIndex(where: { $0.at <= turns.time }) {
                    switch due.remove(at: next).what {
                    case .cut(let time): tell(turns.end(at: time))
                    case .settle(let until):
                        let new = said.filter { $0.from >= settled && $0.to <= until + 0.05 }
                        if let first = new.first {
                            tell(turns.wrote(Written(.first, new.map(write).joined(separator: " "), from: Bool.random() ? max(settled, first.from - 0.3) : first.from, to: new.last!.to, settled: true, settledUntil: until, sure: 0.95)))
                        }
                        (settled, given) = (until, max(given, said.count { $0.to <= until }))
                        tell(turns.wrote(Written(.both, "", from: until, to: until, settled: true, settledUntil: until)))
                    case .read(let part):
                        isReading = false
                        // It leaves words out, or dates them a little late.
                        let words = said.filter { $0.from >= part.lowerBound - 0.1 && $0.to <= part.upperBound }.filter { $0.kind != .stop || Int.random(in: 0..<6) > 0 }
                        tell(turns.read(words.map { ReadWord(write($0), from: $0.from + 0.1, to: $0.to + 0.15, sure: 0.95) }, in: part))
                    }
                }
                if reads, !isReading, let part = turns.unread { isReading = true; due.append((turns.time + reading, .read(part))) }
                // A word shows about 0.3 s after it was said, together with all that is not settled yet.
                if given < said.count, turns.time >= said[given].to + 0.3 {
                    let open = said[...given].filter { $0.from >= settled }
                    given += 1
                    if let first = open.first { tell(turns.wrote(Written(.first, open.map(write).joined(separator: " "), from: settled > 0 ? settled : first.from, to: open.last!.to, settled: false, settledUntil: settled))) }
                }
                await Task.yield()
            }
        }
        func say(_ text: String, _ kind: Kind) async {
            for word in text.split(separator: " ") {
                said.append(Word(text: String(word), kind: kind, from: turns.time, to: turns.time + 0.24))
                await play(0.24, -20)
                await play(0.04, -60)
            }
        }
    }

    /// Whatever the recognisers make of it, and however late: once a stop has had its effect, nothing said before it leaves, and nothing stays open.
    @Test(arguments: [false, true], [false, true]) func nothingBeforeAStopEverLeaves(_ reads: Bool, _ isSlow: Bool) async {
        var stopped = 0, arrived = 0
        for _ in 0..<40 {
            await Task.yield()
            let room = Room([OtherSound(), Self.call, Self.music].randomElement()!)
            room.answers = { $0.contains("open") }
            room.voice.look = { words, _, _, _ in Task { words.text.contains("talk") && !words.text.contains("open") ? .other : .open } }
            let play = Play(room, reads: reads, settling: isSlow ? .random(in: 0.3...1.4) : .random(in: 0.05...0.3), reading: isSlow ? .random(in: 0.1...0.8) : 0.06, telling: isSlow ? .random(in: 0...0.4) : 0.02)
            await play.play(0.5, -60)
            var asked: Int?, talk = 0
            room.voice.heard = { event in
                room.heard.append(event)
                if event == .paused(Words("Stop")) || event == .paused(Words("stop")) { asked = room.asked.count }
            }
            // Sometimes the stop comes first, or there are two of them.
            for _ in 0..<Int.random(in: 1...2) {
                for _ in 0..<Int.random(in: 0...2) {
                    await play.say((0...Int.random(in: 0...4)).map { _ in talk += 1; return "talk\(talk)x" }.joined(separator: " "), .talk)
                    await play.play(.random(in: 0.36...0.9), -60)
                }
                await play.say("stop", .stop)
                await play.play(.random(in: 0.36...0.9), -60)
            }
            await play.say("open the", .request)
            if Bool.random() { await play.play(.random(in: 0.36...0.8), -60) }
            await play.say("budget for May", .request)
            await play.play(5, -60)
            await room.settle()
            #expect(room.voice.isSilent, "\(play.log.joined(separator: "\n"))")
            // Nobody has heard the stop, so there was none.
            guard let asked else { continue }
            stopped += 1
            let after = room.asked.dropFirst(asked), before = play.said.filter { $0.kind == .talk && $0.to < play.over }.map(\.text)
            #expect(after.allSatisfy { ask in !before.contains { ask.contains($0) } }, "\(after)\n\(play.log.joined(separator: "\n"))")
            if after.last?.hasSuffix("open the budget for May") == true { arrived += 1 }
        }
        #expect(stopped > 20 && arrived > stopped * 9 / 10, "\(stopped), \(arrived)")
    }
}
