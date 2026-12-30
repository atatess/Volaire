import Foundation
import Testing
@testable import VolaireVoice

/// One sentence of a second, heard in two languages at once.
private struct Room {
    var turns = Turns(tongues: 2)
    var heard: [Heard] = []

    mutating func play(_ seconds: Double, _ level: Double) {
        for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) }
    }
    mutating func write(_ tongue: Int, _ text: String, sure: Double? = nil, source: Written.Source = .first, until: Double = 1) {
        heard += turns.wrote(Written(source, text, from: 0.1, to: 0.9, settled: sure != nil, settledUntil: sure == nil ? 0 : until, tongue: tongue, sure: sure))
    }
    /// Someone speaks for a second, and both languages write what they make of it.
    mutating func say(_ english: String, _ turkish: String) {
        play(1, -20)
        write(0, english)
        write(1, turkish)
        play(0.36, -70)
    }
    var end: Words? { heard.lazy.compactMap { if case .ended(let words) = $0 { words } else { nil } }.first }
    var ends: Int { heard.count { if case .ended = $0 { true } else { false } } }
    var shown: [String] { heard.compactMap { if case .words(let text) = $0 { text } else { nil } } }
}

@Test func theLanguageThatMakesSenseOfItCounts() {
    var room = Room()
    room.say("hey sap my knee eye ass", "Hesap makinesini aç")
    room.write(0, "hey sap my knee eye ass", sure: 0.24, until: 1.3)
    room.write(1, "Hesap makinesini aç", sure: 0.83, until: 1.3)
    room.play(3, -70)
    #expect(room.end == Words("Hesap makinesini aç", tongue: 1))
    #expect(room.ends == 1 && room.turns.tongue == 1)
    // The next one is shown in the same language from its first word on.
    #expect(room.shown.last == "Hesap makinesini aç")
}

@Test func theLanguageStaysWhenTheOtherIsHardlySurer() {
    var room = Room()
    room.say("Open Spotify", "Open Spotify aç")
    room.write(1, "Opun Spotify", sure: 0.62, until: 1.3)
    room.write(0, "Open Spotify", sure: 0.55, until: 1.3)
    #expect(room.shown.allSatisfy { $0 == "Open Spotify" })
    room.play(3, -70)
    // Both make sense of it, so what the other one heard is worth telling.
    #expect(room.end == Words("Open Spotify", other: "Opun Spotify", tongue: 0))
    #expect(room.turns.tongue == 0)
}

@Test func theSecondHearingComesFromTheSameLanguage() {
    var room = Room()
    room.say("move ali's foul", "Ali'nin dosyasını taşı")
    room.write(0, "move ali's file", sure: 0.2, source: .second, until: 1.3)
    room.write(1, "Alinin dosyasın taşı", sure: 0.5, source: .second, until: 1.3)
    room.write(0, "move ali's foul", sure: 0.22, until: 1.3)
    room.write(1, "Ali'nin dosyasını taşı", sure: 0.8, until: 1.3)
    room.play(3, -70)
    #expect(room.end == Words("Ali'nin dosyasını taşı", other: "Alinin dosyasın taşı", tongue: 1))
}

/// A cough can be a word in one of many languages.
@Test func aGuessInTheOtherLanguageIsNoSpeech() {
    var room = Room()
    room.play(1, -20)
    room.write(1, "hı")
    room.play(0.36, -70)
    room.write(0, "", sure: 0, until: 1.3)
    room.write(1, "hı", sure: 0.2, until: 1.3)
    room.play(3, -70)
    #expect(room.end == nil)
    #expect(room.heard.count { $0 == .nothing } == 1)
    #expect(room.shown.isEmpty)
}

/// One language can settle its words before the other has any.
@Test func aSentenceDoesNotEndBeforeItsLanguageHasWrittenIt() {
    var room = Room()
    room.play(1, -20)
    room.write(1, "Hesap makinesini aç")
    room.play(0.36, -70)
    room.write(0, "hey", sure: 0.1, until: 1.3)
    // Nothing ends with words that are probably of the wrong language.
    room.play(1.5, -70)
    #expect(room.end == nil)
    room.write(1, "Hesap makinesini aç", sure: 0.8, until: 1.3)
    room.play(3, -70)
    #expect(room.end?.text == "Hesap makinesini aç" && room.ends == 1)
}

