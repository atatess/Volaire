import Foundation
import Testing
@testable import VolaireVoice

/// Plays loudness and results to the turn taker on one clock.
private struct Stage {
    var turns = Turns()
    var heard: [(at: Double, what: Heard)] = []
    var asked: [Double] = []
    /// How long after a request the recogniser settles its words.
    var delay = 0.15
    /// What it writes, and the sound it belongs to.
    var words: [(text: String, from: Double, to: Double)] = []
    var second: String?
    private var given = 0
    /// It answers one after the other, however late.
    private var due: [(until: Double, at: Double)] = []

    mutating func play(_ seconds: Double, _ level: Double) {
        let end = turns.time + seconds
        while turns.time < end - 0.001 {
            add(turns.sound(level, lasting: 0.02))
            if let until = turns.settle { turns.settle = nil; asked.append(until); due.append((until, turns.time + delay)) }
            // A word shows up 0.3 s after it was said.
            while given < words.count, turns.time >= words[given].to + 0.3, due.isEmpty {
                let text = words[...given].drop { $0.from < settled }.map(\.text).joined(separator: " ")
                add(turns.wrote(Written(.first, text, from: words[given].from, to: words[given].to, settled: false, settledUntil: settled)))
                given += 1
            }
            if let next = due.first, turns.time >= next.at { due.removeFirst(); settle(next.until) }
        }
    }

    private var settled = 0.0
    private mutating func settle(_ until: Double) {
        let new = words.filter { $0.from >= settled && $0.to <= until }
        given = max(given, words.filter { $0.to <= until }.count)
        settled = until
        guard let first = new.first, let last = new.last else {
            return add(turns.wrote(Written(.first, "", from: until, to: until, settled: true, settledUntil: until)))
        }
        if let second { add(turns.wrote(Written(.second, second, from: first.from, to: last.to, settled: true, settledUntil: until))) }
        add(turns.wrote(Written(.first, new.map(\.text).joined(separator: " "), from: first.from, to: last.to, settled: true, settledUntil: until)))
    }

    private mutating func add(_ new: [Heard]) { heard += new.map { (turns.time, $0) } }

    mutating func say(_ text: String) {
        for word in text.split(separator: " ") {
            words.append((String(word), turns.time, turns.time + 0.3))
            play(0.25, -20)
            play(0.05, -60)
        }
    }

    var kinds: [String] {
        heard.compactMap { switch $0.what {
        case .began: "began"
        case .words, .ready, .missed, .over: nil
        case .paused(let words): "paused " + words.text
        case .ended(let words): "ended " + words.text
        case .nothing: "nothing"
        } }
    }
    func time(_ what: (Heard) -> Bool) -> Double? { heard.first { what($0.what) }?.at }
}

private func isEnd(_ heard: Heard) -> Bool { if case .ended = heard { true } else { false } }
private func isPause(_ heard: Heard) -> Bool { if case .paused = heard { true } else { false } }

@Test func oneSentenceBeginsPausesAndEndsOnce() throws {
    var stage = Stage()
    stage.play(0.5, -70)
    stage.say("Open Spotify")
    let over = stage.turns.time
    stage.play(3, -70)
    #expect(stage.kinds == ["began", "paused Open Spotify", "ended Open Spotify"])
    #expect(try #require(stage.time { $0 == .began }) < 0.65)
    #expect(try #require(stage.time(isPause)) - over < 0.5)
    let end = try #require(stage.time(isEnd)) - over
    #expect(end > 1 && end < 1.3)
}

@Test func wordsShowWhileTheyAreSpoken() {
    var stage = Stage()
    stage.say("Find the cheapest bus")
    #expect(stage.heard.contains { $0.what == .words("Find the") })
    #expect(!stage.heard.contains { isPause($0.what) })
}

@Test func moreWordsAfterAPauseBelongToTheSameRequest() {
    var stage = Stage()
    stage.say("Open Spotify")
    stage.play(0.7, -70)
    stage.say("and play Duman")
    stage.play(3, -70)
    #expect(stage.kinds == ["began", "paused Open Spotify", "paused Open Spotify and play Duman", "ended Open Spotify and play Duman"])
}

@Test func aLongSilenceStartsAnotherRequest() {
    var stage = Stage()
    stage.say("Open Spotify")
    stage.play(2, -70)
    stage.say("Stop")
    stage.play(2, -70)
    #expect(stage.kinds == ["began", "paused Open Spotify", "ended Open Spotify", "began", "paused Stop", "ended Stop"])
}

