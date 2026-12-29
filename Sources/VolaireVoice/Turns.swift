import Foundation

/// What a listener made out, with a second hearing where the two differ. Either can have a name or a word wrong.
public struct Words: Equatable, Sendable {
    public var text: String
    public var other: String?
    /// Which of the languages it listens for they are in, counted from 0.
    public var tongue: Int
    /// How many of these words there were at each pause before this one, if that is known. Another language has other words.
    public var breaks: [Int]?
    /// There may have been a “no” as well. It was most likely a noise, so it is in neither text, but it matters after a yes.
    public var mayBeNo: Bool

    public init(_ text: String, other: String? = nil, tongue: Int = 0, breaks: [Int]? = nil, mayBeNo: Bool = false) {
        (self.text, self.other, self.tongue, self.breaks, self.mayBeNo) = (text, other, tongue, breaks, mayBeNo)
    }

    /// The same words are the same, however they were said.
    public static func == (one: Words, two: Words) -> Bool { one.text == two.text && one.other == two.other && one.tongue == two.tongue }
}

public enum Heard: Equatable, Sendable {
    /// The microphone is on.
    case ready
    /// Someone makes a sound that can be speech.
    case began
    /// The words so far. The newest ones can still change.
    case words(String)
    /// A short silence. These words are settled, but more can follow.
    case paused(Words)
    /// A long silence. This was all of it.
    case ended(Words)
    /// The sound had no words in it.
    case nothing
}

/// Something a recogniser wrote. Times are seconds of the sound it was given.
public struct Written: Equatable, Sendable {
    /// `both` has no text. It says that everything there is up to `settledUntil` has been written.
    public enum Source: Sendable { case first, second, both }
    public var source: Source
    public var text: String
    public var from: Double
    public var to: Double
    /// Later results replace this one unless it is settled.
    public var settled: Bool
    /// Everything up to here is settled.
    public var settledUntil: Double
    /// The language it listens for, counted from 0.
    public var tongue: Int
    /// How sure the recogniser is, from 0 to 1. It says so only of settled words.
    public var sure: Double?

    public init(_ source: Source, _ text: String, from: Double, to: Double, settled: Bool, settledUntil: Double, tongue: Int = 0, sure: Double? = nil) {
        (self.source, self.text, self.from, self.to, self.settled, self.settledUntil, self.tongue, self.sure) = (source, text, from, to, settled, settledUntil, tongue, sure)
    }
}

/// What one language makes of the words being said.
private struct Hearing: Sendable {
    /// Something it settled. `isAlone`: a word or two and nothing else, right after it began anew. That can be a noise.
    struct Piece: Sendable {
        var text: String, from: Double, to: Double, sure: Double, isAlone: Bool, counts: Bool
        /// The two do not agree exactly on when a word was said.
        func isIn(_ part: ClosedRange<Double>) -> Bool { from < part.upperBound + 0.25 && to > part.lowerBound - 0.25 }
    }
    private(set) var first: [Piece] = [], second: [String] = []
    private(set) var firstOpen = "", secondOpen = ""
    private var letters = 0.0, weight = 0.0
    /// How many words there were at each pause before this one, and at this one.
    private(set) var breaks: [Int] = [], pause: Int?
    var settledUntil = 0.0
    /// The same for the second hearing, once there is one.
    var secondUntil: Double?
    /// Nothing has been settled since the recogniser began anew.
    private var isFresh = true
    /// How much there was at the pause before the newest sound, in words and in pieces of the second hearing.
    private var before = (words: 0, second: 0), newest = (words: 0, second: 0)