/// “No” was open while Turkish had settled on “Ne” already.
@Test func aShortWordWaitsForItsOwnLanguage() {
    // The second was “Volaire”, said alone.
    for (english, sure, turkish, other) in [("No", 0.98, "Ne", 0.86), ("Valet", 0.52, "Play", 0.42)] {
        var room = Room()
        room.play(0.5, -20)
        room.write(0, english)
        room.write(1, turkish)
        room.play(0.36, -70)
        room.write(1, turkish, sure: other, until: 0.86)
        room.play(1.2, -70)
        #expect(room.end == nil && !room.shown.contains(turkish), "\(room.heard)")
        room.write(0, english, sure: sure, until: 0.86)
        room.play(2, -70)
        #expect(room.end?.text == english && room.end?.tongue == 0 && room.ends == 1, "\(room.heard)")
    }
    // One that never says how sure it is holds nothing up for ever.
    var stuck = Room()
    stuck.play(0.5, -20)
    stuck.write(0, "No")
    stuck.write(1, "Dur", sure: 0.98, until: 0.86)
    stuck.play(4, -70)
    #expect(stuck.end?.text == "Dur", "\(stuck.heard)")
    // One that is taken back holds nothing up at all.
    var back = Room()
    back.play(0.5, -20)
    back.write(0, "No")
    back.write(1, "Dur", sure: 0.98, until: 0.86)
    back.play(0.36, -70)
    back.heard += back.turns.wrote(Written(.both, "", from: 0, to: 0, settled: true, settledUntil: back.turns.time))
    back.play(0.9, -70)
    #expect(back.end?.text == "Dur", "\(back.heard)")
}

@Test func aSingleWordChangesTheLanguageOnlyWhenItIsClear() {
    // As both were heard: the first by an English voice, the others by a Turkish one.
    for (english, first, turkish, second, tongue) in [("Yes", 0.76, "Yer", 0.92, 0), ("Yeah", 0.8, "Yeter", 0.98, 1), ("Tell mom", 0.7, "Tamam", 0.99, 1), ("Door", 0.82, "Dur", 0.98, 1)] {
        var room = Room()
        room.say(english, turkish)
        room.write(0, english, sure: first, until: 1.3)
        room.write(1, turkish, sure: second, until: 1.3)
        room.play(3, -70)
        #expect(room.end?.tongue == tongue && room.end?.text == (tongue == 0 ? english : turkish), "\(room.heard)")
    }
}

/// With an accent, dictation can be surer of Turkish. The reader is never that sure of anything but English.
@Test func theReaderKnowsEnglishWhenItHearsIt() {
    for (sure, tongue) in [(0.92, 0), (0.6, 1)] {
        var turns = Turns(tongues: 2, reader: 0), heard: [Heard] = []
        func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
        play(1, -20)
        play(0.22, -70)
        heard += turns.read("Pull up my notes.".split(separator: " ").enumerated().map { ReadWord(String($1), from: 0.2 * Double($0), to: 0.2 * Double($0) + 0.18, sure: sure) }, in: 0..<turns.time)
        play(0.14, -70)
        heard += turns.wrote(Written(.first, "Pulapp mine oats", from: 0.1, to: 0.9, settled: true, settledUntil: 1.3, tongue: 0, sure: 0.3))
        heard += turns.wrote(Written(.first, "Pul ap may nots", from: 0.1, to: 0.9, settled: true, settledUntil: 1.3, tongue: 1, sure: 0.6))
        play(3, -70)
        guard case .ended(let words) = heard.last else { Issue.record("\(heard)"); continue }
        #expect(words.tongue == tongue && words.text == (tongue == 0 ? "Pull up my notes." : "Pul ap may nots"), "\(words)")
    }
}

/// Until a pause, English that nobody spoke would be shown for every Turkish sentence.
@Test func aWordThatBothHearInEnglishIsEnglish() {
    // The second is a stop, and the third is what the reader makes of Turkish.
    for (read, sureness, english, first, turkish, second, tongue) in [("Yes.", 0.8, "Yes", 0.55, "Yer", 0.82, 0), ("Door.", 0.8, "Door", 0.6, "Dur", 0.98, 1), ("Yes.", 0.5, "Yes", 0.55, "Yer", 0.82, 1)] {
        for home in [0, 1] {
            var room = Room()
            room.turns = Turns(tongues: 2, reader: 0)
            if home == 1 {
                room.say("Tell mom", "Tamam")
                room.write(0, "Tell mom", sure: 0.5, until: 1.3)
                room.write(1, "Tamam", sure: 0.99, until: 1.3)
                room.play(3, -70)
                #expect(room.turns.tongue == 1)
                room.heard = []
            }
            let from = room.turns.time
            func written(_ tongue: Int, _ text: String, _ sure: Double) -> Written { Written(.first, text, from: from + 0.1, to: from + 0.5, settled: true, settledUntil: from + 0.9, tongue: tongue, sure: sure) }
            room.play(0.5, -20)
            room.play(0.24, -70)
            if let part = room.turns.unread { room.heard += room.turns.read([ReadWord(read, from: from, to: from + 0.5, sure: sureness)], in: part) }
            room.play(0.12, -70)
            room.heard += room.turns.wrote(written(1, turkish, second))
            room.heard += room.turns.wrote(written(0, english, first))
            room.play(3, -70)
            #expect(room.end?.tongue == tongue, "\(read) \(sureness), before: \(home): \(room.heard)")
        }
    }
}

