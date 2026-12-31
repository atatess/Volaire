import Foundation
import os
import Testing
@testable import VolaireVoice

/// Plays words to the turn taker and reads them back to it, as the real reader does: always from the start, and the end of an unfinished word is wrong.
private struct Room {
    var turns: Turns
    var heard: [(at: Double, what: Heard)] = []
    var said: [ReadWord] = []
    /// How long a reading takes, and from when on it takes for ever.
    var delay = 0.06, stalls = Double.infinity
    /// What dictation writes for all of it at the next pause.
    var dictation: (text: String, sure: Double)?
    /// What else it writes, from some time on. For noises, and for words it hears differently later.
    var makes: ((ReadWord, Double) -> ReadWord?)?
    var windows: [Range<Double>] = []
    private var due: (part: Range<Double>, at: Double)?

    init(names: [String] = []) { turns = Turns(reader: 0, names: names) }

    mutating func play(_ seconds: Double, _ level: Double) {
        let end = turns.time + seconds
        while turns.time < end - 0.001 {
            add(turns.sound(level, lasting: 0.02))
            // Dictation says nothing here, only that it is done.
            if let until = turns.settle {
                turns.settle = nil
                add(turns.wrote(Written(.first, dictation?.text ?? "", from: dictation == nil ? until : 0, to: until, settled: true, settledUntil: until, sure: dictation?.sure)))
                dictation = nil
            }
            if let (part, at) = due, turns.time >= at, at < stalls {
                due = nil
                let made = makes, cut = said.filter { $0.from >= part.lowerBound - 0.01 && $0.from < part.upperBound }
                    .map { $0.to <= part.upperBound ? $0 : ReadWord("~\(Int(part.upperBound * 100)).", from: $0.from, to: part.upperBound, sure: 0.7) }
                add(turns.read(cut.compactMap { word in made.map { $0(word, part.upperBound) } ?? word }, in: part))
            }
            if due == nil, let part = turns.unread { due = (part, turns.time + delay); windows.append(part) }
        }
    }
    private mutating func add(_ new: [Heard]) { heard += new.map { (turns.time, $0) } }

    mutating func say(_ text: String, sure: Double = 0.95) {
        for word in text.split(separator: " ") {
            said.append(ReadWord(String(word), from: turns.time, to: turns.time + 0.26, sure: sure))
            play(0.26, -20)
            play(0.04, -60)
        }
    }
    mutating func noise(_ text: String?, sure: Double) {
        if let text { said.append(ReadWord(text, from: turns.time, to: turns.time + 0.2, sure: sure)) }
        play(0.24, -25)
    }
    var shown: [String] { heard.compactMap { if case .words(let text) = $0.what { text } else { nil } } }
    var paused: [String] { heard.compactMap { if case .paused(let words) = $0.what { words.text } else { nil } } }
    var ended: [Words] { heard.compactMap { if case .ended(let words) = $0.what { words } else { nil } } }
}

@Test func theReadersWordsShowWhileTheyAreSpokenAndNeverGoBack() {
    var room = Room()
    room.play(0.5, -70)
    room.say("Go to GitHub and check the pull request.")
    #expect(room.shown.contains("Go to GitHub"))
    let over = room.turns.time
    room.play(2, -70)
    // What it makes of unfinished words is never shown, and no word disappears again.
    #expect(!room.shown.contains { $0.contains("~") }, "\(room.shown)")
    #expect(zip(room.shown, room.shown.dropFirst()).allSatisfy { $0.split(separator: " ").count <= $1.split(separator: " ").count }, "\(room.shown)")
    #expect(room.paused == ["Go to GitHub and check the pull request."] && room.ended.map(\.text) == room.paused)
    let pause = room.heard.first { if case .paused = $0.what { true } else { false } }?.at ?? 9
    #expect(pause - over < 0.5)
}

@Test func whatTheReaderHearsNothingInIsNothing() {
    // It writes “Hmm” for a hum and an unsure “Yeah” for a click.
    for (text, sure) in [(nil, 0), ("Hmm.", 0.8), ("Yeah.", 0.5)] as [(String?, Double)] {
        var room = Room()
        room.play(0.5, -70)
        room.noise(text, sure: sure)
        room.play(3, -70)
        #expect(room.heard.map(\.what) == [.began, .nothing], "\(room.heard)")
        var after = Room()
        after.say("Open Spotify.")
        after.play(0.6, -70)
        after.noise(text, sure: sure)
        after.play(3, -70)
        #expect(after.ended.map(\.text) == ["Open Spotify."] && after.paused == ["Open Spotify."], "\(after.heard)")
    }
}

