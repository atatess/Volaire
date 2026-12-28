import Foundation

/// What a listener made out, with a second hearing where the two differ. Either can have a name or a word wrong.
public struct Words: Equatable, Sendable {
    public var text: String
    public var other: String?
    /// Which of the languages it listens for they are in, counted from 0.
    public var tongue: Int
    /// How many of these words there were at each pause before this one, if that is known. Another language has other words.
    public var breaks: [Int]?

    public init(_ text: String, other: String? = nil, tongue: Int = 0, breaks: [Int]? = nil) {
        (self.text, self.other, self.tongue, self.breaks) = (text, other, tongue, breaks)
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
    private(set) var first: [String] = [], second: [String] = []
    private(set) var firstOpen = "", secondOpen = ""
    private var letters = 0.0, weight = 0.0
    /// How many words there were at each pause before this one, and at this one.
    private(set) var breaks: [Int] = [], pause: Int?
    var settledUntil = 0.0
    /// The same for the second hearing, once there is one.
    var secondUntil: Double?

    mutating func wrote(_ new: Written, _ text: String) {
        if new.source == .second {
            if new.settled { secondOpen = ""; if !text.isEmpty { second.append(text) } } else { secondOpen = text }
            secondUntil = max(secondUntil ?? 0, new.settledUntil)
        } else {
            if new.settled {
                firstOpen = ""
                if !text.isEmpty { first.append(text); letters += Double(text.count); weight += Double(text.count) * (new.sure ?? 0.6) }
            } else { firstOpen = text }
            settledUntil = max(settledUntil, new.settledUntil)
        }
    }

    /// `isNew`: there was sound since the last one. Otherwise only the words were put right.
    mutating func pauses(isNew: Bool) {
        if isNew, let pause, breaks.last != pause { breaks.append(pause) }
        pause = text.split(whereSeparator: \.isWhitespace).count
    }

    mutating func clear() { self = Hearing(settledUntil: settledUntil, secondUntil: secondUntil) }

    init(settledUntil: Double = 0, secondUntil: Double? = nil) { (self.settledUntil, self.secondUntil) = (settledUntil, secondUntil) }

    var text: String { Turns.join(first + [firstOpen]) }
    var again: String { Turns.join(second + [secondOpen]) }
    var isEmpty: Bool { first.isEmpty && firstOpen.isEmpty }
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
        /// Words of the other language alone, less sure than this, are a noise and not speech.
        public var sure = 0.4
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

    public init(_ limits: Limits = Limits(), tongues: Int = 1) {
        self.limits = limits
        hearings = Array(repeating: Hearing(), count: max(1, tongues))
    }

    // MARK: Sound

    /// The loudness of the next piece of sound, in decibels below full scale.
    public mutating func sound(_ level: Double, lasting: Double) -> [Heard] {
        let from = time
        time += lasting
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
                heard.append(.began)
            }
        } else if time - quietSince > 0.15 { loudFor = 0 }
        guard speaking else { return heard }
        return heard + advance()
    }

    private var hasWords: Bool { hearings.contains { !$0.isEmpty } }
    /// Everything up to here is settled, in every language.
    private var settledUntil: Double { hearings.map(\.settledUntil).min() ?? 0 }
    private var isOpen: Bool { hearings.contains { !$0.firstOpen.isEmpty } }

    /// Every sentence is heard in each language, and only one of them makes sense of it.
    private mutating func choose() {
        guard hearings.count > 1 else { return }
        let before = hearings[home]
        tongue = home
        for (index, one) in hearings.enumerated() where one.sure > hearings[tongue].sure && one.sure > before.sure + limits.lead && one.sure >= limits.sure {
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
                if settledUntil < quietSince { settle = time }
            }
            let isOver = silence > limits.patience && settledUntil >= quietSince || silence > limits.wait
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
            if settledUntil < quietSince || isOpen { settle = time }
        }
        guard let asked else { return [] }
        let settled = isSettled(asked), late = time - asked.at
        if settled || late > limits.patience {
            choose()
            for index in hearings.indices { hearings[index].pauses(isNew: broke != quietSince) }
            broke = quietSince
            let words = words
            // Only another language made anything of it, and is not sure at all.
            if words.text.isEmpty {
                guard quiet >= limits.end else { return [] }
                defer { reset() }
                return told ? [] : [.nothing]
            }
            // The second hearing alone is no news.
            if words.text != paused?.text { heard.append(.paused(words)) }
            paused = words
        }
        if let paused, settled || late > limits.wait, quiet >= (Self.asksForMore(paused.text) && paused.other?.hasSuffix("?") != true ? limits.openEnd : limits.end) {
            heard.append(.ended(paused))
            reset()
        }
        return heard
    }

    private func isSettled(_ asked: (until: Double, at: Double)) -> Bool {
        let until = min(asked.until, quietSince)
        guard hearings[tongue].settledUntil >= until, hearings[tongue].firstOpen.isEmpty else { return false }
        // They come at nearly the same time, and are worth no more than that. Only if this may be the wrong language, the other one is worth more.
        let isLikely = hearings.count < 2 || hearings[tongue].sure >= limits.sure
        return isLikely && time - asked.at > 0.35 || hearings.allSatisfy { one in
            one.settledUntil >= until && one.firstOpen.isEmpty && one.secondUntil.map { $0 >= until && one.secondOpen.isEmpty } ?? true
        }
    }

    private mutating func reset() {
        // Music that goes on is not news each time.
        let goesOn = time - quietSince < 0.15
        (speaking, told, began, loudFor) = (goesOn, goesOn, time, 0)
        for index in hearings.indices { hearings[index].clear() }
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
            hearings[new.tongue].wrote(new, counts ? text : "")
            return []
        case .both:
            for index in hearings.indices {
                hearings[index].settledUntil = max(hearings[index].settledUntil, new.settledUntil)
                hearings[index].secondUntil = hearings[index].secondUntil.map { max($0, new.settledUntil) }
            }
            return speaking && hasWords ? advance() : []
        case .first:
            let before = hearings[new.tongue].text
            hearings[new.tongue].wrote(new, counts ? text : "")
            // Settling words can change them. That is no sign that someone still speaks. New words in any language are one.
            if asked == nil || !new.settled, speaking, hearings[new.tongue].text != before { changed = time }
        }
        // In a long sentence, parts are settled on the way. They tell the language early.
        if new.settled, counts, hearings[home].hasSettled || hearings[home].isEmpty { choose() }
        let now = hearings[tongue].text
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

    private var words: Words {
        let mine = hearings[tongue], text = mine.text
        // Where two languages are nearly as sure, the sentence can be a mix of them.
        let near = hearings.enumerated().first { $0.offset != tongue && $0.element.sure >= limits.sure && $0.element.sure > mine.sure - limits.lead }?.element.text ?? ""
        let other = mine.again.isEmpty ? near : mine.again
        // A question mark is worth keeping: it says that the sentence is over.
        return Words(text, other: other.isEmpty || Self.plain(other) == Self.plain(text) && !other.hasSuffix("?") ? nil : other, tongue: tongue, breaks: mine.breaks)
    }

    static func join(_ pieces: [String]) -> String { pieces.filter { !$0.isEmpty }.joined(separator: " ") }

    static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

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