@Test func someoneWhoIsLookingForAWordGetsMoreTime() throws {
    var stage = Stage()
    stage.say("Send it to")
    let over = stage.turns.time
    stage.play(1.8, -70)
    #expect(stage.kinds == ["began", "paused Send it to"])
    stage.play(1, -70)
    #expect(try #require(stage.time(isEnd)) - over > 2)
    // “Which language is it written in?” is complete.
    var question = Stage()
    question.second = "What is it written in?"
    question.say("What is it written in")
    let end = question.turns.time
    question.play(3, -70)
    #expect(try #require(question.time(isEnd)) - end < 1.3)
}

@Test func aKeyIsNoSpeech() {
    var stage = Stage()
    stage.play(1, -70)
    for _ in 0..<8 { stage.play(0.04, -25); stage.play(0.3, -70) }
    #expect(stage.kinds.isEmpty)
}

@Test func aSoundWithoutWordsIsNothing() throws {
    var stage = Stage()
    stage.play(0.5, -70)
    stage.play(0.4, -20)
    stage.play(3, -70)
    #expect(stage.kinds == ["began", "nothing"])
    #expect(try #require(stage.time { $0 == .nothing }) < 2)
}

@Test func oneShortWordFromASlowRecogniserIsNotLost() throws {
    for delay in [0.9, 1.5, 2.3] {
        var stage = Stage()
        stage.delay = delay
        stage.play(0.5, -70)
        stage.say("Stop")
        let over = stage.turns.time
        stage.play(4, -70)
        #expect(stage.kinds.suffix(3) == ["began", "paused Stop", "ended Stop"], "\(delay): \(stage.kinds)")
        #expect(try #require(stage.time(isPause)) - over < delay + 0.5)
        // Meanwhile a sound holds nothing up for long.
        #expect(stage.kinds.contains("nothing") == (delay > 1))
    }
}

@Test func aSoundIsGivenUpEvenIfTheRecogniserNeverAnswers() {
    var stage = Stage()
    stage.delay = 60
    stage.play(0.5, -70)
    stage.play(0.4, -20)
    stage.play(5, -70)
    #expect(stage.kinds == ["began", "nothing"] && stage.asked.count == 1)
    stage.play(0.4, -20)
    #expect(stage.kinds == ["began", "nothing", "began"])
}

@Test func musicHoldsNothingUpAndWordsOverItStillCount() throws {
    var stage = Stage()
    stage.play(2, -5)
    #expect(stage.kinds == ["began", "nothing"])
    #expect(try #require(stage.time { $0 == .nothing }) < 1.8)
    stage.words = [("Stop", stage.turns.time, stage.turns.time + 0.3), ("now", stage.turns.time + 0.3, stage.turns.time + 0.6)]
    stage.play(4, -5)
    #expect(stage.kinds == ["began", "nothing", "began", "paused Stop now", "ended Stop now"])
    // Every line of a song begins anew, so each can be told apart from someone who speaks to Volaire.
    let time = stage.turns.time
    stage.words.append(("again", time, time + 0.3))
    stage.play(4, -5)
    #expect(stage.kinds.suffix(3) == ["began", "paused again", "ended again"], "\(stage.kinds)")
}

@Test func settlingTheWordsOverMusicDoesNotStartTheWaitAgain() throws {
    var turns = Turns(), heard: [(at: Double, what: Heard)] = []
    func play(_ seconds: Double) {
        for _ in 0..<Int((seconds / 0.02).rounded()) {
            heard += turns.sound(-5, lasting: 0.02).map { (turns.time, $0) }
            guard let until = turns.settle else { continue }
            turns.settle = nil
            // The settled words are a little different.
            heard += turns.wrote(Written(.first, "Stop now.", from: 0.2, to: 0.8, settled: true, settledUntil: until)).map { (turns.time, $0) }
        }
    }
    play(1)
    heard += turns.wrote(Written(.first, "Stop now", from: 0.2, to: 0.8, settled: false, settledUntil: 0)).map { (turns.time, $0) }
    play(4)
    #expect(try #require(heard.first { isPause($0.what) }).at < 3.2)
    #expect(try #require(heard.first { isEnd($0.what) }).at < 4)
}

@Test func wordsThatAreTakenBackWereNothing() {
    var turns = Turns(), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    play(0.6, -20)
    heard += turns.wrote(Written(.first, "so I told", from: 0, to: 0.6, settled: false, settledUntil: 0))
    heard += turns.wrote(Written(.first, "", from: 0, to: 0.6, settled: true, settledUntil: 0.6))
    play(2, -70)
    #expect(heard == [.began, .words("so I told"), .nothing])
}