/// Half a second of sound, or a sentence and then half a second of it, as the reader and as dictation hear it.
private func hear(_ read: String?, _ readSure: Double, _ dictation: String?, _ sure: Double, after sentence: String? = nil, clear: Double = 0.95) -> [Heard] {
    var turns = Turns(reader: 0), heard: [Heard] = [], words: [ReadWord] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    func say(_ text: String?, _ sureness: Double, _ written: String?, _ writtenSure: Double) {
        let from = turns.time
        play(0.5, -20)
        if let text { words.append(ReadWord(text, from: from, to: turns.time, sure: sureness)) }
        play(0.22, -70)
        if let part = turns.unread { heard += turns.read(words, in: part) }
        play(0.1, -70)
        heard += turns.wrote(Written(.first, written ?? "", from: from + 0.1, to: from + 0.5, settled: true, settledUntil: turns.time, sure: writtenSure))
        if turns.settle != nil { turns.settle = nil; heard += turns.wrote(Written(.both, "", from: 0, to: 0, settled: true, settledUntil: turns.time)) }
    }
    play(0.2, -70)
    if let sentence {
        say(sentence, clear, sentence, clear)
        play(0.6, -70)
    }
    say(read, readSure, dictation, sure)
    play(3, -70)
    return heard
}

@Test func aShortWordCountsWhenBothHearItOrOneIsSure() {
    // Dictation writes “no” for a breath and the reader “okay” for a click, and never the other way round.
    let cases: [(read: String?, Double, dictation: String?, Double, is: Words?)] = [
        ("No.", 0.45, nil, 0, Words("No.")), ("No.", 0.45, "No", 0.3, Words("No.")),
        ("Okay.", 0.6, nil, 0, nil), ("Yeah.", 0.65, "No", 0.4, nil), ("Okay.", 0.5, "OK", 0.61, Words("Okay.")), ("Okay.", 0.75, nil, 0, Words("Okay.")),
        (nil, 0, "No", 0.89, nil), (nil, 0, "No", 0.97, Words("No")), (nil, 0, "Yes", 0.98, Words("Yes")),
        (nil, 0, "Stop", 0.7, Words("Stop")), (nil, 0, "so I told you", 0.95, nil),
        ("Wade.", 0.8, "Wait", 0.84, Words("Wait", other: "Wade.")), ("Under.", 0.8, "Undo", 0.98, Words("Undo", other: "Under.")), ("Undo.", 0.8, "Under", 0.6, Words("Undo.", other: "Under")),
        // An unsure hearing does not win because it is longer.
        ("Undo that.", 0.98, "and do that", 0.3, Words("Undo that.", other: "and do that")), (nil, 0, "I told you", 0.2, nil),
        ("Wade.", 0.8, "Wait", 0.3, Words("Wait", other: "Wade.")), ("No.", 0.98, "Wait", 0.2, Words("No.", other: "Wait")),
        ("Yeah.", 0.4, "Yes", 0.99, Words("Yes")), ("Yeah.", 0.4, "Yes", 0.76, Words("Yeah.")), (nil, 0, "Yes", 0.76, Words("Yes")),
    ]
    for (read, sure, dictation, other, result) in cases {
        let heard = hear(read, sure, dictation, other)
        #expect(heard.last == result.map(Heard.ended) ?? .nothing, "\(read ?? "-") \(sure), \(dictation ?? "-") \(other): \(heard)")
    }
}

@Test func aFillerAloneIsNothingAndDoesNotHurtWhatFollows() {
    for text in ["Uh.", "Oh.", "Um,", "Well"] {
        var room = Room()
        room.play(0.5, -70)
        // Both heard it, and both are sure.
        room.dictation = (text, 0.99)
        room.say(text)
        room.play(3, -70)
        #expect(room.ended.isEmpty && room.shown.isEmpty && room.heard.contains { $0.what == .nothing }, "\(room.heard)")
        room.say("Oh no undo that.")
        room.play(3, -70)
        #expect(room.ended.map(\.text) == ["Oh no undo that."], "\(room.heard)")
    }
}