    /// `least` is how sure it has to be of a word or two on their own.
    mutating func wrote(_ new: Written, _ text: String, least: Double) {
        if new.source == .second {
            // It writes a dot for a sound that is no word, and after a rest a few of them before the first word.
            let text = text.contains { $0.isLetter || $0.isNumber } ? second.isEmpty ? Turns.withoutDots(text) : text : ""
            if new.settled { secondOpen = ""; if !text.isEmpty { second.append(text) } } else { secondOpen = text }
            secondUntil = max(secondUntil ?? 0, new.settledUntil)
        } else {
            if new.settled {
                firstOpen = ""
                if !text.isEmpty {
                    // The word that the recogniser began anew can come late, and then only the silence before tells.
                    let isAlone = (isFresh || new.from > (first.last?.to ?? 0) + 0.3) && Turns.isScrap(text, short: true), counts = !isAlone || new.sure ?? 1 >= least
                    first.append(Piece(text: text, from: new.from, to: new.to, sure: new.sure ?? 0.6, isAlone: isAlone, counts: counts))
                    if counts {
                        letters += Double(text.count)
                        weight += Double(text.count) * (new.sure ?? 0.6)
                        isFresh = false
                    }
                }
            } else { firstOpen = text }
            settledUntil = max(settledUntil, new.settledUntil)
        }
    }

    /// Until where it was asked to settle its words, while it has not.
    var cut: Double?
    /// Everything up to the cut is settled, and what comes now is read by itself. A guess that is still open was taken back.
    mutating func begin(_ until: Double) {
        guard let cut, until >= cut else { return }
        if isGuess { firstOpen = "" }
        (self.cut, isFresh) = (nil, true)
    }

    /// `isNew`: there was sound since the last one. Otherwise only the words were put right.
    mutating func pauses(isNew: Bool) {
        if isNew, let pause, breaks.last != pause { breaks.append(pause) }
        if isNew { before = newest }
        let count = text.split(whereSeparator: \.isWhitespace).count
        // The sound since then was a breath or a key. What the second hearing makes of it is no word either.
        if before.words > 0, count == before.words { (second, secondOpen) = (Array(second.prefix(before.second)), "") }
        (pause, newest) = (count, (count, second.count))
    }

    mutating func clear() { self = Hearing(settledUntil: settledUntil, secondUntil: secondUntil) }

    init(settledUntil: Double = 0, secondUntil: Double? = nil) { (self.settledUntil, self.secondUntil) = (settledUntil, secondUntil) }

    /// A guess that is most often a breath. It counts once it is settled or grows. The recogniser takes many of them back without a word.
    var isGuess: Bool { isFresh && !firstOpen.isEmpty && Turns.isScrap(firstOpen, short: true) }
    private var open: String { isGuess ? "" : firstOpen }
    var text: String { Turns.join(first.filter(\.counts).map(\.text) + [open]) }
    /// Everything it settled, however unsure it was.
    var raw: String { Turns.join(first.map(\.text)) }
    /// The words so far, without a “no” on its own that it is less sure of. For the sound of `part`, everything it wrote counts.
    func text(certain: Double, part: ClosedRange<Double>? = nil) -> String {
        Turns.join(first.filter { $0.counts && !($0.isAlone && $0.sure < certain && Turns.isBreath($0.text)) || part.map($0.isIn) == true }.map(\.text) + [open])
    }
    /// A “no” that may have been said and is left out.
    func mayBeNo(from least: Double, to certain: Double) -> Bool { first.contains { $0.isAlone && (least..<certain).contains($0.sure) && Turns.isBreath($0.text) } }
    /// Everything it wrote for this part of the sound, however unsure it was.
    func heard(_ part: ClosedRange<Double>) -> String { Turns.join(first.filter { $0.isIn(part) }.map(\.text)) }
    /// What it wrote after this time, if that is a stop.
    func stops(after time: Double) -> [ReadWord] { first.filter { $0.from > time && Turns.isStop($0.text) }.map { ReadWord($0.text, from: $0.from, to: $0.to, sure: $0.sure) } }
    var again: String { Turns.join(second + [secondOpen]) }
    var isOpen: Bool { !open.isEmpty }
    /// Whether anything of it is settled.
    var hasSettled: Bool { letters > 0 }
    /// How sure it is of all settled words together.
    var sure: Double { letters > 0 ? weight / letters : 0 }
}

