import Foundation
import Testing
@testable import VolaireVoice

/// Sound and what a recogniser makes of it, with every time under control.
private struct Booth {
    var turns = Turns(), heard: [Heard] = [], settled = 0.0

    mutating func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    mutating func speak(_ seconds: Double) { play(seconds, -20) }
    mutating func rest(_ seconds: Double) { play(seconds, -70) }
    /// Words that are not settled yet.
    mutating func guess(_ text: String, _ from: Double, _ to: Double) { heard += turns.wrote(Written(.first, text, from: from, to: to, settled: false, settledUntil: settled)) }
    /// The recogniser is done with everything up to `until`, and has these words in it.
    mutating func settle(_ until: Double, _ words: [(text: String, from: Double, to: Double)], second: String? = nil) {
        settled = until
        if let second { heard += turns.wrote(Written(.second, second, from: words.first?.from ?? 0, to: until, settled: true, settledUntil: until)) }
        for word in words { heard += turns.wrote(Written(.first, word.text, from: word.from, to: word.to, settled: true, settledUntil: until, sure: 0.95)) }
        heard += turns.wrote(Written(.both, "", from: until, to: until, settled: true, settledUntil: until))
    }
    /// What has been reported since the last time.
    mutating func new() -> [Heard] { defer { heard = [] }; return heard }

    /// “We fire Anna”, half a second, “stop”. The words of the first part are settled by then, those of the stop are not.
    static func atTheStop(reads: Bool = false) -> Booth {
        var booth = Booth()
        if reads { booth.turns = Turns(reader: 0) }
        booth.rest(0.5)
        booth.speak(0.9)
        booth.rest(0.32)
        booth.settle(1.7, [("we fire Anna", 0.5, 1.4)])
        booth.rest(0.18)
        booth.speak(0.3)
        return booth
    }
}
private func text(_ heard: [Heard]) -> [String] {
    heard.compactMap { switch $0 {
    case .words(let text): text
    case .paused(let words), .missed(let words), .ended(let words): [words.text, words.other].compactMap { $0 }.joined(separator: " | ")
    default: nil
    } }
}
private func words(_ heard: Heard?) -> Words? { switch heard { case .paused(let words), .missed(let words), .ended(let words): words; default: nil } }

/// Every silence is a place where the sound can be cut, with the words before it, and so is this moment.
@Test func wordsTellWhereTheSoundCanBeCut() throws {
    var booth = Booth.atTheStop()
    #expect(booth.new() == [.began, .words("we fire Anna"), .paused(Words("we fire Anna"))])
    booth.rest(0.32)
    booth.settle(2.52, [("stop", 1.9, 2.2)])
    let cuts = try #require(words(booth.new().last)).cuts
    #expect(cuts.map(\.words) == [3, 4] && (1.4..<1.9).contains(cuts[0].at) && (2.2...2.52).contains(cuts[1].at), "\(cuts)")
}

@Test func afterACutNothingFromBeforeItComesBack() {
    var booth = Booth.atTheStop()
    booth.rest(0.32)
    booth.settle(2.52, [("stop", 1.9, 2.2)], second: "we fire Anna stop")
    let cut = words(booth.new().last)!.cuts.last!.at
    #expect(booth.turns.end(at: cut) == [.over(cut)])
    // It changes its mind about the old words, and one of them seems to be of the new sound.
    booth.guess("we are going to fire Anna stop", 0.5, 2.2)
    booth.rest(0.3)
    booth.speak(0.9)
    booth.settle(2.9, [("Anna stopped", 1.0, 2.9)])
    #expect(booth.new() == [.began])
    booth.guess("open the budget", 2.8, 3.7)
    booth.rest(0.32)
    booth.settle(4.0, [("open the budget", 2.8, 3.7)], second: "open a budget")
    booth.rest(1.5)
    let heard = booth.new()
    #expect(text(heard) == ["open the budget", "open the budget | open a budget", "open the budget | open a budget"], "\(heard)")
    // Counted from the cut as well.
    #expect(words(heard.last)?.breaks ?? [] == [] && words(heard.last)?.cuts.last?.words == 3, "\(heard)")
}