@Test func aDoubtAboutAnAnswerIsTold() {
    // Whoever asked something has to know that a yes may have been a no.
    #expect(hear("Yeah.", 0.75, "no", 0.5).last == .ended(Words("Yeah.", other: "no")))
    #expect(hear("No.", 0.3, "Yes", 0.98).last == .ended(Words("Yes", other: "No.")))
}

@Test func aNoAfterAYesIsADoubtEvenWhenItIsLeftOut() {
    for (sure, isDoubt) in [(0.9, true), (0.6, true), (0.3, false)] {
        let end = hear(nil, 0, "no", sure, after: "Yes, send it.").last
        guard case .ended(let words) = end else { Issue.record("\(end as Any)"); continue }
        #expect(words.text == "Yes, send it." && words.other == nil && words.mayBeNo == isDoubt, "\(sure): \(words)")
    }
}

@Test func aYesDoesNotEndBeforeDictationHasHeardWhatFollowed() {
    for late in [0.2, 0.9, 1.4] {
        var turns = Turns(reader: 0), heard: [Heard] = [], answer: Double?
        let words = ["Yes,", "send", "it."].enumerated().map { ReadWord($1, from: Double($0) * 0.3, to: Double($0) * 0.3 + 0.28, sure: 0.95) }
        func play(_ seconds: Double, _ level: Double) {
            for _ in 0..<Int((seconds / 0.02).rounded()) {
                heard += turns.sound(level, lasting: 0.02)
                if turns.settle != nil { turns.settle = nil; answer = turns.time + (turns.time < 1.5 ? 0.1 : late) }
                if let at = answer, turns.time >= at {
                    answer = nil
                    heard += turns.time < 1.6 ? turns.wrote(Written(.first, "Yes send it", from: 0, to: 0.9, settled: true, settledUntil: turns.time - 0.1, sure: 0.97))
                        : turns.wrote(Written(.first, "no", from: 1.6, to: 1.9, settled: true, settledUntil: turns.time - late, sure: 0.9))
                }
                // The reader misses the “no”.
                if let part = turns.unread { heard += turns.read(words, in: part) }
            }
        }
        play(0.9, -20); play(0.7, -70); play(0.3, -20); play(5, -70)
        let ends = heard.compactMap { if case .ended(let words) = $0 { words } else { nil } }
        #expect(ends.count == 1 && ends[0].text == "Yes, send it." && ends[0].mayBeNo, "\(late): \(heard)")
    }
}

@Test func aNoiseDoesNotAddANoToAShortRequest() {
    let end = hear(nil, 0, "no", 0.72, after: "Open mail.", clear: 0.99).last
    #expect(end == .ended(Words("Open mail.")) || end == .ended(Words("Open mail")), "\(end as Any)")
}

@Test func anUnsureWordAfterAGapStaysWhenDictationHeardSomethingToo() {
    #expect(hear("Ece.", 0.35, "a J", 0.3, after: "Send the message to").last == .ended(Words("Send the message to Ece.", other: "Send the message to a J")))
    #expect(hear("Ece.", 0.35, nil, 0, after: "Send the message to").last == .ended(Words("Send the message to")))
}

