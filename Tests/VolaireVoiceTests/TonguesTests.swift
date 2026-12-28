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