/// The stop is noticed late, and the request is already on its way.
@Test func whoeverHasGoneOnBeginsAtOnce() {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.settle(2.7, [("stop", 1.9, 2.2)])
    let missed = booth.new().first { if case .missed = $0 { true } else { false } }
    #expect(missed == nil, "Nothing is known of what follows yet.")
    booth.guess("open", 2.7, 3.0)
    let heard = booth.new(), cut = words(heard.first)!.cuts.last!
    #expect(heard == [.missed(Words("we fire Anna stop")), .words("we fire Anna stop open")] && cut.words == 4 && (2.2..<2.7).contains(cut.at), "\(heard)")
    // Everybody is told only once.
    booth.guess("open the", 2.7, 3.1)
    #expect(booth.new() == [.words("we fire Anna stop open the")])
    #expect(booth.turns.end(at: cut.at) == [.over(cut.at), .began, .words("open the")])
    booth.speak(0.4)
    booth.rest(0.32)
    booth.settle(booth.turns.time, [("open the budget", 2.7, 3.5)])
    booth.rest(1.5)
    #expect(text(booth.new()) == ["open the budget", "open the budget", "open the budget"])
}

/// On a very busy Mac, dictation is seconds behind, and the request is over before the stop is even guessed at. How far it had listened tells where the stop was.
@Test(arguments: [(2.4, true), (2.9, false)]) func aGuessThatComesSecondsLateStillHasItsPlace(_ heardUntil: Double, _ isKnown: Bool) throws {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.rest(0.32)
    _ = booth.new()
    booth.guess("stop", 1.7, heardUntil)
    // Nobody waits for ever until it is settled.
    booth.rest(0.7)
    let said = try #require(booth.new().compactMap(words).first), first = try #require(said.cuts.first { $0.words == 4 })
    #expect(said.text == "we fire Anna stop" && (2.2..<2.7).contains(first.at) == isKnown, "\(said.cuts)")
    guard isKnown else { return }
    // What comes now was said after it.
    _ = booth.turns.end(at: first.at)
    booth.settle(booth.turns.time, [("stop", 1.9, 2.2), ("open the budget", 2.7, 3.1)])
    booth.rest(1.5)
    #expect(words(booth.new().last)?.text == "open the budget")
}

/// The reader knows only English, and has something for a Turkish request at once. Dictation, which knows better, is far behind.
@Test(arguments: [0.4, 1.0, 2.0]) func aLanguageThatComesLateIsWaitedFor(_ lag: Double) throws {
    var booth = Booth()
    booth.turns = Turns(tongues: 2, reader: 0)
    func write(_ text: String, _ from: Double, _ to: Double, until: Double, sure: [Double] = [0.2, 0.9]) {
        for tongue in 0...1 { booth.heard += booth.turns.wrote(Written(.first, tongue == 0 ? "my" : text, from: from, to: to, settled: true, settledUntil: until, tongue: tongue, sure: sure[tongue])) }
        booth.heard += booth.turns.wrote(Written(.both, "", from: until, to: until, settled: true, settledUntil: until))
    }
    booth.rest(0.5)
    booth.speak(0.9)
    booth.rest(0.5)
    booth.speak(0.3)
    booth.rest(0.32)
    write("Ayşe'yi kovabiliriz", 0.5, 1.4, until: 1.7)
    write("dur", 1.9, 2.2, until: 2.5)
    booth.rest(0.7)
    booth.speak(0.9)
    booth.rest(0.32)
    let cut = try #require(booth.new().compactMap(words).last { $0.text.hasSuffix("dur") }?.cuts.first { $0.words == 3 }).at
    booth.heard += booth.turns.end(at: cut)
    let part = try #require(booth.turns.unread)
    booth.heard += booth.turns.read([ReadWord("Talk", from: 3.3, to: 3.6, sure: 0.4), ReadWord("ghost.", from: 3.6, to: 4.1, sure: 0.3)], in: part)
    booth.rest(lag)
    write("takvimi göster", 3.2, 4.1, until: booth.turns.time)
    booth.rest(1.5)
    let heard = booth.new()
    #expect(words(heard.last)?.text == "takvimi göster" && heard.contains { if case .ended = $0 { true } else { false } }, "\(heard)")
}