@Test func aStopThatOnlyDictationHeardCounts() {
    let end = hear(nil, 0, "stop", 0.7, after: "Open Spotify.").last
    #expect(end == .ended(Words("Open Spotify. stop")), "\(end as Any)")
    if case .ended(let words) = end { #expect(words.breaks == [2]) }
}

@Test func halfASentenceDoesNotPassForAllOfItWhenTheReaderStalls() {
    var room = Room()
    room.play(0.5, -70)
    room.say("Delete the folder")
    room.stalls = room.turns.time + 0.1
    room.dictation = ("delete the folder only after I say so", 0.9)
    room.say("only after I say so.")
    room.play(4, -70)
    #expect(room.ended.map(\.text) == ["delete the folder only after I say so"], "\(room.heard)")
}

@Test func aStopOverMusicDoesNotWaitForSilence() {
    var room = Room()
    room.play(3, -30)
    room.say("Volaire, stop.")
    let said = room.turns.time
    room.play(6, -30)
    let end = room.heard.last { if case .paused = $0.what { true } else { false } }
    #expect(end?.what == .paused(Words("Volaire, stop.")) && (end?.at ?? 99) - said < 2.9, "\(said): \(room.heard.suffix(4))")
}

/// Music leaves no silence between words, so the time without new ones divides them.
@Test func talkAndAStopOverMusicAreTwoThings() {
    var room = Room()
    room.play(3, -30)
    room.say("And that is why.")
    room.play(2.6, -30)
    room.say("Stop.")
    room.play(6, -30)
    #expect(room.heard.contains { if case .paused(let words) = $0.what { words.text.hasPrefix("And that is why. ") && words.breaks == [4] } else { false } }, "\(room.heard)")
}

@Test func whatTheReaderWritesForSilenceIsDropped() {
    var room = Room()
    room.say("Open Spotify.")
    room.said += "Thank you very much.".split(separator: " ").enumerated().map { ReadWord(String($1), from: room.turns.time + 0.4 + Double($0) * 0.05, to: room.turns.time + 0.45 + Double($0) * 0.05, sure: 0.9) }
    room.play(1, -70)
    room.say("Then wait.")
    room.play(2, -70)
    #expect(room.ended.map(\.text) == ["Open Spotify. Then wait."])
}

@Test func aLongSentenceIsCutBetweenWordsAndKeepsWhatWasTold() throws {
    let words = (0..<70).map { "word\($0)" }
    var room = Room(), gap = 0.0
    for (index, word) in words.enumerated() {
        room.say(word)
        // A pause to work with, and later a short break that is none.
        if index == 11 { room.play(0.5, -70) }
        if index == 30 { gap = room.turns.time; room.play(0.16, -60) }
    }
    room.play(2, -70)
    #expect(room.ended.map(\.text) == [words.joined(separator: " ")] && room.ended.first?.breaks == [12], "\(room.ended)")
    #expect(!room.shown.contains { $0.contains("~") })
    let starts = Set(room.windows.map(\.lowerBound)).sorted()
    #expect(starts.count > 1 && starts.contains { $0 > gap - 0.06 && $0 < gap + 0.18 }, "\(gap): \(starts)")
}

/// The real one dates words up to 0.3 s late, and on a busy Mac it is slow as well. A “stop” only counts after other words because of the pause before it.
@Test(arguments: [0, 0.3, 0.4], [0.34, 0.6, 1.0]) func aPauseCountsHoweverLateTheReaderIs(_ late: Double, _ silence: Double) {
    for delay in [0.06, 0.5, 0.9] {
        var room = Room()
        room.delay = delay
        room.play(0.5, -70)
        room.say("And that is why.")
        room.said = room.said.map { ReadWord($0.text, from: $0.from + late, to: $0.to + late, sure: $0.sure) }
        room.play(silence, -70)
        room.say("Stop.")
        room.play(4, -70)
        #expect(room.ended.count == 1 && room.ended[0].text.hasSuffix(" Stop.") && room.ended[0].breaks == [4], "\(late), \(silence), \(delay): \(room.ended), \(room.ended.first?.breaks ?? [])")
    }
}

@Test func anAppWithTwoWordsCountsAsTwo() {
    var room = Room(names: ["App Store"])
    room.dictation = ("Open App Store", 0.9)
    room.say("Open Appstore.")
    room.play(0.7, -70)
    room.dictation = ("then wait here", 0.9)
    room.say("Then wait here.")
    room.play(2, -70)
    #expect(room.ended.first?.text == "Open App Store. Then wait here." && room.ended.first?.breaks == [3], "\(room.ended)")
}

@Test func aShortWordIsNotToldBeforeDictationHasHeardIt() {
    var turns = Turns(reader: 0), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    play(0.5, -20)
    play(0.22, -70)
    heard += turns.read([ReadWord("Wade.", from: 0, to: 0.5, sure: 0.8)], in: 0..<turns.time)
    play(0.4, -70)
    heard += turns.wrote(Written(.first, "Wait", from: 0, to: 0.5, settled: true, settledUntil: 0.8, sure: 0.95))
    play(2, -70)
    let told: [Heard] = heard.filter { if case .paused = $0 { true } else { false } }
    #expect(told == [.paused(Words("Wait", other: "Wade."))], "\(heard)")
}

@Test func aNoiseAfterASentenceIsNotInTheSecondHearingEither() {
    #expect(hear("Hmm.", 0.8, "No.", 0.89, after: "Open the squares.").last == .ended(Words("Open the squares.")))
    // This one was most likely said.
    #expect(hear(nil, 0, "No.", 0.97, after: "Open the squares.").last == .ended(Words("Open the squares.", other: "Open the squares. No.")))
    // The word before was said at another time.
    #expect(hear("Okay.", 0.5, nil, 0, after: "Okay.").last == .ended(Words("Okay.")))
}

@Test func whatWasToldAtAPauseStays() {
    var room = Room()
    // With more sound after it, the reader hears “V” where it had heard “B”.
    room.makes = { word, until in word.text == "B" && until > 3.5 ? ReadWord("V", from: word.from, to: word.to) : word.text == "V2." && until > 3.5 ? ReadWord("V2,", from: word.from, to: word.to) : word }
    room.say("Draw a path from B to V2.")
    room.play(0.7, -70)
    room.say("Make it red.")
    room.play(2, -70)
    #expect(room.paused == ["Draw a path from B to V2.", "Draw a path from B to V2, Make it red."], "\(room.paused)")
    #expect(room.ended.first?.breaks == [7])
}

/// The model takes 15 seconds at a time, and people talk for minutes.
@Test func longSpeechLosesNoWordAndRepeatsNone() {
    let words = (0..<150).map { "word\($0)" }
    for every in [0, 9, 40] {
        var room = Room()
        for (index, word) in words.enumerated() {
            room.say(word)
            if every > 0, index % every == every - 1 { room.play(0.5, -70) }
        }
        room.play(2, -70)
        #expect(room.ended.map(\.text) == [words.joined(separator: " ")], "\(every): \(room.ended.map(\.text))")
        #expect(room.windows.allSatisfy { $0.upperBound - $0.lowerBound < 15 })
        if every > 0 { #expect(room.ended.first?.breaks == Array(stride(from: every, to: 150, by: every))) }
    }
}

@Test func musicIsReadLessOftenAndEndsNothing() {
    var room = Room()
    room.play(30, -15)
    #expect(room.windows.count < 65 && room.windows.count > 10, "\(room.windows.count)")
    #expect(room.windows.allSatisfy { $0.upperBound - $0.lowerBound < 15 })
    room.say("Volaire, stop.")
    room.play(3, -70)
    #expect(room.ended.last?.text == "Volaire, stop.", "\(room.heard.suffix(3))")
}

@Test func nothingIsReadInSilenceOrTwice() {
    var room = Room()
    room.play(5, -70)
    #expect(room.windows.isEmpty)
    room.say("Open Spotify.")
    room.play(0.9, -70)
    let count = room.windows.count
    #expect(room.turns.unread == nil)
    room.play(5, -70)
    #expect(room.windows.count == count)
}

/// The one that comes with Volaire needs 0.2 s for a sentence of ten seconds. Five times a second would keep a core busy all the time.
@Test func aSlowReaderGetsPausesButNotAtTheEnd() {
    func times(_ effort: Double) -> (talking: Int, last: Double) {
        var room = Room()
        room.turns.effort = effort
        room.play(0.5, -70)
        for _ in 0..<5 { room.say("one two three four five six seven") }
        let talking = room.windows.count, end = room.turns.time
        room.play(2, -70)
        return (talking, (room.windows.last?.upperBound ?? 0) - end)
    }
    let quick = times(0.03), slow = times(0.2), stuck = times(5)
    #expect(quick.talking > 35 && (10...14).contains(slow.talking) && stuck.talking > 7, "\(quick) \(slow) \(stuck)")
    // What was said last is read as soon as it is quiet, however long that takes.
    #expect(quick.last == slow.last && quick.last > 0.1 && quick.last < 0.3, "\(quick) \(slow)")
}

@Test func dictationTakesOverFromAReaderThatFails() {
    var turns = Turns(reader: 0), heard: [Heard] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02) } }
    play(1, -20)
    turns.stopReading()
    heard += turns.wrote(Written(.first, "Open Spotify", from: 0.1, to: 1, settled: false, settledUntil: 0))
    play(0.34, -70)
    heard += turns.wrote(Written(.first, "Open Spotify", from: 0.1, to: 1, settled: true, settledUntil: 1.3, sure: 0.9))
    play(2, -70)
    #expect(heard.last == .ended(Words("Open Spotify")))
    #expect(turns.unread == nil)
}