/// Decides when someone speaks, pauses and has finished. It knows nothing of microphones, and its clock is the sound itself.
public struct Turns: Sendable {
    public struct Limits: Sendable {
        /// Silence after which the words so far are settled.
        public var pause = 0.3
        /// Silence after which nothing more is expected.
        public var end = 1.1
        /// The same, when the last word asks for another one.
        public var openEnd = 2.2
        /// Without a silence, as with music, this long without a new word counts as a pause.
        /// The recogniser can be more than a second behind, and a pause in the middle of a word would tear it apart.
        public var still = 2.0
        /// How much louder than the room speech is, in decibels.
        public var margin = 12.0
        /// Quieter than this is never speech.
        public var least = -56.0
        /// How long the recogniser may take over the last words before the ones so far are reported. More can follow, so that does no harm.
        public var patience = 0.6
        /// How long it may take before a request ends without them. Work starts with the end, so half a sentence must not pass for all of it.
        public var wait = 3.0
        /// How much surer another language has to be before its words count instead. The wrong one was never above 0.3 in our tests, and the right one never below 0.5.
        public var lead = 0.15
        /// The same for a word or two. An English “yes” was “yer” in Turkish and 0.16 ahead, and Turkish words were at least 0.18 ahead.
        public var shortLead = 0.17
        /// Words of the other language alone, less sure than this, are a noise and not speech.
        public var sure = 0.4
        /// After a pause, the recogniser begins anew and writes “no” for a breath, a hum or a key. It was never above 0.5 sure of that in our tests,
        /// and never below 0.9 of a word that was said. One or two words on their own have to be this sure.
        public var alone = 0.65
        /// So sure dictation has to be of a “no” that the reader did not hear, or of a short word that the reader heard differently.
        /// It was at most 0.89 sure of a noise, and at least 0.95 of nearly every short word that was said.
        public var certain = 0.93
        /// So sure it has to be of a “no” for a yes before it not to count. It was less sure of nearly every noise.
        public var doubt = 0.5
        /// How often the reader starts over while someone speaks, in seconds.
        public var again = 0.2
        public init() {}
    }

    public let limits: Limits
    /// Seconds of sound so far.
    public private(set) var time = 0.0
    /// The room without speech, in decibels.
    private var room = -60.0
    /// Where there was sound, newest last.
    private var loud: [(from: Double, to: Double)] = []
    /// Sound this short can be a key or a click.
    private var loudFor = 0.0
    private var quietSince = 0.0
    /// When the newest sound after a pause started.
    private var resumed = 0.0
    private var speaking = false
    private var spokeLast = 0.0
    private var began = 0.0
    private var told = false
    private var hearings: [Hearing]
    /// The language whose words count. The next request is most likely in the same one.
    public private(set) var tongue = 0
    /// The language of the request before. Another one has to be better than it, whichever settles its words first.
    private var home = 0
    private var shown = ""
    private var changed = 0.0
    /// Until where the recogniser was asked to settle its words, and when.
    private var asked: (until: Double, at: Double)?
    private var paused: Words?
    /// Since when it was quiet at the last pause.
    private var broke: Double?
    /// Set when the recogniser should settle everything up to this time. Whoever reads it sets it to nil.
    public var settle: Double?
    /// The language that somebody better reads, if there is one, and what they make of this sentence. The recogniser knows the names, and takes over when the reader fails.
    private var reader: Int?
    private let names: [Script.Name]
    private var script: Script?

    public init(_ limits: Limits = Limits(), tongues: Int = 1, reader: Int? = nil, names: [String] = []) {
        self.limits = limits
        self.names = names.map(Script.Name.init)
        self.reader = reader.flatMap { $0 < tongues ? $0 : nil }
        hearings = Array(repeating: Hearing(), count: max(1, tongues))
    }

    // MARK: Sound