@Test func silenceAfterSettledWordsEndsTheRequestInTime() throws {
    var turns = Turns(), heard: [(Double, Heard)] = []
    for _ in 0..<50 { heard += turns.sound(-20, lasting: 0.02).map { (turns.time, $0) } }
    // The words are settled a little too early, and nothing more is written about the silence after them.
    heard += turns.wrote(Written(.first, "Open Notes", from: 0, to: 0.9, settled: true, settledUntil: 0.9)).map { (turns.time, $0) }
    for _ in 0..<100 {
        heard += turns.sound(-70, lasting: 0.02).map { (turns.time, $0) }
        if let until = turns.settle {
            turns.settle = nil
            heard += turns.wrote(Written(.both, "", from: until, to: until, settled: true, settledUntil: until)).map { (turns.time, $0) }
        }
    }
    let end = try #require(heard.first { isEnd($0.1) }).0
    #expect(end > 2 && end < 2.2)
}

@Test func theRoomMayBecomeLouder() {
    var stage = Stage()
    stage.play(1, -70)
    stage.play(20, -45)
    let before = stage.kinds.count
    stage.say("Open Spotify")
    stage.play(2.5, -45)
    #expect(stage.kinds.dropFirst(before).contains("ended Open Spotify"))
    #expect(stage.kinds.count == before + 3)
}

@Test func aWordInventedInTheSilenceIsDropped() {
    var stage = Stage()
    stage.say("Open Spotify")
    stage.play(0.8, -70)
    let heard = stage.turns.wrote(Written(.first, "no", from: stage.turns.time - 0.3, to: stage.turns.time, settled: true, settledUntil: stage.turns.time))
    #expect(!heard.contains { if case .words = $0 { true } else { false } })
    stage.play(2, -70)
    #expect(stage.kinds.last == "ended Open Spotify")
}

/// Settles “Open Spotify” at the first pause. After it the recogniser begins anew, with whatever there is.
private func afterASentence(_ sound: Double = 0.3) -> Stage {
    var stage = Stage()
    stage.say("Open Spotify")
    stage.play(0.6, -70)
    stage.play(sound, -30)
    return stage
}

@Test func aBreathAfterASentenceIsNoNo() {
    // What the recogniser wrote for a breath, a hum and a key, and how sure it was.
    for (text, sure) in [("no", 0.4), ("No.", 0.14), ("oh", 0.49), ("no 0", 0.31)] {
        var stage = afterASentence()
        let time = stage.turns.time
        #expect(stage.turns.wrote(Written(.first, text, from: time - 0.3, to: time, settled: false, settledUntil: time - 0.4)).isEmpty)
        stage.play(0.32, -70)
        _ = stage.turns.wrote(Written(.first, text, from: time - 0.3, to: time, settled: true, settledUntil: stage.turns.time, sure: sure))
        stage.play(2, -70)
        #expect(stage.kinds.last == "ended Open Spotify", "\(text): \(stage.kinds)")
        #expect(!stage.heard.contains { if case .words(let words) = $0.what { words.lowercased().hasSuffix(text) } else { false } })
    }
}

/// On a busy Mac, the word that everything is settled can come after the next noise.
@Test func aBreathIsNoNoWhenTheNoticeIsLate() {
    var turns = Turns(), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    play(1, -20)
    play(0.34, -70)
    heard += turns.wrote(Written(.first, "Open Spotify", from: 0, to: 1, settled: true, settledUntil: 1, sure: 0.95))
    play(0.3, -70)
    play(0.3, -30)
    heard += turns.wrote(Written(.first, "No.", from: 1.64, to: 1.94, settled: true, settledUntil: 1.94, sure: 0.13))
    heard += turns.wrote(Written(.both, "", from: 1.3, to: 1.3, settled: true, settledUntil: 1.94))
    play(0.5, -70)
    heard += turns.wrote(Written(.both, "", from: 0, to: 0, settled: true, settledUntil: turns.time))
    play(2.5, -70)
    #expect(heard.last == .ended(Words("Open Spotify")), "\(heard)")
}