@Test func aReaderThatNeverAnswersHoldsNothingUp() {
    var turns = Turns(reader: 0), heard: [(at: Double, what: Heard)] = []
    func play(_ seconds: Double, _ level: Double) { for _ in 0..<Int((seconds / 0.02).rounded()) { heard += turns.sound(level, lasting: 0.02).map { (turns.time, $0) } } }
    play(1, -20)
    play(0.34, -70)
    heard += turns.wrote(Written(.first, "Open Spotify", from: 0.1, to: 1, settled: true, settledUntil: 1.3, sure: 0.9)).map { (turns.time, $0) }
    play(4, -70)
    #expect(heard.contains { $0.what == .paused(Words("Open Spotify")) && $0.at < 2.1 }, "\(heard)")
    #expect(heard.last?.what == .ended(Words("Open Spotify")))
}

// MARK: Names

private func named(_ words: String, _ dictation: String, _ names: String...) -> String {
    let words = words.split(separator: " ").enumerated().map { ReadWord(String($1), from: Double($0), to: Double($0) + 0.5) }
    return Script.name(words, from: dictation, names: names.map(Script.Name.init)).map(\.text).joined(separator: " ")
}

@Test func namesOfAppsComeFromDictation() {
    #expect(named("Valet, open my notes.", "Volaire open my Notes", "Volaire", "Notes") == "Volaire, open my Notes.")
    #expect(named("Go to the next slide, Valer.", "go to the next slide Volaire", "Volaire") == "Go to the next slide, Volaire.")
    #expect(named("Hey vel air, stop.", "Hey Volaire stop", "Volaire") == "Hey Volaire, stop.")
    #expect(named("Open key note now.", "Open Keynote now", "Keynote") == "Open Keynote now.")
    #expect(named("Open Google Chrome.", "Open Google Chrome", "Google Chrome") == "Open Google Chrome.")
}