/// Words that are not settled do not say which of them were said before the silence. So it waits until they are.
@Test func nothingIsMissedWhileNobodyKnowsWhatWasSaidWhen() {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.guess("stop open", 1.9, 3.0)
    #expect(booth.new() == [.began, .words("we fire Anna"), .paused(Words("we fire Anna")), .words("we fire Anna stop open")])
    booth.settle(2.7, [("stop", 1.9, 2.2)])
    booth.guess("open the", 2.7, 3.0)
    #expect(booth.new() == [.words("we fire Anna stop"), .missed(Words("we fire Anna stop")), .words("we fire Anna stop open the")])
}

/// The second hearing has no times. It goes along when it has just as many words.
@Test(arguments: [("we fire Anna stop open", "we fire Anna stop"), ("we fire stop open", nil)]) func whatWasMissedHasASecondHearingToo(_ all: String, _ other: String?) {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.settle(2.7, [("stock", 1.9, 2.2)], second: all)
    booth.guess("open", 2.7, 3.0)
    #expect(booth.new().first { if case .missed = $0 { true } else { false } } == .missed(Words("we fire Anna stock", other: other)))
}

/// It has all been said and is over, or something else is being said by now.
@Test func aCutThatComesTooLateChangesNothing() {
    var booth = Booth.atTheStop()
    booth.rest(0.32)
    booth.settle(2.52, [("stop", 1.9, 2.2)])
    let cut = words(booth.new().last)!.cuts.last!.at
    booth.rest(1.5)
    #expect(booth.new().last == .ended(Words("we fire Anna stop")))
    #expect(booth.turns.end(at: cut) == [.over(cut)])
    booth.speak(0.6)
    booth.guess("open the", 4.02, 4.6)
    #expect(booth.turns.end(at: cut) == [.over(cut)])
    booth.guess("open the budget", 4.02, 4.6)
    #expect(booth.new() == [.began, .words("open the"), .words("open the budget")])
}

/// Asked a second time, in the middle of a new word, the recogniser would tear it apart.
@Test func aCutAsksForNothingThatIsOnItsWay() {
    var booth = Booth.atTheStop()
    booth.rest(0.32)
    let asked = booth.turns.settle
    booth.turns.settle = nil
    booth.guess("stop", 1.9, 2.2)
    #expect(asked != nil && booth.turns.end(at: 2.3) == [.over(2.3)])
    booth.speak(0.3)
    booth.rest(0.2)
    #expect(booth.turns.settle == nil)
}

/// The recogniser still guesses at the stop itself. That guess was about the time before the cut, and another one can be about the time after it.
@Test(arguments: [(1.9, false), (2.4, true)]) func onlyAGuessFromAfterACutOutlastsIt(_ from: Double, _ stays: Bool) {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.guess("open the", from, 3)
    _ = booth.new()
    booth.heard += booth.turns.end(at: 2.35)
    booth.speak(0.3)
    booth.rest(0.32)
    #expect(text(booth.new()).contains { $0.contains("open the") } == stays)
}

/// The same when somebody has said more since the stop, has paused again and just begins the next word.
@Test func aCutInTheNextWordAsksForNothing() {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.rest(0.32)
    let asked = booth.turns.settle
    booth.turns.settle = nil
    booth.speak(0.04)
    #expect(asked != nil && booth.turns.end(at: 2.35) == [.over(2.35), .began])
    booth.speak(0.02)
    #expect(booth.turns.settle == nil)
}

