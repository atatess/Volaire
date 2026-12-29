import AppKit
import Testing
import os
@testable import Volaire
@testable import VolaireLive
import VolaireTransport
@testable import VolaireVoice

/// The microphone is always on, so Volaire has to tell by itself what is meant for it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AlwaysListeningTests {
    /// Two that decide: this Mac at once, and the model when the test says so.
    @MainActor private final class Room {
        let voice: Voice
        var heard: [Heard] = [], looked: [String] = [], asked: [String] = [], before: [[Addressee.Line]] = [], expected = 0
        /// What this Mac says to words, as they stand. Everything else is open.
        var looks: [String: Addressee.Look] = [:]
        /// Whether it has anything to go by.
        var isBlind = false
        private var waiting: [String: CheckedContinuation<Bool?, Never>] = [:]
        /// Looks that take a while, and their ends.
        var slow: Set<String> = []
        private var looking: [String: [CheckedContinuation<Void, Never>]] = [:]
        /// The model answers at once.
        var answers: ((String) -> Bool)?
        let sound: OSAllocatedUnfairLock<OtherSound>

        init(_ sound: OtherSound = OtherSound(), _ looks: [String: Addressee.Look] = [:], isBlind: Bool = false) {
            let now = OSAllocatedUnfairLock(initialState: sound)
            (self.sound, self.looks, self.isBlind) = (now, looks, isBlind)
            voice = Voice(defaults: UserDefaults(suiteName: "volaire.test.\(UUID().uuidString)")!, othersSound: { now.withLock { $0 } }, reader: { nil }) { throw VoiceIssue.microphone }
            voice.heard = { [unowned self] in heard.append($0) }
            voice.expect = { [unowned self] in expected += 1 }
            voice.look = { [unowned self] words, _, _, isWhole in
                looked.append(words.text)
                let look = self.looks[words.text] ?? .open, isBlind = self.isBlind
                if slow.contains(words.text) { return Task { await withCheckedContinuation { self.looking[words.text, default: []].append($0) }; return look } }
                return Task { isBlind ? nil : look }
            }
            voice.judge = { [unowned self] words, _, before in
                asked.append(words.text)
                self.before.append(before)
                if let answer = answers?(words.text) { return Task { answer } }
                return Task { await withCheckedContinuation { self.waiting[words.text] = $0 } }
            }
            voice.hear(.ready)
        }

        /// Lets what is on its way arrive, also on a busy Mac.
        func settle() async {
            for _ in 0..<20 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(20))
        }

        func say(_ text: String) async {
            for event in [Heard.began, .words(text), .paused(Words(text)), .ended(Words(text))] { voice.hear(event) }
            await settle()
        }

        func answer(_ text: String, _ aimed: Bool?) async {
            for _ in 0..<200 where waiting[text] == nil { try? await Task.sleep(for: .milliseconds(5)) }
            waiting.removeValue(forKey: text)?.resume(returning: aimed)
            await settle()
        }

        func see(_ text: String) async {
            looking.removeValue(forKey: text)?.forEach { $0.resume() }
            await settle()
        }

        func others(_ text: String) async {
            looks[text] = .other
            await say(text)
        }

        /// From now on Volaire works on what it hears, until that is taken back.
        func work(isAtWork: Bool = false) {
            var works = isAtWork
            if isAtWork { voice.stay() }
            voice.heard = { [unowned self] event in
                heard.append(event)
                switch event {
                case .words, .paused:
                    if !works { voice.stay() }
                    works = true
                case .nothing:
                    if works { voice.workEnded(asking: false, led: false) }
                    works = false
                default: break
                }
            }
        }

        func hasHeard(_ word: String) -> Bool { heard.contains { "\($0)".contains(word) } }
    }

    private nonisolated static let music = OtherSound(playing: ["com.spotify.client"]), call = OtherSound(recording: ["us.zoom.xos"])

    // MARK: Whom words are for

    @Test func aLikelyRequestStartsAtOnceWithoutAName() async {
        let room = Room(OtherSound(), ["Open the budget": .likely])
        await room.say("Open the budget")
        #expect(room.heard.dropFirst() == [.began, .paused(Words("Open the budget"))])
        #expect(room.asked == ["Open the budget"] && !room.voice.isMeant)
        await room.answer("Open the budget", true)
        #expect(room.heard.last == .ended(Words("Open the budget")) && room.voice.isMeant)
    }

    @Test func aWrongGuessIsTakenBack() async {
        let room = Room(OtherSound(), ["Open the window please": .likely])
        await room.say("Open the window please")
        #expect(room.heard.count == 3)
        await room.answer("Open the window please", false)
        #expect(room.heard.last == .nothing && !room.heard.contains(.ended(Words("Open the window please"))))
    }

    /// “Look up blue” can mean anything, so a no about it waits for the rest. About the whole sentence, it counts.
    @Test(arguments: [true, false]) func aNoAboutTheFirstWordsWaitsForTheRest(_ isAimed: Bool) async {
        let all = "Look up blue jackets under a hundred euros", room = Room(OtherSound(), ["Look up blue": .likely, all: .likely])
        room.voice.hear(.began)
        room.voice.hear(.words("Look up blue"))
        await room.answer("Look up blue", false)
        #expect(room.heard.dropFirst() == [.began, .words("Look up blue")] && !room.voice.isMeant)
        room.voice.hear(.words(all))
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.answer(all, isAimed)
        #expect(room.heard.last == (isAimed ? .ended(Words(all)) : .nothing))
        #expect(room.heard.contains(.nothing) == !isAimed)
    }

    @Test func whatIsForOthersNeverLeavesThisMac() async {
        let room = Room(OtherSound(), ["Did you call your mother": .other])
        await room.say("Did you call your mother")
        #expect(room.heard == [.ready] && room.asked.isEmpty && room.voice.words.isEmpty)
        #expect(room.voice.state == .on)
        // The end brought nothing new, so one look was enough.
        #expect(room.looked == ["Did you call your mother", "Did you call your mother"])
    }

    /// The first words are looked at while somebody speaks, and nothing is ruled out by them.
    @Test func itStartsWhileSomebodyStillSpeaks() async {
        let room = Room(OtherSound(), ["so can you open": .other, "so can you open the budget": .likely])
        room.voice.hear(.began)
        #expect(room.expected == 0)
        for words in ["so", "so can", "so can you", "so can you open"] { room.voice.hear(.words(words)) }
        await room.settle()
        #expect(room.expected == 1 && room.looked == ["so can you"] && room.heard == [.ready])
        room.voice.hear(.words("so can you open the budget"))
        await room.settle()
        #expect(room.heard.dropFirst() == [.began, .words("so can you open the budget")])
        #expect(room.asked == ["so can you open the budget"])
    }

    /// Songs are full of orders, so with any sound the model has to agree first. It is asked at once.
    @Test(arguments: [Self.music, Self.call]) func withOtherSoundTheModelAgreesFirst(_ sound: OtherSound) async {
        let room = Room(sound, ["Open the door": .likely])
        await room.say("Open the door")
        #expect(room.heard == [.ready] && room.asked == ["Open the door"])
        await room.answer("Open the door", true)
        #expect(room.heard.last == .ended(Words("Open the door")))
    }

    @Test func inACallNoNameIsNeededWhenThisMacCanTell() async {
        let room = Room(Self.call, ["Can you hear me": .other])
        await room.say("Can you hear me")
        #expect(room.asked.isEmpty && !room.voice.hearsCall)
        await room.say("Open the budget")
        #expect(room.asked == ["Open the budget"])
        // Nothing of the call goes along.
        #expect(room.before == [[]])
        await room.answer("Open the budget", true)
        #expect(room.heard.last == .ended(Words("Open the budget")))
    }

    /// The first words let it in, and then the rest of it has to be asked about as well.
    @Test func aLongRequestInACallIsHeardOut() async {
        let first = "Remind me to send Peter", all = "Remind me to send Peter the budget file at 3"
        for isAimed in [true, false] {
            let room = Room(Self.call, [first: .likely])
            room.voice.hear(.began)
            room.voice.hear(.words(first))
            await room.answer(first, true)
            #expect(room.heard.last == .words(first))
            room.voice.hear(.words(all))
            room.voice.hear(.paused(Words(all)))
            room.voice.hear(.ended(Words(all)))
            await room.settle()
            #expect(room.asked == [first, all])
            await room.answer(all, isAimed)
            #expect(room.heard.last == (isAimed ? .ended(Words(all)) : .nothing))
        }
    }

    /// It is looked at before it goes any further, like everything else in a call.
    @Test(arguments: [Addressee.Look.open, .other]) func aCallThatBeginsInTheMiddleIsNoticed(_ look: Addressee.Look) async {
        let all = "Open the budget. Oh hi Peter", room = Room(OtherSound(), ["Open the budget": .likely, all: look])
        room.voice.hear(.began)
        room.voice.hear(.words("Open the budget"))
        await room.settle()
        room.sound.withLock { $0 = Self.call }
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.looked.last == all && room.asked == ["Open the budget"] + (look == .open ? [all] : []))
        #expect((room.heard.last == .nothing) == (look == .other))
    }

    /// While words are on their way, only one question about the first ones is.
    @Test func theFirstWordsAreAskedAboutOnce() async {
        let steps = ["Look up blue", "Look up blue jackets under", "Look up blue jackets under a hundred"], all = "Look up blue jackets under a hundred euros"
        let room = Room(OtherSound(), Dictionary(uniqueKeysWithValues: (steps + [all]).map { ($0, .likely) }))
        room.voice.hear(.began)
        for words in steps { room.voice.hear(.words(words)); await room.settle() }
        #expect(room.asked == [steps[0]])
        room.voice.hear(.paused(Words(all)))
        await room.settle()
        #expect(room.asked == [steps[0], all])
    }

    /// Without a guess it is as it was: in a call, Volaire has to be called.
    @Test func whenThisMacCannotTellACallStaysPrivate() async {
        let room = Room(Self.call, isBlind: true)
        await room.say("Can you hear me")
        #expect(room.asked.isEmpty && room.voice.hearsCall)
        await room.say("Volaire, open the budget")
        #expect(room.asked == ["Volaire, open the budget"])
        let quiet = Room(isBlind: true)
        await quiet.say("Can you hear me")
        #expect(quiet.asked == ["Can you hear me"] && !quiet.voice.hearsCall)
    }

    @Test func theModelGetsOneSentenceOfOthersAtMost() async {
        let room = Room()
        await room.say("Open the budget")
        await room.answer("Open the budget", true)
        for text in ["He said it is late", "What are we eating"] {
            await room.say(text)
            await room.answer(text, false)
        }
        await room.say("Add a row")
        #expect(room.before.last?.map(\.text) == ["Open the budget", "What are we eating"])
        #expect(room.before.last?.map(\.isAimed) == [true, false])
        await room.answer("Add a row", true)
        // One that this Mac has ruled out stays here, later too. Only that there was one is told.
        await room.others("I love you")
        await room.say("Add a column")
        #expect(room.before.last?.map(\.text) == ["Add a row", ""])
        #expect(Addressee.question(Words("Add a column"), in: .init(), sound: OtherSound(), before: room.before.last ?? []).contains("“Add a row” (not to the assistant) something private\n"))
    }

    /// Looks and answers do not always come back in the order in which they were asked for.
    @Test(arguments: [true, false]) func aLateNoAboutOtherWordsLosesNothing(_ isExpected: Bool) async {
        let first = "And the other one", all = first + ", open that in Chrome", room = Room(OtherSound(), [first: .other])
        if isExpected { room.voice.rest(after: 60) }
        room.slow = [first]
        room.voice.hear(.began)
        for event in [Heard.paused(Words(first)), .paused(Words(all)), .ended(Words(all))] { room.voice.hear(event) }
        await room.settle()
        await room.see(first)
        await room.answer(all, true)
        #expect(room.heard.last == .ended(Words(all)))
        // A recogniser can also take words back at the end.
        let again = Room(OtherSound()), short = "Open the budget"
        again.voice.hear(.began)
        again.voice.hear(.paused(Words(short)))
        again.voice.hear(.paused(Words(short + " uh Peter")))
        await again.settle()
        again.voice.hear(.ended(Words(short)))
        await again.answer(short + " uh Peter", false)
        await again.answer(short, true)
        #expect(again.heard.last == .ended(Words(short)))
    }

    /// While Volaire works, words go on at once. When a call begins in the middle of them, the rest does not.
    @Test func aCallHoldsBackTheRestOfTheSentence() async {
        let first = "Hello Peter hi", room = Room()
        room.voice.stay()
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        #expect(room.heard.last == .words(first))
        room.sound.withLock { $0 = Self.call }
        for text in [first + " there", first + " there the code is seven"] {
            room.voice.hear(.words(text))
            await room.settle()
            #expect(room.heard.last == .words(first))
        }
        room.voice.hear(.ended(Words(first + " there the code is seven")))
        await room.answer(first, false)
        await room.answer(first + " there the code is seven", false)
        #expect(room.heard.last == .nothing && !room.heard.contains { "\($0)".contains("seven") })
    }

    /// “Did you call” may be for Volaire. What this Mac rules out after it goes nowhere, however far the sentence has got.
    @Test func theRestOfASentenceIsLookedAtBeforeItGoesOn() async {
        let first = "Did you call", all = first + " your mother about the wedding", room = Room(OtherSound(), [all: .other])
        room.work()
        room.voice.rest(after: 60)
        room.slow = [all]
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        await room.settle()
        #expect(room.heard.last == .words(first))
        room.voice.hear(.words(all))
        await room.settle()
        #expect(!room.hasHeard("wedding"))
        await room.see(all)
        room.slow = []
        #expect(!room.hasHeard("wedding"))
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.heard.last == .nothing && !room.hasHeard("wedding") && !room.asked.contains(all))
    }

    /// Volaire works, but only because of words that nobody has confirmed. That makes no correction of the next ones.
    @Test(arguments: [true, false]) func whatFollowsAGuessDependsOnIt(_ isAimed: Bool) async {
        let first = "Open the window please", next = "and then we eat at seven", room = Room(OtherSound(), [first: .likely])
        room.work()
        await room.say(first)
        #expect(room.heard.last == .paused(Words(first)))
        await room.say(next)
        #expect(!room.hasHeard("seven"))
        await room.answer(first, isAimed)
        // After a yes, it is one, and goes on at once. After a no, it needs a yes of its own.
        #expect(room.heard.last == (isAimed ? .paused(Words(next)) : .nothing))
        await room.answer(next, false)
        #expect(room.heard.last == .nothing && room.hasHeard("seven") == isAimed)
        await room.others("He is never on time")
        #expect(room.hasHeard("on time") == false && !room.asked.contains("He is never on time"))
    }

    /// The task ends during a sentence, more of it starts work anew, and then all of it turns out to be for somebody else.
    @Test func wordsThatWereNothingLeaveNoWorkBehind() async {
        let first = "I told him", more = first + " to add it", all = more + " to the wedding list", room = Room(OtherSound(), [all: .other])
        room.voice.stay()
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        #expect(room.heard.last == .words(first))
        room.voice.workEnded(asking: false, led: true)
        room.work()
        room.voice.hear(.words(more))
        await room.settle()
        #expect(room.heard.last == .words(more))
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        #expect(room.heard.last == .nothing && !room.hasHeard("wedding"))
        await room.others("He never listens to me")
        #expect(!room.hasHeard("listens") && !room.asked.contains("He never listens to me"))
    }

    /// A task would have been over, but words that sounded like a correction kept it going. They were for somebody else, and that ends it.
    @Test func aCorrectionThatWasNoneEndsTheWork() async {
        let room = Room()
        room.work(isAtWork: true)
        room.voice.hear(.began)
        room.voice.hear(.paused(Words("I am coming in a minute")))
        #expect(room.heard.last == .paused(Words("I am coming in a minute")))
        await room.answer("I am coming in a minute", false)
        #expect(room.heard.last == .nothing)
        room.voice.hear(.nothing)
        await room.others("He never listens to me")
        #expect(!room.hasHeard("listens") && !room.asked.contains("He never listens to me"))
    }

    /// The first words get a yes and all of them a no. What was said meanwhile was taken for a correction, and is none any more.
    @Test func whatFollowsAHalfConfirmedSentenceNeedsAYes() async throws {
        let first = "Look up blue", all = first + " he said to me yesterday", next = "and then we eat at seven", room = Room(OtherSound(), [first: .likely, all: .likely])
        room.voice.stayOn(false)
        room.voice.rest(after: 0.5, upTo: 0.5)
        room.work()
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        await room.answer(first, true)
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        await room.say(next)
        await room.answer(all, false)
        #expect(!room.hasHeard("seven"))
        await room.answer(next, false)
        #expect(!room.hasHeard("seven"))
        // It was to go off by itself, and that still holds.
        try await until { room.voice.state == .off }
    }

    /// Right after a request and before the yes to it, “no, the red ones” sounds like talk between people. With the yes, it is a correction.
    @Test func aQuickCorrectionIsNotLost() async {
        let first = "Look up blue jackets", next = "no the red ones", room = Room(OtherSound(), [first: .likely])
        room.work()
        await room.say(first)
        await room.others(next)
        #expect(!room.hasHeard("red") && !room.asked.contains(next))
        await room.answer(first, true)
        #expect(room.heard.last == .paused(Words(next)))
        await room.answer(next, true)
        #expect(room.heard.last == .ended(Words(next)))
    }

    /// A task is typed in while a guess runs. The guess was wrong, but the task goes on, and can be corrected.
    @Test func aTypedTaskOutlivesAGuess() async {
        let guess = "Open the window please", room = Room(OtherSound(), [guess: .likely])
        room.voice.heard = { [unowned room] event in
            room.heard.append(event)
            if case .paused = event { room.voice.stay() }
        }
        await room.say(guess)
        room.voice.hear(.began)
        await room.answer(guess, false)
        #expect(room.heard.contains(.nothing))
        // The guess was talk with somebody else, so this waits for a yes.
        for event in [Heard.words("not that one"), .paused(Words("not that one")), .ended(Words("not that one"))] { room.voice.hear(event) }
        await room.settle()
        #expect(!room.hasHeard("not that one"))
        await room.answer("not that one", true)
        #expect(room.heard.last == .ended(Words("not that one")))
    }

    /// The recogniser can take words back at the end. If this Mac had ruled them out, a yes to the rest does not bring them along.
    @Test(arguments: [OtherSound(), Self.call]) func wordsThatWereTakenBackStayHere(_ sound: OtherSound) async {
        let short = "Open the budget", all = short + " uh Peter I love you", room = Room(sound, [all: .other])
        room.voice.hear(.began)
        room.voice.hear(.paused(Words(all)))
        await room.settle()
        room.voice.hear(.ended(Words(short)))
        await room.answer(short, true)
        #expect(room.heard.last == .ended(Words(short)) && !room.hasHeard("love"))
        // The same after its beginning was let in.
        let next = Room(sound, [all: .other])
        next.voice.rest(after: 60)
        next.voice.hear(.began)
        next.voice.hear(.paused(Words(short)))
        await next.settle()
        next.voice.hear(.words(all))
        await next.settle()
        next.voice.hear(.ended(Words(short)))
        await next.settle()
        #expect(!next.hasHeard("love"))
    }

    /// A call begins while this Mac looks at the words. What it says then is about a call.
    @Test(arguments: [Addressee.Look.open, .other]) func aCallThatBeginsDuringALookIsNoticed(_ look: Addressee.Look) async {
        let words = "Hello Peter hi", room = Room()
        room.voice.rest(after: 60)
        room.slow = [words]
        room.voice.hear(.began)
        room.voice.hear(.paused(Words(words)))
        await room.settle()
        room.sound.withLock { $0 = Self.call }
        room.looks[words] = look
        let first = room.looked.count
        await room.see(words)
        #expect(room.looked.count == first + 1)
        await room.see(words)
        #expect(!room.hasHeard("Peter") && room.asked == (look == .open ? [words] : []))
    }

    /// The question goes out a second time when the first gets no answer. Not when nobody listens any more.
    @Test func nothingIsAskedAgainOnceTheMicrophoneIsOff() async throws {
        let plan = FictionalPlan(), calls = OSAllocatedUnfairLock(initialState: 0)
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        try await until { !studio.pending }
        let live = LiveSession(studio: studio, world: StillWorld(), mind: { _ in AsyncThrowingStream { $0.finish() } }, aside: { _ in
            calls.withLock { $0 += 1 }
            return AsyncThrowingStream { _ in }
        }, reading: 0), room = Room()
        room.voice.judge = { live.isAimed($0, sound: $1, before: $2) }
        await room.say("My code is four two")
        try await until { calls.withLock { $0 } > 0 }
        room.voice.close()
        // On a busy Mac the second one can have gone out before.
        let count = calls.withLock { $0 }
        try await Task.sleep(for: .milliseconds(2200))
        #expect(calls.withLock { $0 } == count)
    }

    /// Someone asks for something and presses the shortcut before the yes to it has come, while something else makes a sound.
    @Test func theShortcutLosesNoRequest() async throws {
        let defaults = UserDefaults(suiteName: "volaire.test.\(UUID().uuidString)")!
        defaults.set(true, forKey: "voice")
        var heard: [Heard] = [], reply: CheckedContinuation<Bool?, Never>?
        let voice = Voice(defaults: defaults, othersSound: { OtherSound() }, reader: { nil }) { throw VoiceIssue.microphone }
        voice.heard = { [unowned voice] in heard.append($0); if case .paused = $0 { voice.stay() } }
        voice.look = { _, _, _, _ in Task { .likely } }
        voice.judge = { _, _, _ in Task { await withCheckedContinuation { reply = $0 } } }
        let words = Words("Open the budget")
        for event in [Heard.ready, .began, .paused(words), .ended(words)] { voice.hear(event) }
        try await until { reply != nil }
        #expect(heard.last == .paused(words))
        voice.hear(.began)
        voice.summon()
        reply?.resume(returning: true)
        try await until { heard.last == .ended(words) }
        #expect(!heard.contains(.nothing))
        voice.close()
    }

    /// The yes to the request comes while this Mac still looks at the correction, and that look did not know of a task.
    @Test func aCorrectionIsAskedAboutWhenTheYesComesDuringItsLook() async {
        let first = "Look up blue jackets", next = "no the red ones", room = Room(OtherSound(), [first: .likely, next: .other])
        room.work()
        await room.say(first)
        room.slow = [next]
        await room.say(next)
        await room.answer(first, true)
        await room.see(next)
        #expect(room.asked == [first, next])
        await room.answer(next, true)
        #expect(room.heard.last == .ended(Words(next)))
    }

    /// With somebody else around, words do not go into a running task by themselves. That also holds for words that were said before it was clear that there is one.
    @Test func whatFollowsARequestWaitsForAYesAfterTalk() async {
        let first = "Look up blue jackets", next = "and dinner is at seven", room = Room(OtherSound(), [first: .likely])
        room.work()
        await room.others("Did you call your mother")
        await room.say(first)
        await room.say(next)
        await room.answer(first, true)
        #expect(room.asked.last == next && !room.hasHeard("dinner"), "\(room.heard)")
        await room.answer(next, true)
        #expect(room.heard.last == .ended(Words(next)))
    }

    /// The same for words that sound like a request.
    @Test func likelyWordsWaitForAYesDuringATaskAfterTalk() async {
        let next = "Open the window please", room = Room(OtherSound(), [next: .likely])
        await room.others("Did you call your mother")
        room.voice.stay()
        await room.say(next)
        #expect(room.asked == [next] && !room.hasHeard("window"), "\(room.heard)")
        await room.answer(next, false)
        #expect(!room.hasHeard("window"))
    }

    /// Also when the task only began in the middle of the sentence before.
    @Test func likelyWordsWaitAfterTalkWhoeverHasBegunTheTask() async {
        let first = "Volaire, open the budget", next = "Open the window please", room = Room(OtherSound(), [next: .likely])
        await room.others("Did you call your mother")
        room.voice.hear(.began)
        room.voice.stay()
        for event in [Heard.words(first), .paused(Words(first)), .ended(Words(first))] { room.voice.hear(event) }
        await room.settle()
        await room.say(next)
        await room.answer(first, true)
        #expect(room.heard.last == .ended(Words(first)) && room.asked == [first, next], "\(room.heard)")
        await room.answer(next, false)
        #expect(!room.hasHeard("window"))
    }

    /// Right after a request, the guess does not know yet that a task runs. “No, the red ones” sounds like talk between people then.
    @Test func aCorrectionIsNeverRuledOutHere() async {
        let next = "no the red ones", room = Room(OtherSound(), [next: .other])
        room.voice.stay()
        await room.say(next)
        #expect(room.asked == [next])
        await room.answer(next, true)
        #expect(room.heard.last == .ended(Words(next)))
    }

    /// Two sentences to somebody in the room, one right after the other, during a task. The no to the first comes while the second is being said.
    @Test func theSecondSentenceOfATalkNeedsAYesToo() async {
        let first = "Did you call your mother", next = "and dinner is at seven", room = Room()
        room.voice.stay()
        await room.say(first)
        await room.say(next)
        await room.answer(first, false)
        #expect(room.voice.isTalkedOver)
        #expect(!room.hasHeard("dinner"), "\(room.heard)")
    }

    /// The same, when the second begins to be said, and only later goes on after the no.
    @Test func whatGoesOnAfterTheNoNeedsAYesToo() async {
        let first = "Did you call your mother", next = "and dinner is at seven", room = Room()
        room.voice.stay()
        await room.say(first)
        room.voice.hear(.began)
        await room.answer(first, false)
        for event in [Heard.words(next), .paused(Words(next)), .ended(Words(next))] { room.voice.hear(event) }
        await room.settle()
        #expect(!room.hasHeard("dinner"), "\(room.heard)")
    }

    /// After talk, nothing runs yet. The first request waits for its yes, and what was said meanwhile goes into its task without one.
    @Test func whatWaitedBehindARequestNeedsAYesAfterTalk() async {
        let first = "What about the budget", next = "Open the window please", room = Room(OtherSound(), [next: .likely])
        room.work()
        await room.others("Did you call your mother")
        await room.say(first)
        await room.say(next)
        #expect(room.heard.count == 1)
        await room.answer(first, true)
        #expect(room.heard.contains(.ended(Words(first))))
        #expect(!room.hasHeard("window"), "\(room.heard)")
    }

    /// With music a request waits for its yes. A correction that was said meanwhile is ruled out here, and nobody comes back to it.
    @Test(arguments: [OtherSound(), Self.music]) func aCorrectionBehindAWaitingRequestIsNotLost(_ sound: OtherSound) async {
        let first = "What about blue jackets", next = "no the red ones", room = Room(sound, [next: .other])
        room.work()
        await room.say(first)
        await room.say(next)
        await room.answer(first, true)
        #expect(room.heard.contains(.ended(Words(first))))
        #expect(room.asked == [first, next], "\(room.heard)")
    }

    /// A real yes to the beginning, then an answer that never comes, then this Mac rules out the rest.
    @Test func aRealYesOutlivesAMissingAnswer() async {
        let first = "Look up blue jackets", more = first + " under a hundred", all = more + " like the one that Peter has", room = Room(OtherSound(), [first: .likely, all: .other])
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        await room.answer(first, true)
        room.voice.hear(.words(more))
        room.voice.hear(.paused(Words(more)))
        await room.answer(more, nil)
        for event in [Heard.words(all), .paused(Words(all)), .ended(Words(all))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked.last == all, "\(room.heard)")
    }

    /// A task is typed while somebody speaks. What they say does not go into it by itself, after talk.
    @Test func aTypedTaskTakesNoWordsAfterTalk() async {
        let next = "Open the window please", room = Room(OtherSound(), [next: .likely])
        await room.others("Did you call your mother")
        room.voice.hear(.began)
        room.voice.stay()
        for event in [Heard.words(next), .paused(Words(next)), .ended(Words(next))] { room.voice.hear(event) }
        await room.settle()
        #expect(room.asked == [next] && !room.hasHeard("window"), "\(room.heard)")
    }

    /// Two looks at the same words were on their way when it turned out that they can be a correction. The model is asked once, and its answer counts.
    @Test func aLateLookHoldsNothingUp() async {
        let first = "Look up blue jackets", next = ["no", "no the red", "no the red ones"], all = "no the red ones with a hood"
        let room = Room(OtherSound(), [first: .likely, next[2]: .other, all: .other])
        room.work()
        await room.say(first)
        room.voice.hear(.began)
        for text in next {
            room.voice.hear(.paused(Words(text)))
            await room.settle()
        }
        room.slow = [all]
        room.voice.hear(.paused(Words(all)))
        await room.settle()
        // Two questions are open already, so the third waits for the end.
        await room.answer(first, true)
        room.voice.hear(.ended(Words(all)))
        await room.settle()
        await room.see(all)
        #expect(room.asked.last == all && room.asked.count { $0 == all } == 1, "\(room.asked)")
        await room.answer(all, true)
        #expect(room.heard.last == .ended(Words(all)), "\(room.heard)")
        await room.say("Now sort them by price")
        await room.answer("Now sort them by price", true)
        #expect(room.heard.last == .ended(Words("Now sort them by price")))
    }

    /// It went into a task as a correction, although this Mac would have ruled it out. Then the task is over and no answer comes. That is no yes.
    @Test func whatWasRuledOutNeedsMoreThanAMissingAnswer() async {
        let next = "and dinner is at seven", room = Room(OtherSound(), [next: .other])
        room.work(isAtWork: true)
        await room.say(next)
        #expect(room.asked == [next] && room.heard.last == .paused(Words(next)))
        room.voice.workEnded(asking: true, led: true)
        await room.answer(next, nil)
        #expect(room.heard.last == .nothing, "\(room.heard)")
    }

    /// Headphones that come off change nothing about who is in the room.
    @Test func talkIsRememberedAcrossANewStart() async {
        let next = "and dinner is at seven", room = Room()
        await room.others("Did you call your mother")
        room.voice.close()
        room.voice.hear(.ready)
        room.voice.stay()
        await room.say(next)
        #expect(room.asked == [next] && !room.hasHeard("dinner"), "\(room.heard)")
    }

    /// No answer lets these words through, but it is no yes to the rest. What this Mac rules out afterwards stays here.
    @Test func noAnswerLetsNothingElseThrough() async {
        let first = "Open the budget for this year", all = first + " oh hi Peter I love you", room = Room(OtherSound(), [all: .other])
        room.voice.rest(after: 60)
        room.voice.hear(.began)
        room.voice.hear(.words(first))
        await room.answer(first, nil)
        #expect(room.hasHeard("budget"))
        for event in [Heard.words(all), .paused(Words(all)), .ended(Words(all))] {
            room.voice.hear(event)
            await room.settle()
        }
        #expect(!room.hasHeard("Peter") && room.asked == [first] && room.heard.last == .nothing, "\(room.heard)")
    }

    /// A request that is still being looked at when the microphone starts anew is not lost, and neither is the next one.
    @Test func aRequestOutlivesANewStartDuringItsLook() async {
        let first = "Open the budget", next = "Close it again", room = Room(Self.music)
        room.slow = [first]
        await room.say(first)
        room.voice.hear(.began)
        room.voice.close(keepsRequests: true)
        await room.see(first)
        room.voice.hear(.ready)
        await room.answer(first, true)
        #expect(room.heard.last == .ended(Words(first)))
        await room.say(next)
        await room.answer(next, true)
        #expect(room.heard.last == .ended(Words(next)))
    }

    /// When the model gives no answer, a quiet room speaks for the user. A call does not.
    @Test(arguments: [true, false]) func withoutAnAnswerACallCountsAsOthers(_ isCall: Bool) async {
        let text = "Open the budget", room = Room()
        room.voice.rest(after: 60)
        room.voice.hear(.began)
        room.voice.hear(.words(text))
        await room.settle()
        if isCall { room.sound.withLock { $0 = Self.call } }
        room.voice.hear(.paused(Words(text)))
        room.voice.hear(.ended(Words(text)))
        await room.answer(text, nil)
        #expect(room.heard.last == (isCall ? .nothing : .ended(Words(text))))
    }

    /// Words are held back when a call begins. A stop is not.
    @Test func aStopCountsWhenACallHasJustBegun() async {
        let room = Room()
        room.voice.stay()
        room.voice.hear(.began)
        room.sound.withLock { $0 = Self.call }
        room.voice.hear(.paused(Words("Stop")))
        #expect(room.heard.last == .paused(Words("Stop")))
    }

    @Test func whoCallsItByNameNeedNotWait() async {
        let room = Room()
        await room.say("Volaire, open the budget")
        #expect(room.looked.isEmpty && room.asked == ["Volaire, open the budget"])
        #expect(room.heard.dropFirst().first == .began && room.heard.last == .paused(Words("Volaire, open the budget")))
    }

    @Test func aStopNeedsNobodysOpinion() async {
        let room = Room(Self.music, ["Stop": .other])
        await room.say("Stop")
        #expect(room.heard.contains(.paused(Words("Stop"))))
    }

    @Test func aRequestAfterOthersTalkedIsHeard() async {
        let room = Room(OtherSound(), ["Are you hungry": .other, "Open the budget": .likely])
        await room.say("Are you hungry")
        await room.say("Open the budget")
        await room.answer("Open the budget", true)
        #expect(room.heard.dropFirst() == [.began, .paused(Words("Open the budget")), .ended(Words("Open the budget"))])
    }

    /// Somebody who talks for a while is not asked about all the time. The end of it always is, or nothing after it would be heard.
    @Test(arguments: [true, false]) func aLongTalkDoesNotBlockWhatComesAfterIt(_ isAnswered: Bool) async {
        let room = Room(Self.music)
        if isAnswered { room.answers = { $0 == "Open the budget" } }
        room.voice.hear(.began)
        var text = "so today we look at the"
        room.voice.hear(.words(text))
        await room.settle()
        for more in ["new camera", "which is great", "and also small", "so let us begin"] {
            text += " " + more
            room.voice.hear(.words(text))
            await room.settle()
            room.voice.hear(.paused(Words(text)))
            await room.settle()
        }
        room.voice.hear(.ended(Words(text)))
        await room.settle()
        #expect(room.asked.last == text)
        if !isAnswered { for asked in room.asked { await room.answer(asked, false) } }
        await room.say("Open the budget")
        if !isAnswered { await room.answer("Open the budget", true) }
        #expect(room.heard.dropFirst() == [.began, .paused(Words("Open the budget")), .ended(Words("Open the budget"))])
    }

    @Test(arguments: [true, false]) func nothingIsSentOnceTheMicrophoneIsOff(_ isLocked: Bool) async {
        let room = Room()
        for event in [Heard.began, .words("my code is"), .paused(Words("my code is four two"))] { room.voice.hear(event) }
        if isLocked { room.voice.away(true) } else { room.voice.close() }
        await room.settle()
        #expect(room.voice.state == .off && room.asked.isEmpty)
    }

    /// The look at the first words comes back after the one at all of them, which said that they are for somebody else.
    @Test(arguments: [true, false]) func aLateLookAtTheFirstWordsCountsForNothing(_ hasEnded: Bool) async {
        let all = "did you call your mother today", room = Room(OtherSound(), ["did you call": .likely, all: .other])
        room.slow = ["did you call"]
        room.voice.hear(.began)
        room.voice.hear(.words("did you call"))
        await room.settle()
        room.voice.hear(.paused(Words(all)))
        if hasEnded { room.voice.hear(.ended(Words(all))) }
        await room.settle()
        await room.see("did you call")
        #expect(room.looked.prefix(2) == ["did you call", all] && room.asked.isEmpty && room.heard == [.ready])
    }

    /// A look that is not over yet is waited for before the microphone goes off.
    @Test func whatIsBeingLookedAtKeepsTheMicrophoneOn() async throws {
        let room = Room()
        room.voice.stayOn(false)
        room.slow = ["Open the budget"]
        await room.say("Open the budget")
        room.voice.rest(after: 0, upTo: 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(room.voice.state == .on)
        await room.see("Open the budget")
        await room.answer("Open the budget", false)
        try await until { room.voice.state == .off }
    }

    /// Without an answer, words that only sound like a request come to nothing. Those right after one still do.
    @Test func withoutAnAnswerAGuessIsNotEnough() async {
        let room = Room(OtherSound(), ["Send it to Anna now": .likely])
        await room.say("Send it to Anna now")
        #expect(room.voice.isGuess)
        await room.answer("Send it to Anna now", nil)
        #expect(room.heard.last == .nothing && !room.voice.isMeant)
        // The model has agreed to the first words, and then the network is gone.
        let begun = Room(OtherSound(), ["Send it to": .likely])
        begun.voice.hear(.began)
        begun.voice.hear(.words("Send it to"))
        await begun.answer("Send it to", true)
        for event in [Heard.paused(Words("Send it to Anna now")), .ended(Words("Send it to Anna now"))] { begun.voice.hear(event) }
        await begun.answer("Send it to Anna now", nil)
        #expect(begun.heard.last == .ended(Words("Send it to Anna now")))
        let after = Room()
        after.voice.rest(after: 60)
        await after.say("Send it to Anna now")
        #expect(!after.voice.isGuess)
        await after.answer("Send it to Anna now", nil)
        #expect(after.heard.last == .ended(Words("Send it to Anna now")))
    }

    /// No to the first part, and no answer about the whole.
    @Test func noAnswerAfterANoIsNoYes() async {
        let first = "Send it to Anna", all = first + " he said to me yesterday", room = Room()
        room.voice.rest(after: 60)
        room.voice.hear(.began)
        room.voice.hear(.paused(Words(first)))
        await room.answer(first, false)
        #expect(room.heard.last == .nothing)
        room.voice.hear(.paused(Words(all)))
        room.voice.hear(.ended(Words(all)))
        await room.answer(all, nil)
        #expect(!room.heard.contains(.ended(Words(all))) && room.asked == [first, all])
    }

    /// Right after an answer it starts as soon as this Mac does not rule the words out. What it rules out goes nowhere.
    @Test func afterATaskOthersAreLeftAloneToo() async {
        let room = Room(OtherSound(), ["Did you call your mother": .other])
        room.voice.workEnded(asking: false, led: true)
        await room.say("Did you call your mother")
        #expect(room.asked.isEmpty && room.heard == [.ready])
        let next = Room()
        next.voice.workEnded(asking: false, led: true)
        await next.say("Make it yellow")
        #expect(next.asked == ["Make it yellow"] && next.heard.dropFirst() == [.began, .paused(Words("Make it yellow"))] && !next.voice.isGuess)
        // Without an answer, whoever has just asked for something is the user.
        await next.answer("Make it yellow", nil)
        #expect(next.heard.last == .ended(Words("Make it yellow")))
    }

    /// The same with a whole session, because it is the one that sends words and pictures.
    @Test func whatIsRuledOutAfterATaskReachesNoModel() async throws {
        let plan = FictionalPlan(), sent = OSAllocatedUnfairLock(initialState: [String]())
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        try await until { !studio.pending }
        let live = LiveSession(studio: studio, world: StillWorld(), mind: { request in
            sent.withLock { $0.append("\(request)") }
            return AsyncThrowingStream { sink in sink.yield(.words("It is 42.", final: true)); sink.yield(.finished(LiveUsage())); sink.finish() }
        }, reading: 0)
        let others = "I told him we are not going to the wedding", room = Room(OtherSound(), ["I told him": .other, others: .other])
        room.voice.heard = { [voice = room.voice] in live.hear($0, began: voice.began, isMeant: voice.isMeant, isGuess: voice.isGuess) }
        live.submit("what is six times seven")
        try await until { live.phase == .finished }
        room.voice.workEnded(asking: false, led: true)
        let count = sent.withLock { $0.count }
        room.voice.hear(.began)
        for words in ["I", "I told him", others] { room.voice.hear(.words(words)); await room.settle() }
        room.voice.hear(.paused(Words(others)))
        room.voice.hear(.ended(Words(others)))
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.withLock { $0.count } == count && !live.running && live.message == "It is 42.")
        // What is not ruled out goes on, so this test would notice.
        await room.say("And times two")
        await room.answer("And times two", true)
        try await until { sent.withLock { $0.contains { $0.contains("And times two") } } }
        #expect(sent.withLock { !$0.contains { $0.contains("wedding") } })
        live.stop()
    }

    /// Words that were taken back are no news. Otherwise the last task would seem to have ended just now, again and again.
    @Test func wordsThatWereNothingLeaveTheTimeOfTheAnswer() async throws {
        let plan = FictionalPlan(), asked = OSAllocatedUnfairLock(initialState: [String]()), calls = OSAllocatedUnfairLock(initialState: 0)
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        try await until { !studio.pending }
        let live = LiveSession(studio: studio, world: StillWorld(), mind: { _ in
            let isFirst = calls.withLock { $0 += 1; return $0 == 1 }
            return AsyncThrowingStream { sink in
                if isFirst { sink.yield(.words("It is 42.", final: true)); sink.yield(.finished(LiveUsage())); sink.finish() } else { sink.yield(.searching) }
            }
        }, aside: { request in
            if case .user(let parts)? = request.fresh.first, case .text(let text)? = parts.first { asked.withLock { $0.append(text) } }
            return AsyncThrowingStream { sink in sink.yield(.words("no", final: false)); sink.finish() }
        }, reading: 0)
        live.submit("what is six times seven")
        try await until { live.phase == .finished }
        try await Task.sleep(for: .milliseconds(1100))
        let words = "so I told her that"
        live.hear(.began)
        live.hear(.words(words))
        try await until { calls.withLock { $0 } == 2 && live.status.contains("web") }
        _ = await live.isAimed(Words(words), sound: OtherSound(), before: []).value
        live.hear(.nothing)
        try await until { !live.running }
        _ = await live.isAimed(Words("add two"), sound: OtherSound(), before: []).value
        #expect(asked.withLock { $0.count { $0.contains("Volaire, 0 s ago") } == 0 && $0.count { $0.contains("s ago: “It is 42.”") } == 2 }, "\(asked.withLock { $0 })")
        live.stop()
    }

    /// Now and then no answer comes, and a request would be lost with it. So the question goes out once more.
    @Test func aLateAnswerIsAskedForAgain() async throws {
        let plan = FictionalPlan(), calls = OSAllocatedUnfairLock(initialState: 0), silent = OSAllocatedUnfairLock(initialState: 0)
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        try await until { !studio.pending }
        let live = LiveSession(studio: studio, world: StillWorld(), mind: { _ in AsyncThrowingStream { $0.finish() } }, aside: { _ in
            let number = calls.withLock { $0 += 1; return $0 }
            return AsyncThrowingStream { sink in
                if number <= silent.withLock({ $0 }) { return }
                sink.yield(.words("yes", final: false))
                sink.finish()
            }
        }, reading: 0)
        // As many questions as `count` get no answer.
        func ask(silent count: Int) async -> Bool? {
            calls.withLock { $0 = 0 }
            silent.withLock { $0 = count }
            return await live.isAimed(Words("skip this one"), sound: OtherSound(), before: []).value
        }
        let start = Date(), quick = await ask(silent: 0), isQuick = Date().timeIntervalSince(start) < 1.5
        #expect(quick == true && (calls.withLock { $0 } == 1 || !isQuick))
        let second = await ask(silent: 1)
        #expect(second == true && calls.withLock { $0 } == 2)
        let none = await ask(silent: 9)
        #expect(none == nil && calls.withLock { $0 } == 2)
        // Two that fail at once leave nothing to wait for. The line is down, and what was said waits for this.
        let down = LiveSession(studio: studio, world: StillWorld(), mind: { _ in AsyncThrowingStream { $0.finish() } }, aside: { _ in
            calls.withLock { $0 += 1 }
            return AsyncThrowingStream { $0.finish(throwing: VoiceIssue.stopped) }
        }, reading: 0), before = Date()
        #expect(await down.isAimed(Words("skip this one"), sound: OtherSound(), before: []).value == nil)
        #expect(calls.withLock { $0 } == 4 && Date().timeIntervalSince(before) < 3.9)
    }

    /// The Mac is locked while somebody else says something that only sounds like a request.
    @Test func aGuessIsNoDraft() async {
        for isGuess in [true, false] {
            let room = Room(OtherSound(), isGuess ? ["Can you open the window": .likely] : [:])
            var left: [String] = []
            room.voice.left = { left.append($0) }
            if !isGuess { room.voice.rest(after: 60) }
            room.voice.hear(.began)
            room.voice.hear(.words("Can you open the window"))
            await room.settle()
            room.voice.away(true)
            #expect(left == (isGuess ? [] : ["Can you open the window"]))
        }
    }

    /// Once the model has said no to all of it, a new look at the same sentence does not start it again before the model agrees.
    @Test func aGuessDoesNotOverruleANo() async {
        let first = "Open the window please", all = first + " it is so warm in here"
        let room = Room(OtherSound(), [first: .likely, all: .likely])
        room.voice.hear(.began)
        room.voice.hear(.paused(Words(first)))
        await room.answer(first, false)
        #expect(room.heard.last == .nothing)
        let before = room.heard.count
        room.voice.hear(.paused(Words(all)))
        await room.settle()
        #expect(room.heard.count == before && room.asked == [first, all])
    }

    /// Two people talk while a question waits, and one says no to the other.
    @Test(arguments: [true, false]) func aNoBetweenPeopleIsNoAnswer(_ isAimed: Bool) async throws {
        let plan = FictionalPlan(), world = StillWorld()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        try await until { !studio.pending }
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let live = LiveSession(studio: studio, world: world, mind: { _ in AsyncThrowingStream { sink in
            sink.yield(.call(id: "a"))
            sink.yield(.commands("click 10,10 Send\n"))
            sink.yield(.finished(LiveUsage()))
            sink.finish()
        } }, reading: 0)
        let room = Room(OtherSound(), ["No": .likely, "Do you want some more coffee": .other])
        room.voice.heard = { [voice = room.voice] in live.hear($0, began: voice.began, isMeant: voice.isMeant, isGuess: voice.isGuess) }
        room.voice.meant = { live.meant() }
        live.submit("send this mail to Anna")
        func question() -> Int? { if case .confirming(_, let id, _) = live.phase { id } else { nil } }
        try await until { question() != nil }
        let id = question()
        await room.say("Do you want some more coffee")
        await room.say("No")
        #expect(question() == id)
        await room.answer("No", isAimed)
        // It answers the question and asks for nothing else.
        #expect((question() == id) != isAimed && world.steps.isEmpty && live.request == "send this mail to Anna")
        // A quiet room and a question just asked: the first no counts at once.
        if !isAimed {
            live.hear(.began)
            live.hear(.paused(Words("No")))
            #expect(question() != id)
        }
        live.stop()
    }

    // MARK: Always on

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition(), "waited in line \(line)")
    }

    private func voice(_ ear: @escaping @MainActor () throws -> any Ear) -> Voice {
        let voice = Voice(defaults: UserDefaults(suiteName: "volaire.test.\(UUID().uuidString)")!, othersSound: { OtherSound() }, reader: { nil }, ear: ear)
        voice.judge = { _, _, _ in Task { nil } }
        return voice
    }

    @Test func itListensUntilItIsSwitchedOff() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let voice = voice { try FileEar([], silence: 60) }
        #expect(voice.staysOn)
        // Nobody has asked for voice yet.
        voice.resume()
        #expect(voice.state == .off)
        voice.toggle()
        try await until { voice.state == .on }
        voice.rest(after: 0)
        voice.workEnded(asking: false, led: false)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(voice.state == .on)
        // Locked, and back again.
        voice.away(true)
        #expect(voice.state == .off && voice.wanted)
        voice.resume()
        #expect(voice.state == .off)
        voice.away(false)
        try await until { voice.state == .on }
        voice.toggle()
        #expect(voice.state == .off)
        voice.away(true)
        voice.away(false)
        voice.resume()
        #expect(voice.state == .off)
    }

    /// Headphones that are taken off, for one. Nobody should have to notice.
    @Test func itComesBackByItself() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let voice = voice {
            opened += 1
            if opened < 4 { throw VoiceIssue.microphone }
            return try FileEar([], silence: 60)
        }
        var went: [String] = []
        voice.wentOff = { went.append($0) }
        voice.pauses = [0.8, 0.8, 0.8]
        voice.toggle()
        try await until { opened == 1 }
        // The first time nothing is said about it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(voice.state == .opening)
        try await until { voice.state == .failed(.microphone) }
        #expect(opened == 2)
        try await until { voice.state != .failed(.microphone) }
        #expect(voice.state == .on && opened == 4 && went.count == 1)
        voice.close()
    }

    @Test func aMicrophoneThatIsSwitchedOffIsNotTriedAgain() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        for isPressed in [false, true] {
            var opened = 0
            let voice = voice { opened += 1; throw VoiceIssue.microphone }
            voice.pauses = [0.3]
            voice.toggle()
            try await until { opened == 1 }
            try await Task.sleep(for: .milliseconds(30))
            // The shortcut tries it at once, and the button ends it.
            if isPressed { voice.pauses = [600]; voice.summon(); try await until { opened > 1 } } else { voice.toggle(); #expect(voice.state == .off) }
            if !isPressed {
                let before = opened
                try await Task.sleep(for: .milliseconds(500))
                #expect(opened == before)
            }
            voice.close()
        }
        // Nor one that is not allowed.
        var opened = 0
        let voice = voice { opened += 1; throw VoiceIssue.denied }
        voice.pauses = [0.05]
        voice.toggle()
        try await until { voice.state == .failed(.denied) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(opened == 1)
    }

    /// A microphone that counts how often it is open.
    private final class SlowEar: Ear, @unchecked Sendable {
        private let count: OSAllocatedUnfairLock<Int>, seconds: Double
        private let state = OSAllocatedUnfairLock<(sink: AsyncThrowingStream<[Int16], any Error>.Continuation?, isClosed: Bool)>(uncheckedState: (nil, false))
        init(_ count: OSAllocatedUnfairLock<Int>, _ seconds: Double) { (self.count, self.seconds) = (count, seconds) }
        func open() async throws -> AsyncThrowingStream<[Int16], any Error> {
            count.withLock { $0 += 1 }
            try? await Task.sleep(for: .seconds(seconds))
            let (stream, sink) = AsyncThrowingStream<[Int16], any Error>.makeStream()
            if state.withLockUnchecked({ $0.sink = sink; return $0.isClosed }) { sink.finish() } else {
                // One that gives nothing for a while counts as broken, and on a busy Mac a while is soon over.
                Task { while case .enqueued = sink.yield((0..<1600).map { $0 % 2 == 0 ? 1 : -1 }) { try? await Task.sleep(for: .milliseconds(100)) } }
            }
            return stream
        }
        func close() {
            let (isNew, sink) = state.withLockUnchecked { state in defer { state.isClosed = true }; return (!state.isClosed, state.sink) }
            if isNew { count.withLock { $0 -= 1 } }
            sink?.finish()
        }
        func fail() { state.withLockUnchecked { $0.sink }?.finish(throwing: VoiceIssue.microphone) }
    }

    /// The shortcut is pressed while a second try is still opening the microphone.
    @Test func thereIsOnlyEverOneMicrophone() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var made = 0
        let open = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice {
            made += 1
            if made < 3 { throw VoiceIssue.microphone }
            return SlowEar(open, made == 3 ? 1 : 0)
        }
        voice.pauses = [0.05, 0.05, 600]
        voice.toggle()
        try await until { open.withLock { $0 } == 1 }
        #expect(voice.state == .failed(.microphone))
        voice.summon()
        try await until { voice.state == .on && open.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(made == 4 && open.withLock { $0 } == 1 && voice.state == .on)
        voice.toggle()
        #expect(voice.state == .off)
        try await until { open.withLock { $0 } == 0 }
    }

    /// The microphone comes back by itself. Work that ended meanwhile leaves nothing behind, and work that goes on can be corrected as before.
    @Test(arguments: [true, false]) func whatVolaireDoesWhileTheMicrophoneIsAwayCounts(_ hasEnded: Bool) async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var made = 0, heard: [Heard] = []
        let count = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice { made += 1; if made < 3 { throw VoiceIssue.microphone }; return SlowEar(count, 1) }
        voice.look = { _, _, _, _ in Task { .other } }
        voice.heard = { heard.append($0) }
        voice.pauses = [0.05, 0.05, 600]
        voice.toggle()
        try await until { count.withLock { $0 } == 1 }
        #expect(!voice.isOpen)
        voice.stay()
        if hasEnded { voice.workEnded(asking: false, led: true) }
        try await until { voice.state == .on }
        voice.addressed = .distantPast
        voice.hear(.began)
        voice.hear(.words("the other one please"))
        #expect(heard.contains { "\($0)".contains("other") } == !hasEnded)
        voice.close()
    }

    /// The pause before the next try is just over when the user clicks, and the Mac was busy for a moment.
    @Test(arguments: [true, false]) func aTryThatIsCalledOffAtTheLastMomentStaysOff(_ isLocked: Bool) async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let voice = voice { opened += 1; if opened == 1 { throw VoiceIssue.microphone }; return try FileEar([], silence: 60) }
        voice.pauses = [0.1]
        voice.toggle()
        try await until { opened == 1 }
        // The pause has begun. While the Mac is busy it ends, and the click comes first.
        try await Task.sleep(for: .milliseconds(20))
        usleep(250_000)
        if isLocked { voice.away(true) } else { voice.toggle() }
        #expect(voice.state == .off)
        try await Task.sleep(for: .milliseconds(500))
        #expect(voice.state == .off && opened == 1)
        voice.close()
    }

    /// It was to go off soon, and then the user wants it to stay on. Words that are taken back do not bring the old plan back.
    @Test(arguments: [true, false]) func whatIsToStayOnStaysOn(_ isInTheMiddle: Bool) async throws {
        let room = Room(OtherSound(), ["Open the window please": .likely])
        room.voice.stayOn(false)
        room.voice.rest(after: 0.2, upTo: 0.2)
        room.voice.heard = { [voice = room.voice] in if $0 == .nothing { voice.workEnded(asking: false, led: false) } }
        if !isInTheMiddle { room.voice.stayOn(true) }
        await room.say("Open the window please")
        if isInTheMiddle { room.voice.stayOn(true) }
        await room.answer("Open the window please", false)
        try await Task.sleep(for: .milliseconds(3300))
        #expect(room.voice.state == .on)
    }

    @Test func choosingALanguageDuringAFaultKeepsTrying() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let voice = voice { opened += 1; throw VoiceIssue.microphone }
        voice.arrange(["en_US", "de_DE"].map { .init(locale: Locale(identifier: $0), ready: true, used: false) })
        voice.pauses = [0.05, 600]
        voice.toggle()
        try await until { voice.state == .failed(.microphone) }
        let before = opened
        voice.choose(Locale(identifier: "de_DE"))
        try await until { opened > before }
        #expect(voice.wanted && voice.staysOn)
        voice.close()
    }

    /// A later try is opening the microphone, which takes a while, and the user chooses a language.
    @Test func aTryThatIsOpeningIsInUse() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let count = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice {
            opened += 1
            if opened < 3 { throw VoiceIssue.microphone }
            return SlowEar(count, 2)
        }
        voice.arrange(["en_US", "de_DE"].map { .init(locale: Locale(identifier: $0), ready: true, used: false) })
        voice.pauses = [0.05, 0.05, 600]
        voice.toggle()
        try await until { opened == 3 }
        #expect(!voice.isOpen && voice.isInUse)
        voice.choose(Locale(identifier: "de_DE"))
        try await until { opened == 4 }
        voice.close()
        #expect(!voice.isInUse)
    }

    @Test func switchingKeepListeningOffEndsTheTries() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let voice = voice { opened += 1; throw VoiceIssue.microphone }
        voice.pauses = [0.05, 0.4]
        voice.toggle()
        try await until { voice.state == .failed(.microphone) }
        voice.stayOn(false)
        try await Task.sleep(for: .milliseconds(900))
        #expect(opened == 2 && !voice.isInUse)
        voice.close()
    }

    /// After words have come, the next fault is a new one. It is tried again soon, and nothing is said about it.
    @Test func aMicrophoneThatWorkedIsGivenANewChance() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let count = OSAllocatedUnfairLock(initialState: 0)
        var ear: SlowEar?
        let voice = voice {
            opened += 1
            if opened == 1 { throw VoiceIssue.microphone }
            let made = SlowEar(count, 0)
            ear = made
            return made
        }
        voice.pauses = [0.05, 600]
        voice.toggle()
        try await until { voice.state == .on }
        voice.hear(.began)
        voice.hear(.words("Open the budget"))
        voice.drop()
        ear?.fail()
        try await until { opened == 3 && voice.state == .on }
        voice.close()
    }

    // MARK: The whole app

    @MainActor private final class App {
        let desktop: Desktop, studio: Studio, voice: Voice, plan = FictionalPlan()
        init(_ ear: @escaping @MainActor () throws -> any Ear = { try FileEar([], silence: 60) }) async throws {
            plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
            studio = Studio(connection: plan)
            voice = Voice(defaults: UserDefaults(suiteName: "volaire.test.\(UUID().uuidString)")!, othersSound: { OtherSound() }, reader: { nil }, ear: ear)
            desktop = Desktop(studio: studio, voice: voice, mind: { _ in AsyncThrowingStream { $0.finish() } })
            voice.look = { _, _, _, _ in Task { .likely } }
            voice.judge = { _, _, _ in Task { try? await Task.sleep(for: .seconds(30)); return nil } }
            studio.signIn()
            while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
            // With a panel, this happens by itself.
            desktop.attend()
        }
        func end() {
            voice.close()
            desktop.live.stop()
        }
    }

    /// Everything that keeps it from listening ends by itself, and none of them ends another.
    @Test func itListensOnlyWhileItCouldDoSomething() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let app = try await App(), voice = app.voice, space = NSWorkspace.shared.notificationCenter
        app.desktop.watchForAbsence()
        voice.toggle()
        try await until { voice.state == .on }
        space.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await until { voice.state == .off }
        space.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        space.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(voice.state == .off)
        space.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try await until { voice.state == .on }
        // Without an account an unlock changes nothing, and the next sign-in does.
        app.studio.disconnect()
        try await until { !app.desktop.usesLive && voice.state == .off }
        space.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        space.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(voice.state == .off)
        app.plan.expiresAt = Date() + 300
        app.studio.signIn()
        try await until { !app.studio.pending }
        app.desktop.attend()
        try await until { voice.state == .on }
        app.end()
    }

    /// Somebody else talks while the user writes. Until it is certain that the words are for Volaire, the keyboard stays where it is.
    @Test func aGuessTakesNoKeys() async throws {
        let app = try await App()
        app.voice.hear(.ready)
        #expect(app.desktop.mayTakeKeys(false))
        for event in [Heard.began, .words("Can you open the window"), .paused(Words("Can you open the window"))] { app.voice.hear(event) }
        for _ in 0..<2000 where !app.voice.isGuess { try await Task.sleep(for: .milliseconds(1)) }
        #expect(app.voice.isGuess && !app.desktop.mayTakeKeys(true) && !app.desktop.mayTakeKeys(false))
        app.end()
    }

    /// The keyboard goes back as soon as it is certain, or work that needs it would wait for ever.
    @Test func theKeysGoBackOnceItIsCertain() async throws {
        let app = try await App(), live = app.desktop.live
        var asked: [Bool] = []
        live.spoken = { asked.append($0) }
        live.hear(.began)
        live.hear(.paused(Words("Open the budget")), isGuess: true)
        let before = asked.count
        live.meant()
        #expect(asked.count == before + 1 && asked.last == true)
        live.meant()
        #expect(asked.count == before + 1)
        app.end()
    }

    /// Escape gives the keyboard back and nothing else: what was typed stays, and so does the microphone, even while it is being tried again.
    @Test func escapeKeepsTheDraftAndTheMicrophone() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        var opened = 0
        let app = try await App { opened += 1; throw VoiceIssue.microphone }
        app.voice.pauses = [0.05, 0.6]
        app.voice.toggle()
        try await until { app.voice.state == .failed(.microphone) }
        app.desktop.took(keys: true)
        app.desktop.goal = "write to Anna"
        app.desktop.escape()
        #expect(app.desktop.goal == "write to Anna" && app.voice.wanted)
        try await until { opened == 3 }
        app.end()
    }

    /// While somebody writes it goes on listening, but the words have to show whom they are for.
    @Test func writingTakesNoWordsForGranted() async {
        let room = Room()
        room.voice.rest(after: 60)
        room.voice.unattend()
        await room.say("Make it yellow")
        #expect(room.heard == [.ready] && room.asked == ["Make it yellow"])
    }
}