@Test func nothingElseComesFromDictation() {
    // It has other words around it, or sounds different.
    #expect(named("Open my notebooks.", "Open my Notes", "Notes") == "Open my notebooks.")
    #expect(named("Send the mail to Bob.", "Send the male to Bob", "Mail") == "Send the mail to Bob.")
    #expect(named("Find the cheapest bus.", "Fine Safari cheapest bus", "Safari") == "Find the cheapest bus.")
    #expect(named("Take notes.", "take notes", "Notes") == "Take notes.")
    #expect(named("Do not send it.", "Do Notes send it", "Notes") == "Do not send it." && named("Now stop.", "Now Setapp", "Setapp") == "Now stop.")
    #expect(named("", "Notes", "Notes").isEmpty && named("Open it.", "", "Notes") == "Open it.")
}

// MARK: The model

@Test func theModelIsCopiedWholeOrNotAtAll() throws {
    let files = FileManager.default, room = files.temporaryDirectory.appending(path: "volaire-reader-\(UUID().uuidString)")
    defer { try? files.removeItem(at: room) }
    let shared = room.appending(path: "shared"), own = room.appending(path: "own/Speech/model")
    #expect(Reader.find(own: own, shared: shared) == nil)
    let parts = ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc"]
    for part in parts { try files.createDirectory(at: shared.appending(path: part), withIntermediateDirectories: true) }
    #expect(Reader.find(own: own, shared: shared) == nil && !files.fileExists(atPath: own.path))
    try Data("{}".utf8).write(to: shared.appending(path: "parakeet_vocab.json"))
    // Half a copy from another time.
    try files.createDirectory(at: own.appending(path: parts[0]), withIntermediateDirectories: true)
    #expect(Reader.find(own: own, shared: shared) == own)
    #expect(try Set(files.contentsOfDirectory(atPath: own.path)) == Set(parts + ["parakeet_vocab.json"]))
    #expect(try files.contentsOfDirectory(atPath: own.deletingLastPathComponent().path) == ["model"])
    // The other app can go.
    try files.removeItem(at: shared)
    #expect(Reader.find(own: own, shared: shared) == own)
}