    /// The loudness of the next piece of sound, in decibels below full scale.
    public mutating func sound(_ level: Double, lasting: Double) -> [Heard] {
        let from = time
        time += lasting
        defer { if speaking { spokeLast = time } }
        // Silence between two words is enough to know the room. Speech raises it only slowly.
        room = level < room ? max(level, -80) : min(level, room + 4 * lasting)
        var heard: [Heard] = []
        if level > max(room + limits.margin, limits.least) {
            if let last = loud.last, from - last.to < 0.12 { loud[loud.count - 1].to = time } else { loud.append((from, time)) }
            if from - quietSince >= limits.pause { resumed = from }
            if loud.count > 400 { loud.removeFirst(200) }
            loudFor += lasting
            quietSince = time
            if loudFor >= 0.08, !speaking {
                (speaking, began, told, changed) = (true, from, false, time)
                // Words often begin softly.
                if reader != nil { script = Script(from: max(0, from - 0.4)) }
                heard.append(.began)
            }
        } else if time - quietSince > 0.15 { loudFor = 0 }
        guard speaking else { return heard }
        return heard + advance()
    }

    /// Nobody has spoken for so many seconds, and nothing is expected any more. A click of a key is not speech.
    func isStill(for seconds: Double) -> Bool { !speaking && time - spokeLast > seconds }

    private var hasWords: Bool { hearings.indices.contains { !text($0).isEmpty } }
    /// Everything up to here is settled, in every language.
    private var settledUntil: Double { hearings.map(\.settledUntil).min() ?? 0 }
    private var isOpen: Bool { hearings.contains(where: \.isOpen) }

    /// Every sentence is heard in each language, and only one of them makes sense of it.
    private mutating func choose() {
        guard hearings.count > 1 else { return }
        if let reader, let script, script.sure >= 0.85 { return tongue = reader }
        // “Yes” was “yes” to both of them, and dictation was still surer of a Turkish “yer”. A stop is never overruled like that.
        if let reader, let script, !script.isForeign, Script.isSame(script.raw, hearings[reader].raw), hearings.indices.allSatisfy({ $0 == reader || !Self.isStop(hearings[$0].text) }) { return tongue = reader }
        let before = hearings[home], isLate = asked.map { time - $0.at > limits.wait } ?? false
        tongue = home
        // It has a short word too, and says in a moment how sure it is.
        if before.isGuess || before.isOpen && !before.hasSettled && Self.isShort(before.text), !isLate { return }
        let isShort = Self.isShort(before.text)
        for (index, one) in hearings.enumerated() where one.sure > hearings[tongue].sure && one.sure >= limits.sure
            && one.sure > before.sure + (isShort && !Self.isStop(one.text) ? limits.shortLead : limits.lead) {
            tongue = index
        }
    }

    private mutating func advance() -> [Heard] {
        // Music or a fan can hide the silence. Then no new words are the sign.
        let quiet = max(time - quietSince, hasWords ? time - max(changed, resumed) - limits.still + limits.pause : 0)
        guard hasWords else {
            // One short word can be on its way for a while, and it may be “stop”. So the recogniser is asked before this counts as no speech.
            let silence = time - max(quietSince, began)
            if silence < limits.pause { asked = nil } else if asked == nil {
                asked = (time, time)
                if settledUntil < quietSince { cut() }
            }
            let isOver = (isRead || silence > limits.end) && silence > (hearings.contains(where: \.isGuess) ? limits.end : limits.patience) && settledUntil >= quietSince || silence > limits.wait
            // Nothing is held up that long. Words that come later still count.
            guard isOver || !told && time - began > 1.6 else { return [] }
            defer { if isOver { reset() } else { told = true } }
            return told ? [] : [.nothing]
        }
        var heard: [Heard] = []
        if quiet < limits.pause {
            asked = nil
            return []
        }
        if asked == nil {
            asked = (time, time)
            if settledUntil < quietSince || isOpen { cut() }
        }
        guard let asked else { return [] }
        let settled = isSettled(asked), late = time - asked.at
        if settled || late > limits.patience {
            choose()
            for index in hearings.indices { hearings[index].pauses(isNew: broke != quietSince) }
            if let broke, broke != quietSince { script?.pauses.append(broke) }
            if isRead, let until = script?.until { script?.rest(at: min(quietSince + 0.15, until)) }
            broke = quietSince
            let words = words
            // Only another language made anything of it, and is not sure at all, or has not settled it yet.
            if words.text.isEmpty {
                guard quiet >= limits.end, !isOpen && !hearings.contains(where: \.isGuess) || late > limits.wait else { return [] }
                defer { reset() }
                return told ? [] : [.nothing]
            }
            // The second hearing alone is no news.
            if words.text != paused?.text { heard.append(.paused(words)) }
            paused = words
        }
        // Only dictation may have heard the “no” after a yes.
        let isHeard = settled && hearings[tongue].settledUntil >= min(asked.until, quietSince)
        if let paused, isHeard || late > limits.wait, quiet >= (Self.asksForMore(paused.text) && paused.other?.hasSuffix("?") != true ? limits.openEnd : limits.end) {
            heard.append(.ended(paused))
            reset()
        }
        return heard
    }