@Test func aGuessTheRecogniserTakesBackDoesNotStay() {
    var stage = afterASentence()
    let time = stage.turns.time
    _ = stage.turns.wrote(Written(.first, "no", from: time - 0.3, to: time, settled: false, settledUntil: time - 0.4))
    stage.play(0.34, -70)
    // It says only that everything is settled, and nothing of the word.
    _ = stage.turns.wrote(Written(.both, "", from: stage.turns.time, to: stage.turns.time, settled: true, settledUntil: stage.turns.time))
    stage.play(2, -70)
    #expect(stage.kinds.last == "ended Open Spotify", "\(stage.kinds)")
}

@Test func aNoThatWasSaidStillCounts() {
    for (text, sure) in [("no", 0.9), ("no no", 0.94), ("Stop.", 0.3), ("dur", 0.3), ("no the other one", 0.5)] {
        var stage = afterASentence()
        let time = stage.turns.time
        stage.play(0.32, -70)
        stage.heard += stage.turns.wrote(Written(.first, text, from: time - 0.3, to: time, settled: true, settledUntil: stage.turns.time, sure: sure)).map { (time, $0) }
        stage.play(2.4, -70)
        #expect(stage.kinds.last == "ended Open Spotify " + text, "\(stage.kinds)")
    }
}

@Test func anUnsureWordInTheMiddleOfASentenceStays() {
    var turns = Turns(), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    play(1.5, -20)
    heard += turns.wrote(Written(.first, "Draw a path to", from: 0, to: 1, settled: true, settledUntil: 1, sure: 0.9))
    play(0.34, -70)
    heard += turns.wrote(Written(.first, "V2", from: 1, to: 1.5, settled: true, settledUntil: 1.82, sure: 0.4))
    play(2, -70)
    #expect(heard.last == .ended(Words("Draw a path to V2")), "\(heard)")
}

@Test func aSecondHearingOfABreathIsNoWordEither() {
    var stage = afterASentence()
    let time = stage.turns.time
    stage.play(0.32, -70)
    for text in [".", "Yeah."] { _ = stage.turns.wrote(Written(.second, text, from: time - 0.3, to: time, settled: true, settledUntil: stage.turns.time)) }
    _ = stage.turns.wrote(Written(.first, "", from: time - 0.3, to: time, settled: true, settledUntil: stage.turns.time))
    stage.play(2, -70)
    #expect(stage.heard.last?.what == .ended(Words("Open Spotify")), "\(stage.heard.last as Any)")
}

@Test func aSecondHearingIsKeptWhereItDiffers() {
    var stage = Stage()
    stage.second = "Open Spot if I."
    stage.say("Open Spotify")
    stage.play(2, -70)
    #expect(stage.heard.contains { $0.what == .paused(Words("Open Spotify", other: "Open Spot if I.")) })
    var same = Stage()
    same.second = "in.... open Spotify."
    same.say("Open Spotify")
    same.play(2, -70)
    #expect(same.heard.contains { $0.what == .ended(Words("Open Spotify")) })
}

@Test func aSlowRecogniserDoesNotHoldTheWordsBack() throws {
    var stage = Stage()
    stage.delay = 5
    stage.say("Open Spotify now please")
    let over = stage.turns.time
    stage.play(4, -70)
    #expect(try #require(stage.time(isPause)) - over < 1.1)
    let end = try #require(stage.time(isEnd)) - over
    #expect(end > 3 && end < 3.5)
}

@Test func aRequestDoesNotEndBeforeItsLastWordsAreThere() throws {
    var stage = Stage()
    stage.delay = 1.8
    stage.say("Find a bus and stop before choosing a seat")
    let over = stage.turns.time
    stage.play(3, -70)
    // The pause may come with the words so far. The rest follows in another one, and the end has them all.
    #expect(stage.kinds.last == "ended Find a bus and stop before choosing a seat")
    #expect(stage.kinds.filter { $0.hasPrefix("ended") }.count == 1)
    #expect(stage.kinds.suffix(2).first == "paused Find a bus and stop before choosing a seat")
    #expect(try #require(stage.time(isEnd)) - over < 2.3)
}

@Test func aRecogniserThatFallsBehindDoesNotEndASentenceInTheMiddle() {
    var turns = Turns(), heard: [Heard] = []
    func play(_ seconds: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(-20, lasting: 0.02) } }
    play(1)
    heard += turns.wrote(Written(.first, "Find a bus", from: 0, to: 0.7, settled: false, settledUntil: 0))
    // Someone goes on speaking, and for two seconds nothing is written.
    play(2)
    #expect(!heard.contains { isEnd($0) })
    heard += turns.wrote(Written(.first, "Find a bus and stop before choosing", from: 0, to: 2.6, settled: false, settledUntil: 0))
    play(0.5)
    #expect(!heard.contains { isEnd($0) })
    #expect(heard.contains(.words("Find a bus and stop before choosing")))
}