/// The reader writes nothing for “evet”, and neither does English dictation. That is no English word on which both agree.
@Test func nothingInEnglishIsNoAgreementOnEnglish() {
    for home in [0, 1] {
        var room = Room()
        room.turns = Turns(tongues: 2, reader: 0)
        if home == 1 {
            room.say("Tell mom", "Tamam")
            room.write(1, "Tamam", sure: 0.99, until: 1.3)
            room.play(3, -70)
            room.heard = []
        }
        let from = room.turns.time
        room.play(0.5, -20)
        room.play(0.24, -70)
        if let part = room.turns.unread { room.heard += room.turns.read([], in: part) }
        room.play(0.12, -70)
        for (tongue, text, sure) in [(1, "Evet", 0.97), (0, "", nil)] as [(Int, String, Double?)] {
            room.heard += room.turns.wrote(Written(.first, text, from: from + 0.1, to: from + 0.5, settled: true, settledUntil: from + 0.9, tongue: tongue, sure: sure))
        }
        room.play(3, -70)
        #expect(room.end?.text == "Evet" && room.end?.tongue == 1, "before: \(home): \(room.heard)")
    }
}

@Test func halfASentenceInAnotherLanguageIsNotShownAsEnglish() {
    var turns = Turns(tongues: 2, reader: 0), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    for until in [0.6, 0.8, 1.0] {
        play(until - turns.time, -20)
        heard += turns.read([ReadWord("Saifa", from: 0.1, to: 0.4, sure: 0.6), ReadWord("Yoshil", from: 0.4, to: 0.6, sure: 0.55)], in: 0..<turns.time)
    }
    play(0.36, -70)
    heard += turns.read([ReadWord("Saifa", from: 0.1, to: 0.4, sure: 0.6), ReadWord("Yoshil", from: 0.4, to: 0.6, sure: 0.55), ReadWord("Kaidash.", from: 0.6, to: 0.9, sure: 0.6)], in: 0..<turns.time)
    heard += turns.wrote(Written(.first, "sigh for a she kite", from: 0.1, to: 0.9, settled: true, settledUntil: 1.3, tongue: 0, sure: 0.2))
    heard += turns.wrote(Written(.first, "Sayfayı aşağı kaydır", from: 0.1, to: 0.9, settled: true, settledUntil: 1.3, tongue: 1, sure: 0.9))
    play(2, -70)
    #expect(heard == [.began, .words("Sayfayı aşağı kaydır"), .paused(Words("Sayfayı aşağı kaydır", tongue: 1)), .ended(Words("Sayfayı aşağı kaydır", tongue: 1))], "\(heard)")
}

/// “Dur” is only known as a stop if the pause before it is counted in Turkish words.
@Test func pausesAreCountedInEachLanguage() {
    var room = Room()
    room.play(0.6, -20)
    room.heard += room.turns.wrote(Written(.first, "butch a etch", from: 0.1, to: 0.5, settled: true, settledUntil: 0.7, tongue: 0, sure: 0.5))
    room.heard += room.turns.wrote(Written(.first, "bütçeyi aç", from: 0.1, to: 0.5, settled: true, settledUntil: 0.7, tongue: 1, sure: 0.6))
    room.play(0.5, -70)
    #expect(room.heard.last == .paused(Words("butch a etch", other: "bütçeyi aç")))
    room.play(0.4, -20)
    room.heard += room.turns.wrote(Written(.first, "door", from: 1.15, to: 1.4, settled: true, settledUntil: 1.6, tongue: 0, sure: 0.1))
    room.heard += room.turns.wrote(Written(.first, "dur", from: 1.15, to: 1.4, settled: true, settledUntil: 1.6, tongue: 1, sure: 0.95))
    room.play(3, -70)
    #expect(room.end == Words("bütçeyi aç dur", tongue: 1), "\(room.heard)")
    #expect(room.end?.breaks == [2])
}

@Test func aLanguageNobodyAskedForIsIgnored() {
    var room = Room()
    room.play(1, -20)
    room.write(5, "bonjour", sure: 1, until: 1.3)
    room.play(3, -70)
    #expect(room.end == nil && room.shown.isEmpty)
}

/// The whole way with two of the Mac's own voices, one after the other.
@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible)) func eachSentenceIsHeardInItsOwnLanguage() async throws {
    let languages = [Locale(identifier: "en-US"), Locale(identifier: "tr-TR")]
    for language in languages { guard await Scribe.isReady(language) else { return } }
    guard SpokenFile.voices.contains("Yelda") else { return }
    let lines = [FileEar.Line(try SpokenFile("Open the calculator and add two numbers").url, after: 0.5),
                 FileEar.Line(try SpokenFile("Hesap makinesini aç ve iki sayıyı topla", voice: "Yelda").url, after: 2.5)]
    let heard = Collected()
    try await Listener(languages, ear: try FileEar(lines, silence: 3)) { heard.add($0) }.run()
    let ends = heard.all.compactMap { if case .ended(let words) = $0 { words } else { nil } }
    try #require(ends.count == 2, "\(ends)")
    #expect(ends.map(\.tongue) == [0, 1])
    #expect(ends[0].text.lowercased().contains("calculator"))
    #expect(ends[1].text.lowercased(with: languages[1]).contains("hesap makinesini aç"), "\(ends[1])")
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [Heard] = []
    func add(_ new: Heard) { lock.withLock { heard.append(new) } }
    var all: [Heard] { lock.withLock { heard } }
}