    /// Asks for final words. After that, every recogniser begins anew.
    private mutating func cut() {
        settle = time
        for index in hearings.indices { hearings[index].cut = time }
    }

    private func isSettled(_ asked: (until: Double, at: Double)) -> Bool {
        let until = min(asked.until, quietSince)
        if tongue == reader, let script {
            guard isRead else { return false }
            // Dictation is only there for names then, unless this may be the wrong language, or is so short that both have to hear it.
            if hearings.count < 2 && script.count > 2 || script.sure >= 0.85, time - asked.at > 0.08 { return true }
        }
        guard hearings[tongue].settledUntil >= until, !hearings[tongue].isOpen else { return false }
        // They come at nearly the same time, and are worth no more than that. Only if this may be the wrong language, the other one is worth more.
        let isLikely = hearings.count < 2 || hearings[tongue].sure >= limits.sure
        return isLikely && time - asked.at > 0.35 || hearings.allSatisfy { one in
            one.settledUntil >= until && !one.isOpen && one.secondUntil.map { $0 >= until && one.secondOpen.isEmpty } ?? true
        }
    }

    private mutating func reset() {
        // Music that goes on is not news each time.
        let goesOn = time - quietSince < 0.15
        (speaking, told, began, loudFor) = (goesOn, goesOn, time, 0)
        for index in hearings.indices { hearings[index].clear() }
        script = goesOn && reader != nil ? Script(from: time) : nil
        home = tongue
        (shown, asked, paused, broke) = ("", nil, nil, nil)
    }

    // MARK: Words

    public mutating func wrote(_ new: Written) -> [Heard] {
        let text = new.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // In a silence, a recogniser sometimes writes a word that nobody said.
        let silent = !loud.contains { $0.from < new.to + 0.1 && $0.to > new.from - 0.1 && $0.to > began - 0.1 }
        let counts = speaking && !silent && !text.isEmpty
        guard hearings.indices.contains(new.tongue) else { return [] }
        switch new.source {
        case .second:
            hearings[new.tongue].wrote(new, counts ? text : "", least: limits.alone)
            return []
        case .both:
            for index in hearings.indices {
                hearings[index].settledUntil = max(hearings[index].settledUntil, new.settledUntil)
                hearings[index].secondUntil = hearings[index].secondUntil.map { max($0, new.settledUntil) }
                hearings[index].begin(new.settledUntil)
            }
            return speaking && hasWords ? advance() : []
        case .first:
            let before = self.text(new.tongue)
            hearings[new.tongue].wrote(new, counts ? text : "", least: limits.alone)
            if new.settled { hearings[new.tongue].begin(new.settledUntil) }
            // Settling words can change them. That is no sign that someone still speaks. New words in any language are one.
            if asked == nil || !new.settled, speaking, self.text(new.tongue) != before { changed = time }
        }
        // In a long sentence, parts are settled on the way. They tell the language early.
        if new.settled, counts, hearings[home].hasSettled || self.text(home).isEmpty { choose() }
        return show()
    }