@Test func whatWasSaidBeforeTheMicrophoneWentOffStillCounts() {
    var stage = Stage()
    stage.say("Open Spotify now")
    stage.play(0.2, -70)
    #expect(stage.turns.finish() == [.ended(Words("Open Spotify"))])
    #expect(stage.turns.finish().isEmpty)
    var quiet = Turns()
    #expect(quiet.finish().isEmpty)
}

@Test func openEndsAreKnownInBothLanguages() {
    for text in ["Send it to", "Open Spotify and", "Spotify'ı aç ve", "Call it, um", "a list of milk,"] { #expect(Turns.asksForMore(text)) }
    for text in ["Send it to Ali", "Spotify'ı aç", "Stop.", "", "20"] { #expect(!Turns.asksForMore(text)) }
}

/// Whoever types makes a sound all the time. That is no reason to stay awake.
@Test func clicksAreNoReasonToStayAwake() {
    var turns = Turns()
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { _ = turns.sound(level, lasting: 0.02) } }
    play(1, -70)
    play(0.4, -20)
    #expect(!turns.isStill(for: 0))
    play(12, -70)
    #expect(turns.isStill(for: 6) && !turns.isStill(for: 12))
    for _ in 0..<5 {
        play(0.02, -20)
        #expect(turns.isStill(for: 6))
        play(1, -70)
    }
    // Somebody speaks.
    play(0.1, -20)
    #expect(!turns.isStill(for: 0.1))
}

@Test func whatTheSecondHearingMakesOfSilenceIsLeftOut() {
    for (written, meant) in [(".... Open the calculator", "Open the calculator"), ("in.... Show me the cheapest flight", "Show me the cheapest flight"), ("… Open it", "Open it"),
                             ("Open the calculator", "Open the calculator"), ("No. Not that one", "No. Not that one"), ("3.5 is enough", "3.5 is enough"), ("Wait... no", "Wait... no")] {
        #expect(Turns.withoutDots(written) == meant)
    }
}

/// Whoever goes on working while they speak must not have to wait, and the next request must not end up in this one.
@Test(arguments: [0.12, 0.2, 0.35, 0.7]) func typingDoesNotKeepASentenceOpen(_ gap: Double) {
    var stage = Stage()
    stage.play(1, -60)
    stage.say("open the budget")
    let end = stage.turns.time
    while stage.turns.time < end + 6 {
        stage.play(0.04, -25)
        stage.play(gap, -60)
    }
    #expect(stage.kinds.contains("ended open the budget"))
    let ended = stage.heard.first { if case .ended = $0.what { true } else { false } }?.at ?? .infinity
    #expect(ended < end + (gap < 0.15 ? 5.2 : 1.8), "\(ended - end)")
}

/// A word that begins just before the pause would count is not torn apart, so the recogniser is not asked for its last words then.
@Test(arguments: ["open", "would you please open"], [0.22, 0.24, 0.26, 0.28]) func aWordThatBeginsInTimeIsNoPause(_ first: String, _ silence: Double) {
    var stage = Stage()
    stage.play(1, -60)
    stage.say(first)
    stage.play(silence - 0.06, -60)
    stage.say("Spotify")
    #expect(stage.asked.isEmpty && stage.time(isPause) == nil, "\(stage.asked)")
    stage.play(2, -60)
    #expect(stage.kinds == ["began", "paused \(first) Spotify", "ended \(first) Spotify"], "\(stage.kinds)")
}

/// Sounds that are long enough for a word, but bring none, end it later. That is the only thing that does, so it must not take for ever.
@Test func noiseWithoutWordsDoesNotKeepASentenceOpenForEver() {
    var stage = Stage()
    stage.play(1, -60)
    stage.say("open the budget")
    let end = stage.turns.time
    while stage.turns.time < end + 9 {
        stage.play(0.1, -25)
        stage.play(0.36, -60)
    }
    let ended = stage.time(isEnd) ?? .infinity
    #expect(stage.kinds.contains("ended open the budget") && (end + 3..<end + 6.5).contains(ended), "\(ended - end)")
}

/// A soft “stop” is hardly louder than the room, and for less time than a click. It counts all the same when it is written before the end.
/// To wait longer for it brought nothing: with real recognisers, 52 of 60 such words were heard, and 54 without.
@Test(arguments: [0.02, 0.04, 0.06, 0.08, 0.14], [0.36, 0.44]) func aSoftWordAfterAPauseCounts(_ loud: Double, _ silence: Double) {
    var stage = Stage()
    stage.play(1, -60)
    stage.say("and that is why")
    stage.play(silence, -60)
    stage.words.append(("stop", stage.turns.time, stage.turns.time + 0.25))
    let at = stage.turns.time
    stage.play(loud, -40)
    stage.play(4, -60)
    #expect(stage.kinds == ["began", "paused and that is why", "paused and that is why stop", "ended and that is why stop"], "\(stage.kinds)")
    // It was said by itself. Without that pause it would be no stop.
    let words = stage.heard.compactMap { if case .paused(let words) = $0.what { words } else { nil } }.last
    #expect(words?.breaks == [4], "\(words?.breaks ?? [])")
    // The end comes as soon after it as after any other word.
    #expect((stage.time(isEnd) ?? .infinity) < at + loud + 1.8, "\((stage.time(isEnd) ?? .infinity) - at)")
}

/// On a busy Mac the recogniser answers late, and somebody can have gone on by then. The pause was there all the same, and only it makes this a stop.
@Test(arguments: [0.15, 0.4, 0.7, 1.2], [0.34, 0.5, 0.9]) func aPauseCountsHoweverSlowTheRecogniserIs(_ delay: Double, _ silence: Double) {
    var stage = Stage()
    stage.delay = delay
    stage.play(1, -60)
    stage.say("and that is why")
    stage.play(silence, -60)
    stage.say("stop")
    stage.play(5, -60)
    let last = stage.heard.compactMap { if case .ended(let words) = $0.what { words } else { nil } }.last
    #expect(last?.text == "and that is why stop" && last?.breaks == [4], "\(stage.heard.map(\.what))")
}

/// Music leaves no silence between words, so the time without new ones divides them.
@Test func aStopOverMusicIsApartFromTheTalkBeforeIt() {
    var stage = Stage()
    // Any softer, and it would soon pass for the noise of the room.
    let music = -10.0
    func say(_ text: String) {
        for word in text.split(separator: " ") {
            stage.words.append((String(word), stage.turns.time, stage.turns.time + 0.3))
            stage.play(0.3, music)
        }
    }
    stage.play(0.4, music)
    say("and that is why")
    stage.play(2.36, music)
    say("stop")
    stage.play(4, music)
    #expect(stage.heard.contains { if case .paused(let words) = $0.what { words.text == "and that is why stop" && words.breaks == [4] } else { false } }, "\(stage.heard)")
}

/// A click after the last word costs a moment at most, and more of them cost no more.
@Test(arguments: [0.32, 0.5, 0.8, 1.05]) func clicksAfterASentenceHardlyHoldItUp(_ first: Double) {
    for count in 1...6 {
        var stage = Stage()
        stage.play(1, -60)
        stage.say("open the budget")
        let end = stage.turns.time - 0.05
        stage.play(first - 0.05, -60)
        for _ in 0..<count {
            stage.play(0.02, -25)
            stage.play(0.3, -60)
        }
        stage.play(3, -60)
        let ended = (stage.time(isEnd) ?? .infinity) - end
        #expect(ended < 1.4, "\(count) from \(first): \(ended)")
        // Work has started long before that.
        #expect((stage.time(isPause) ?? .infinity) - end < 0.6)
    }
}

/// Somebody who thinks for a moment and goes on is still in the same sentence, also with a soft beginning.
@Test func aWordAfterAClickStillBelongsToTheSentence() {
    var stage = Stage()
    stage.play(1, -60)
    stage.say("open Spotify")
    stage.play(0.5, -60)
    stage.play(0.02, -25)
    stage.play(0.2, -60)
    stage.say("now")
    stage.play(3, -60)
    #expect(stage.kinds.filter { $0.hasPrefix("ended") } == ["ended open Spotify now"], "\(stage.kinds)")
}

/// The next word can begin just before the sentence would have ended. It takes a moment to tell a word from a click.
@Test func aWordThatBeginsInTimeKeepsTheSentenceOpen() {
    for silence in stride(from: 0.9, through: 1.02, by: 0.02) {
        var stage = Stage()
        stage.play(1, -60)
        stage.say("open Spotify")
        stage.play(silence, -60)
        stage.say("now")
        stage.play(3, -60)
        #expect(stage.kinds.filter { $0.hasPrefix("ended") } == ["ended open Spotify now"], "\(silence): \(stage.kinds)")
    }
}