/// The reader begins anew at the cut, and what it is still reading then is of no use to anybody.
@Test func theReaderBeginsAtTheCutToo() throws {
    var booth = Booth.atTheStop(reads: true)
    booth.rest(0.5)
    booth.speak(0.6)
    let old = try #require(booth.turns.unread)
    let cut = 2.35
    _ = booth.new()
    #expect(booth.turns.end(at: cut) == [.over(cut), .began] && old.lowerBound < 0.6)
    #expect(booth.turns.read([ReadWord("we", from: 0.5, to: 0.8, sure: 0.9), ReadWord("stop", from: 1.9, to: 2.2, sure: 0.9), ReadWord("open", from: 2.7, to: 3, sure: 0.9)], in: old).isEmpty)
    let part = try #require(booth.turns.unread)
    #expect(part.lowerBound == cut && booth.turns.needs <= cut)
    booth.rest(0.3)
    let whole = try #require(booth.turns.unread), heard = booth.turns.read([ReadWord("Open", from: 2.7, to: 3, sure: 0.9), ReadWord("Spotify.", from: 3, to: 3.3, sure: 0.9)], in: whole)
    #expect(text(heard).allSatisfy { $0 == "Open Spotify." } && !heard.isEmpty, "\(heard)")
}

/// Later silences are still places to cut after a first cut.
@Test func oneCutCanFollowAnother() {
    var booth = Booth.atTheStop()
    booth.rest(0.5)
    booth.speak(0.4)
    booth.rest(0.5)
    booth.speak(0.4)
    booth.settle(2.7, [("stop", 1.9, 2.2)])
    #expect(booth.turns.end(at: 2.35).first == .over(2.35))
    booth.settle(3.6, [("open that", 2.7, 3.1)])
    booth.rest(0.32)
    booth.settle(booth.turns.time, [("cancel", 3.6, 4)])
    let last = words(booth.new().last)
    #expect(last?.text == "open that cancel" && last?.breaks == [2] && last?.cuts.filter { $0.words > 0 }.map(\.words) == [2, 3], "\(String(describing: last))")
}

/// The reader hears the end of the stop once more otherwise, and writes a word for it.
@Test func theReaderNeverReadsAcrossACut() throws {
    var booth = Booth.atTheStop(reads: true)
    booth.rest(0.32)
    #expect(booth.turns.end(at: 2.35) == [.over(2.35)])
    booth.speak(0.6)
    #expect(try #require(booth.turns.unread).lowerBound == 2.35)
}

/// It is slow, so more has been said since the stop, with a pause in it.
@Test func theReaderKnowsTheSilencesAfterACut() throws {
    var booth = Booth.atTheStop(reads: true)
    for _ in 0..<2 {
        booth.rest(0.5)
        booth.speak(0.4)
    }
    _ = booth.turns.end(at: 2.35)
    booth.rest(0.32)
    let part = try #require(booth.turns.unread)
    booth.heard += booth.turns.read([ReadWord("Open", from: 2.7, to: 2.9, sure: 0.9), ReadWord("that.", from: 2.9, to: 3.1, sure: 0.9), ReadWord("Cancel.", from: 3.6, to: 4, sure: 0.9)], in: part)
    booth.settle(booth.turns.time, [])
    booth.rest(0.1)
    let last = words(booth.new().last)
    #expect(last?.text == "Open that. Cancel." && last?.breaks == [2], "\(String(describing: last))")
}

/// On a busy Mac every answer of the reader can come in a pause. Somebody who speaks on for seconds has still not finished.
@Test func aSlowReaderEndsNobodysSentence() throws {
    var booth = Booth(), said: [ReadWord] = []
    booth.turns = Turns(reader: 0)
    booth.rest(0.5)
    for number in 1...10 {
        let from = booth.turns.time
        booth.speak(0.4)
        said.append(ReadWord("word\(number)", from: from, to: from + 0.4, sure: 0.95))
        booth.rest(0.34)
        if let part = booth.turns.unread { booth.heard += booth.turns.read(said, in: part) }
        if booth.turns.settle != nil { booth.turns.settle = nil; booth.settle(booth.turns.time, []) }
    }
    #expect(!booth.new().contains { if case .ended = $0 { true } else { false } })
}

/// It has written a word once, and is believed when it does so again. Until then nobody says that there was nothing.
@Test func aWordThatIsReadOnceIsNotNothing() throws {
    var booth = Booth()
    booth.turns = Turns(reader: 0)
    booth.rest(0.5)
    booth.speak(0.6)
    let part = try #require(booth.turns.unread)
    booth.heard += booth.turns.read([ReadWord("Open", from: 0.6, to: 1, sure: 0.9)], in: part)
    booth.speak(1.4)
    #expect(!booth.new().contains(.nothing))
}
