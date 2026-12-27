import Foundation

/// What a listener made out, with a second hearing where the two differ. Either can have a name or a word wrong.
public struct Words: Equatable, Sendable {
    public var text: String
    public var other: String?

    public init(_ text: String, other: String? = nil) {
        self.text = text
        self.other = other
    }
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

    public init(_ source: Source, _ text: String, from: Double, to: Double, settled: Bool, settledUntil: Double) {
        (self.source, self.text, self.from, self.to, self.settled, self.settledUntil) = (source, text, from, to, settled, settledUntil)
    }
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
    private var first: [String] = [], second: [String] = []
    private var firstOpen = "", secondOpen = ""
    private var shown = ""
    private var changed = 0.0
    private var settledUntil = 0.0
    /// The same for the second hearing, once there is one.
    private var secondUntil: Double?
    /// Until where the recogniser was asked to settle its words, and when.
    private var asked: (until: Double, at: Double)?
    private var paused: Words?
    /// Set when the recogniser should settle everything up to this time. Whoever reads it sets it to nil.
    public var settle: Double?

    public init(_ limits: Limits = Limits()) { self.limits = limits }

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

    private var hasWords: Bool { !(first.isEmpty && firstOpen.isEmpty) }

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
            if settledUntil < quietSince || !firstOpen.isEmpty { settle = time }
        }
        guard let asked else { return [] }
        let settled = isSettled(asked), late = time - asked.at
        if settled || late > limits.patience {
            let words = words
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
        guard settledUntil >= until, firstOpen.isEmpty else { return false }
        // It comes at nearly the same time, and is worth no more than that.
        return secondUntil.map { $0 >= until && secondOpen.isEmpty } ?? true || time - asked.at > 0.35
    }

    private mutating func reset() {
        // Music that goes on is not news each time.
        let goesOn = time - quietSince < 0.15
        (speaking, told, began, loudFor) = (goesOn, goesOn, time, 0)
        (first, second, firstOpen, secondOpen, shown) = ([], [], "", "", "")
        (asked, paused) = (nil, nil)
    }

    // MARK: Words

    public mutating func wrote(_ new: Written) -> [Heard] {
        let text = new.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // In a silence, a recogniser sometimes writes a word that nobody said.
        let silent = !loud.contains { $0.from < new.to + 0.1 && $0.to > new.from - 0.1 && $0.to > began - 0.1 }
        let counts = speaking && !silent && !text.isEmpty
        switch new.source {
        case .second:
            if new.settled { secondOpen = ""; if counts { second.append(text) } } else { secondOpen = counts ? text : "" }
            secondUntil = max(secondUntil ?? 0, new.settledUntil)
            return []
        case .both:
            settledUntil = max(settledUntil, new.settledUntil)
            secondUntil = secondUntil.map { max($0, new.settledUntil) }
            return speaking && hasWords ? advance() : []
        case .first:
            if new.settled { firstOpen = ""; if counts { first.append(text) } } else { firstOpen = counts ? text : "" }
            settledUntil = max(settledUntil, new.settledUntil)
        }
        let now = Self.join(first + [firstOpen])
        guard speaking, now != shown, !now.isEmpty else { return speaking && hasWords ? advance() : [] }
        shown = now
        // Settling words can change them. That is no sign that someone still speaks.
        if asked == nil || !new.settled { changed = time }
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
        let text = Self.join(first + [firstOpen]), other = Self.join(second + [secondOpen])
        // A question mark is worth keeping: it says that the sentence is over.
        return Words(text, other: other.isEmpty || Self.plain(other) == Self.plain(text) && !other.hasSuffix("?") ? nil : other)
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