private let model = [Reader.own, Reader.shared].first(where: Reader.isWhole)

@Test(.enabled(if: model != nil)) func aDamagedCopyOfTheModelIsReplaced() async throws {
    let files = FileManager.default, own = files.temporaryDirectory.appending(path: "volaire-model-\(UUID().uuidString)/copy")
    defer { try? files.removeItem(at: own.deletingLastPathComponent()) }
    let model = try #require(model)
    #expect(Reader.find(own: own, shared: model) == own)
    let weights = own.appending(path: "Decoder.mlmodelc/weights/weight.bin")
    try Data(count: 100).write(to: weights)
    #expect(await Reader.working(own: own, shared: model) != nil)
    #expect(files.contentsEqual(atPath: weights.path, andPath: model.appending(path: "Decoder.mlmodelc/weights/weight.bin").path))
    // Without another one, the damaged copy is all there is, and nothing works.
    try Data(count: 100).write(to: weights)
    #expect(await Reader.working(own: own, shared: own.appending(path: "nothing")) == nil)
}

/// Fails, hangs, or is not there from the start.
private struct Broken: Reads {
    var hangs = false
    func read(_ samples: [Int16]) async throws -> [ReadWord] {
        if hangs { try await Task.sleep(for: .seconds(60)) }
        throw CancellationError()
    }
}

@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible && model != nil)) func dictationHelpsOutAndTheReaderJoinsInLater() async throws {
    let english = [Locale(identifier: "en-US")]
    guard await Scribe.isReady(english[0]) else { return }
    let file = try SpokenFile("Open the calculator and add two numbers").url, reader = try Reader(try #require(model))
    @Sendable func ends(_ first: (any Reads)?, then second: (any Reads)? = nil) async throws -> [Words] {
        let heard = OSAllocatedUnfairLock(initialState: [Words]())
        let listener = Listener(english, ear: try FileEar([.init(file, after: 0.5), .init(file, after: 2)], silence: 2.5), reader: first) { if case .ended(let words) = $0 { heard.withLock { $0.append(words) } } }
        async let run: Void = listener.run()
        if let second {
            try await Task.sleep(for: .seconds(1.5))
            await listener.use(second)
        }
        try await run
        return heard.withLock { $0 }
    }
    async let failing = ends(Broken()), hanging = ends(Broken(hangs: true)), late = ends(nil, then: reader)
    let all = [try await failing, try await hanging, try await late]
    for words in all { #expect(words.count == 2 && words.allSatisfy { $0.text.lowercased().contains("calculator and add") }, "\(words)") }
    // Only the reader ends a sentence with a full stop here.
    #expect(all[2].map { $0.text.hasSuffix(".") } == [false, true], "\(all[2])")
}

/// Slow once, as when the Mac is busy, and well after that.
private final class Tired: Reads, @unchecked Sendable {
    let count = OSAllocatedUnfairLock(initialState: 0)
    func read(_ samples: [Int16]) async throws -> [ReadWord] {
        if count.withLock({ $0 += 1; return $0 }) == 1 { try await Task.sleep(for: .seconds(3)) }
        return []
    }
}

/// The microphone can be on for days, so one bad moment must not cost the better ears for good.
@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible)) func aReaderThatWasSlowOnceGetsAnotherChance() async throws {
    let english = [Locale(identifier: "en-US")]
    guard await Scribe.isReady(english[0]) else { return }
    let file = try SpokenFile("Open the calculator and add two numbers").url, reader = Tired(), speed = 10.0
    let counts = OSAllocatedUnfairLock(initialState: [Int]())
    // The second one comes before a minute is over, and the third one after it.
    let listener = Listener(english, ear: try FileEar([.init(file, after: 0.5), .init(file, after: 25), .init(file, after: 50)], silence: 3, speed: speed), reader: reader) { if $0 == .began { counts.withLock { $0.append(reader.count.withLock { $0 }) } } }
    try await listener.run()
    #expect(counts.withLock { $0 } == [0, 1, 1])
    #expect(reader.count.withLock { $0 } > 1)
}

