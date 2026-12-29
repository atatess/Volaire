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
    private var due: (until: Double, at: Double)?

    mutating func play(_ seconds: Double, _ level: Double) {
        let end = turns.time + seconds
        while turns.time < end - 0.001 {
            add(turns.sound(level, lasting: 0.02))
            if let until = turns.settle { turns.settle = nil; asked.append(until); due = (until, turns.time + delay) }
            // A word shows up 0.3 s after it was said.
            while given < words.count, turns.time >= words[given].to + 0.3, due == nil {
                let text = words[...given].drop { $0.from < settled }.map(\.text).joined(separator: " ")
                add(turns.wrote(Written(.first, text, from: words[given].from, to: words[given].to, settled: false, settledUntil: settled)))
                given += 1
            }
            if let due, turns.time >= due.at { settle(due.until) }
        }
    }

    private var settled = 0.0
    private mutating func settle(_ until: Double) {
        let new = words.filter { $0.from >= settled && $0.to <= until }
        given = max(given, words.filter { $0.to <= until }.count)
        due = nil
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
        case .words, .ready: nil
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