/// What this Mac decides by itself.
@Suite(.timeLimit(.minutes(1))) struct DoorkeeperTests {
    private func look(_ likelihood: Double?, _ state: Utterance.State = .idle, _ sound: Utterance.Sound = .quiet, ago: Double = 0, isWhole: Bool = true) -> Addressee.Look? {
        Doorkeeper.look(at: Utterance(words: "x", state: state, ago: ago, sound: sound), isWhole: isWhole) { _ in likelihood }
    }

    @Test func onlyWhatTheGuessIsSureOfIsDecidedHere() {
        #expect(look(0.9) == .likely && look(0.55) == .open && look(0.08) == .open && look(0.05) == .other && look(nil) == nil)
        // The first words wait for the rest, unless they could well be for Volaire.
        #expect(look(0.7, isWhole: false) == .likely && look(0.4, isWhole: false) == .open && look(0.2, isWhole: false) == .other)
        #expect(look(0.9, .idle, .call) == .likely && look(0.2, .idle, .call) == .open && look(0.08, .idle, .call) == .other)
    }

    /// A question about what Volaire has just shown sounds like any other. In a call the bar stays where it is.
    @Test func moreIsAskedJustAfterATask() {
        #expect(look(0.05, .done, ago: 20) == .open && look(0.02, .done, ago: 20) == .other && look(0.05, .done, ago: 60) == .other)
        #expect(look(0.05, .done, .call, ago: 20) == .other && look(0.2, .done, ago: 20, isWhole: false) == .other)
    }

    /// “The fifteenth” can only be understood by whoever knows the question.
    @Test func nothingIsRuledOutWhileVolaireWorksOrAsks() {
        for state in [Utterance.State.working, .asked] {
            #expect(look(0.01, state) == .open && look(0.01, state, isWhole: false) == .open && look(0.01, state, .music) == .open)
            // But in a call people talk to each other.
            #expect(look(0.01, state, .call) == .other)
        }
        // Nobody answers a question after an hour, but it can still be there.
        #expect(look(0.01, .asked, ago: 280) == .open && look(0.01, .asked, ago: 320) == .other && look(0.01, .working, ago: 320) == .open)
        #expect(look(0.01, .done) == .other)
    }

    // MARK: The guess

    private static let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Hunch.bin")

    @Test func aBrokenFileIsNoNetwork() throws {
        let data = try Data(contentsOf: Self.file), net = try #require(Hunch.Net(data))
        #expect(net.parts.count == 3 && net.mean.count == Hunch.inputs)
        for broken in [Data(), data.prefix(3), data.prefix(11), data.prefix(5000), data.dropLast(), data + [1], Data([1]) + data.dropFirst(), data.prefix(12 + 4 * Hunch.inputs)] { #expect(Hunch.Net(broken) == nil) }
        let value = net.value([Float](repeating: 0, count: Hunch.inputs))
        #expect(value > 0 && value < 1)
    }

    /// It learned from Latin letters only, and takes everything else for a request. So it says nothing, and in a call Volaire has to be called.
    @Test(.enabled(if: Doorkeeper.hunch != nil)) func itKeepsQuietAboutAlphabetsItCannotRead() throws {
        let hunch = try #require(Doorkeeper.hunch)
        for words in ["你给你妈妈打电话了吗", "Ты позвонил своей маме", "هل اتصلت بوالدتك", "お母さんに電話した", "открой Excel пожалуйста", "你给 Elizabeth 打电话了吗", "Christopher 你在吗"] { #expect(hunch.likelihood(Utterance(words: words)) == nil) }
        for words in ["Annene telefon ettin mi", "ışığı söndür", "Öffne die Datei", "Mở tệp này", "15"] { #expect(hunch.likelihood(Utterance(words: words)) != nil) }
    }

    /// It reads so much at most. What came before gives way, and never the words said now.
    @Test(.enabled(if: Doorkeeper.hunch != nil)) func theWordsSaidNowAreAlwaysRead() throws {
        let hunch = try #require(Doorkeeper.hunch), digits = String(repeating: "4 7 1 9 ", count: 40), words = "open the budget"
        let long = hunch.numbers(for: Utterance(words: words, state: .done, request: digits, shown: digits, before: [.init(text: digits, isAimed: false)]))
        let short = hunch.numbers(for: Utterance(words: words))
        #expect(long[Hunch.width..<(2 * Hunch.width)].contains { $0 != 0 } && long.prefix(Hunch.width) == short.prefix(Hunch.width))
    }

    /// Every fourth of the scenes it was never trained with, because all of them take a while. They are hard on purpose. Everyday talk is easier.
    @Test(.enabled(if: Doorkeeper.hunch != nil)) func itGuessesRightOftenEnough() throws {
        struct Row: Decodable {
            let words: String, state: Utterance.State, request: String, shown: String, ago: Double, sound: Utterance.Sound, before: [Said], aimed: Bool, clear: Bool
            struct Said: Decodable {
                let line: Utterance.Line
                init(from decoder: any Decoder) throws {
                    var both = try decoder.unkeyedContainer()
                    line = Utterance.Line(text: try both.decode(String.self), isAimed: try both.decode(Bool.self))
                }
            }
        }
        let hunch = try #require(Doorkeeper.hunch), decoder = JSONDecoder()
        let all = try String(contentsOf: Self.file.deletingLastPathComponent().appending(path: "../Scripts/hunch/test.jsonl"), encoding: .utf8).split(separator: "\n").map { try decoder.decode(Row.self, from: Data($0.utf8)) }.filter(\.clear).enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        var right = 0, wrong = 0, mine = 0
        for row in all {
            let value = try #require(hunch.likelihood(Utterance(words: row.words, state: row.state, request: row.request, shown: row.shown, ago: row.ago, sound: row.sound, before: row.before.map(\.line))))
            if row.aimed { mine += 1 }
            if value >= Doorkeeper.likely { if row.aimed { right += 1 } else { wrong += 1 } }
        }
        #expect(mine == 41 && all.count == 83)
        #expect(right >= 22 && wrong <= 8, "\(right) right, \(wrong) wrong")
        // Asked on the real screen, and ruled out by the first network.
        let asked = Utterance(words: "When did she die?", state: .done, request: "Look up Ada Lovelace on Wikipedia in Chrome", shown: "Ada Lovelace’s Wikipedia page is open in Chrome.", ago: 12)
        #expect(Doorkeeper.look(at: asked, isWhole: true) == .open)
    }
}