/// The whole way with the real model, if this Mac has it. Makes no sound and needs no microphone.
@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible && model != nil)) func theRealReaderHearsWhatWasSaidAndNothingElse() async throws {
    guard await Scribe.isReady(Locale(identifier: "en-US")) else { return }
    let reader = try Reader(try #require(model))
    #expect(try await reader.read([Int16](repeating: 0, count: 16_000)).isEmpty)
    #expect(try await reader.read([]).isEmpty)
    let first = try SpokenFile("Draw me a path from B to V2, the most efficient path.", voice: "Daniel"), second = try SpokenFile("Hey Volaire, open my notes")
    let words = try await reader.read(FileEar.read(first.url))
    #expect(words.map(\.text).joined(separator: " ") == "Draw me a path from B to V2, the most efficient path.")
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.from < $1.from && $0.to <= $1.from + 0.09 } && words.allSatisfy { $0.sure > 0.5 && $0.sure <= 1.001 })
    let heard = OSAllocatedUnfairLock(initialState: [Heard]())
    let ear = try FileEar([.init(first.url, after: 0.5), .init(second.url, after: 1.8)], silence: 2.5)
    try await Listener([Locale(identifier: "en-US")], names: ["Volaire", "Notes"], ear: ear, reader: reader) { new in heard.withLock { $0.append(new) } }.run()
    let ends = heard.withLock { $0 }.compactMap { if case .ended(let words) = $0 { words.text } else { nil } }
    #expect(ends.count == 2 && ends.first?.lowercased() == "draw me a path from b to v2, the most efficient path." && ends.last?.contains("Volaire") == true, "\(ends)")
}

private let speech = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Speech")

/// It comes with Volaire, so every Mac has it.
@Test(.enabled(if: SpokenFile.isPossible)) func theSmallReaderHearsEnglishAndNothingElse() async throws {
    let reader = try TinyReader(speech)
    #expect(try await reader.read([]).isEmpty)
    #expect(try await reader.read([Int16](repeating: 0, count: 16_000)).isEmpty)
    var random = SystemRandomNumberGenerator()
    #expect(try await reader.read((0..<48_000).map { _ in Int16.random(in: -900...900, using: &random) }).isEmpty)
    let sound = try FileEar.read(SpokenFile("Draw me a path from B to V2, the most efficient path.", voice: "Daniel").url)
    let words = try await reader.read(sound)
    #expect(words.map(\.text).joined(separator: " ").lowercased() == "draw me a path from b to v2, the most efficient path.")
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.from < $1.from && $0.to <= $1.from + 0.09 } && words.allSatisfy { $0.sure >= 0.7 && $0.sure <= 1 })
    // In the middle of a sentence, nothing says that it is over.
    let half = try await reader.read(Array(sound.prefix(24_000)))
    #expect(!half.isEmpty && half.last?.text.hasSuffix(".") == false, "\(half)")
    // Another language is left to dictation.
    if SpokenFile.voices.contains("Yelda") { #expect(try await reader.read(FileEar.read(SpokenFile("Takvimi aç ve yarın ne olduğunu söyle", voice: "Yelda").url)).isEmpty) }
    // Longer than it takes at once: only the end counts, as with the other one.
    #expect(try await reader.read(sound + [Int16](repeating: 0, count: Reader.longest)).isEmpty)
}

@Test func aDamagedSmallReaderIsRefused() throws {
    let files = FileManager.default, home = speech, folder = files.temporaryDirectory.appending(path: "volaire-small-\(UUID().uuidString)")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    #expect(throws: (any Error).self) { try TinyReader(folder) }
    let whole = try Data(contentsOf: home.appending(path: "English.tzf"), options: .alwaysMapped)
    try files.copyItem(at: home.appending(path: "Voice.onnx"), to: folder.appending(path: "Voice.onnx"))
    for bad in [Data(), Data("no model".utf8), whole.prefix(1_000_000), whole.prefix(whole.count - 1)] {
        try bad.write(to: folder.appending(path: "English.tzf"))
        #expect(throws: (any Error).self, "\(bad.count)") { try TinyReader(folder) }
    }
}

@Test func somebodyAlwaysReadsEnglish() async { #expect(await Reader.loaded() != nil) }