    private mutating func show() -> [Heard] {
        // Half a sentence in another language looks like nonsense here. It is known at the next pause.
        let isNonsense = tongue == reader && hearings.count > 1 && script?.isForeign == true
        let now = isNonsense ? "" : text(tongue)
        guard speaking, now != shown, !now.isEmpty else { return speaking && hasWords ? advance() : [] }
        shown = now
        // The sound went on without words for a while, so whoever listens has been told that it was nothing.
        let begins = told
        told = false
        return (begins ? [.began] : []) + [.words(now)] + advance()
    }

    /// The sound has ended, for example because the microphone was switched off.
    public mutating func finish() -> [Heard] {
        defer { reset() }
        guard speaking else { return [] }
        let words = words
        return words.text.isEmpty ? [.nothing] : [.ended(words)]
    }

    // MARK: The reader

    /// The sound that is worth reading now. Nil when all of it has been read, or was a moment ago.
    public var unread: Range<Double>? {
        guard speaking, reader != nil, let script else { return nil }
        // The end of a word is quiet, so it waits a moment for it, and is there before the pause counts.
        if time - quietSince >= 0.2 { return script.until < quietSince + 0.2 ? script.from..<time : nil }
        // Without a word so far, it is most likely music.
        let wait = script.until - script.from > 2 && script.count == 0 ? 0.5 : limits.again
        return time - script.until >= wait && time - script.from > 0.45 ? script.from..<time : nil
    }
    /// The sound before this is not needed any more.
    public var needs: Double { min(time - 1, script?.from ?? time) }

    /// What the reader made of the sound in `part`. The times of the words count from the start of all sound.
    public mutating func read(_ words: [ReadWord], in part: Range<Double>) -> [Heard] {
        // Another sentence may have begun since.
        guard speaking, let reader, script?.from == part.lowerBound, part.upperBound > script?.until ?? 0 else { return [] }
        let before = text(reader)
        script?.read(words.filter { word in loud.contains { $0.from < word.to + 0.3 && $0.to > word.from - 0.3 } }, until: part.upperBound)
        if asked == nil, text(reader) != before { changed = time }
        return show()
    }

    /// It does not work, so dictation has to do.
    public mutating func stopReading() { (reader, script) = (nil, nil) }
    /// It was not ready before. It begins with the next sentence.
    public mutating func startReading(_ tongue: Int) { if hearings.indices.contains(tongue) { reader = tongue } }

    /// The reader knows everything that was said before the silence. With music there is none, and then it is the moment when no words had come for a while.
    private var isRead: Bool { script.map { $0.until >= min(quietSince + 0.15, asked?.until ?? .infinity) } ?? true }

    private var readWords: [ReadWord]? {
        guard let reader, let script, script.until > script.from else { return nil }
        let mine = hearings[reader], isLate = asked.map { time - $0.at > limits.patience } ?? false
        // It does not answer any more, and half a request must not pass for all of it.
        if isLate, !isRead, !mine.text.isEmpty { return nil }
        let words = Script.name(script.words(whole: isRead || isLate, heard: mine.heard), from: mine.text, names: names)
        return words + (words.last.map { mine.stops(after: $0.to + 0.1) } ?? [])
    }

    /// What dictation made of a short sentence, when that is worth more. The reader needs a whole one: it misses one “yes” in five, and “wait” can become “Wade”.
    private func short(instead read: [ReadWord]) -> String? {
        guard let mine = reader.map({ hearings[$0] }), read.count < 3, Self.isShort(mine.text) else { return nil }
        let least = read.isEmpty && !Self.isBreath(mine.text) ? limits.alone : limits.certain
        // A stop counts even when it is unsure of it, unless the reader is sure of something else.
        let isStop = Self.isStop(mine.text) && (mine.sure >= limits.alone || read.allSatisfy { $0.sure < 0.9 })
        return mine.sure >= least || isStop ? mine.text(certain: limits.certain) : nil
    }

    /// What was said, as far as it is known in this language.
    private func text(_ tongue: Int) -> String {
        guard tongue == reader, let words = readWords else { return hearings[tongue].text }
        let text = short(instead: words) ?? Self.join(words.map(\.text))
        return Self.isFiller(text) ? "" : text
    }

    private var words: Words {
        var words = written
        words.mayBeNo = hearings[tongue].mayBeNo(from: limits.doubt, to: limits.certain)
        return words
    }
    private var written: Words {
        let mine = hearings[tongue], text = text(tongue)
        if tongue == reader, let script, let read = readWords {
            // Whichever of the two it was, the other one is the second hearing. What was said alone can be an answer, and then even a doubt matters.
            let mineToo = read.first.map { mine.text(certain: limits.certain, part: read.count < 3 ? $0.from...max($0.from, read.last!.to) : nil) } ?? ""
            let other = !read.isEmpty && text == Self.join(read.map(\.text)) ? mineToo : script.raw
            return Words(text, other: other.isEmpty || Script.isSame(other, text) ? nil : other, tongue: tongue, breaks: script.breaks(read))
        }
        // Where two languages are nearly as sure, the sentence can be a mix of them.
        let near = hearings.enumerated().first { $0.offset != tongue && $0.element.sure >= limits.sure && $0.element.sure > mine.sure - limits.lead }?.element.text ?? ""
        let other = mine.again.isEmpty ? near : mine.again
        // A question mark is worth keeping: it says that the sentence is over.
        return Words(text, other: other.isEmpty || Self.plain(other) == Self.plain(text) && !other.hasSuffix("?") ? nil : other, tongue: tongue, breaks: mine.breaks)
    }

    /// “.... Open the calculator” and “in.... Open the calculator” are what the second recogniser makes of silence.
    static func withoutDots(_ text: String) -> String {
        String(text.trimmingPrefix(/\s*\w{0,3}\s*(\.\.|…)[\s.…]*/))
    }

    static func join(_ pieces: [String]) -> String { pieces.filter { !$0.isEmpty }.joined(separator: " ") }

    static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// A word or two, or only very short ones. A stop is never one that may be left out.
    static func isScrap(_ text: String, short: Bool = false) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map { plain(String($0)) }.filter { !$0.isEmpty }
        return words.count < 3 && !(short && words.contains { $0.count > 3 }) && !words.contains(where: stops.contains)
    }
    static func isStop(_ text: String) -> Bool { isShort(text) && text.split(whereSeparator: \.isWhitespace).contains { stops.contains(plain(String($0))) } }
    private static let stops: Set<String> = ["stop", "dur", "cancel", "wait", "bekle"]
    /// What dictation writes for a breath, a hum or a key.
    static func isBreath(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).allSatisfy { ["no", "oh", "o", "0"].contains(plain(String($0))) } }
    /// Nobody asks for anything with these alone, whether they were said or not.
    private static func isFiller(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).allSatisfy { ["oh", "uh", "um", "uhm", "ah", "er", "well"].contains(plain(String($0))) } }
    private static func isShort(_ text: String) -> Bool { (1...3).contains(text.split(whereSeparator: \.isWhitespace).count) }

    /// Nobody ends a request with one of these words.
    static func asksForMore(_ text: String) -> Bool {
        guard let last = text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).last else { return false }
        return open.contains(String(last)) || text.hasSuffix(",")
    }

    private static let open: Set<String> = [
        "and", "or", "but", "then", "so", "because", "if", "when", "while", "which", "whose", "to", "the", "a", "an", "of", "for", "with", "from",
        "in", "on", "at", "by", "into", "as", "than", "my", "your", "our", "their", "its", "is", "are", "called", "named", "um", "uh", "er", "like",
        "ve", "veya", "ya", "ile", "için", "sonra", "ama", "çünkü", "eğer", "bir", "bu", "şu", "yani", "şey", "gibi", "kadar", "olan", "adlı",
    ]
}
