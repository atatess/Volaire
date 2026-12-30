import Foundation

/// What the reader makes of a sentence while it is being said. It reads the sound from the start again and again, so words can still change.
struct Script: Sendable {
    /// Where the sound begins that is read each time, and how far it has been read.
    private(set) var from: Double
    private(set) var until: Double
    /// Words from before that. They stay as they are.
    private var firm: [ReadWord] = []
    private var all: [ReadWord] = []
    /// How many of the newest words the reading before had as well. The end of an unfinished word sounds like another one: “mice” for “my screen”.
    private var agreed = 0
    /// How many of them were there at the last pause, and when it was. Work may have started with those, so they stay, whatever a later reading makes of them.
    private var told = (words: 0, until: 0.0)
    /// Where the pauses before the newest sound were.
    var pauses: [Double] = []

    /// The model takes 15 seconds. A sentence is cut in a pause when it can be, and between two words when nobody pauses.
    static let long = 8.0, longest = 13.0

    init(from: Double) { (self.from, until) = (from, from) }

    mutating func read(_ words: [ReadWord], until: Double) {
        var new = words.filter { !Self.isHum($0.text) }
        if told.words > 0 {
            let old = all.prefix(told.words), again = new.prefix { $0.from < told.until }
            // Now that it goes on, a full stop can become a comma, or nothing.
            new = (again.count == old.count ? zip(old, again).map { Turns.plain($0.text) == Turns.plain($1.text) ? $1 : $0 } : Array(old)) + new.dropFirst(again.count)
        }
        let same = zip(all, new).prefix { Turns.plain($0.text) == Turns.plain($1.text) }.count
        // What has been shown can become another word, but does not go away and come back.
        agreed = max(same, min(agreed, new.count))
        (all, self.until) = (new, until)
        guard until - from > Self.longest else { return }
        // Music without words is not worth keeping.
        guard let cut = all.indices.dropFirst().filter({ all[$0].from > from + 4 && all[$0].from < until - 1.5 }).max(by: { gap($0) < gap($1) }) else {
            if all.isEmpty { from = until - 3 } else { settle(at: until) }
            return
        }
        firm += all[..<cut]
        from = (all[cut - 1].to + all[cut].from) / 2
        all.removeFirst(cut)
        agreed = max(0, agreed - cut)
        told.words = max(0, told.words - cut)
    }
    private mutating func settle(at time: Double) { (firm, all, agreed, told, from) = (firm + all, [], 0, (0, 0), time) }
    private func gap(_ index: Int) -> Double { all[index].from - all[index - 1].to }

    /// It is quiet since `time`, and everything before has been read.
    mutating func rest(at time: Double) {
        if until - from > Self.long, time > from { settle(at: min(time, until)) } else { (told, agreed) = ((all.count, time), all.count) }
    }

    var count: Int { firm.count + all.count }

    /// The words, without what was most likely no speech. `whole`: nobody is speaking any more, so the newest ones will not change.
    /// `heard` is what dictation wrote for a stretch of the sound. Both make words up from noises, but never the same ones.
    func words(whole: Bool, heard: (ClosedRange<Double>) -> String) -> [ReadWord] {
        var words = firm + (whole ? all : Array(all.prefix(agreed)))
        // A word or two on their own can be a click.
        var start = words.count
        for index in words.indices.reversed() where index == 0 || words[index].from - words[index - 1].to > 0.3 {
            let part = words[index..<start], text = part.map(\.text).joined(separator: " "), from = words[index].from
            if Turns.isScrap(text), !Self.counts(text, part.reduce(0) { $0 + $1.sure } / Double(part.count), heard(from...max(from, words[start - 1].to))) { words.removeSubrange(index..<start) }
            start = index
        }
        // The end of what is there so far looks like the end of a sentence to it.
        if !whole, let last = words.last { words[words.count - 1].text = String(last.text.reversed().drop { ".?!,".contains($0) }.reversed()) }
        return words
    }

    /// How many of these words there were at each pause.
    func breaks(_ words: [ReadWord]) -> [Int] {
        let all = count(words, before: .infinity)
        return pauses.map { count(words, before: $0) }.reduce(into: []) { if $1 > 0, $1 < all, $0.last != $1 { $0.append($1) } }
    }
    /// The name of an app can be two words.
    func count(_ words: [ReadWord], before time: Double) -> Int { words.reduce(0) { $1.from < time ? $0 + $1.text.split(whereSeparator: \.isWhitespace).count : $0 } }

    /// How sure it is of all of it. It writes English words for any language, but is never this sure of them.
    var sure: Double {
        let words = firm + all
        return words.count < 3 ? 0 : words.reduce(0) { $0 + $1.sure } / Double(words.count)
    }

    /// Most likely another language. It was at most 0.64 sure of Turkish in our tests, and at least 0.72 of the first words of an English sentence.
    var isForeign: Bool {
        let words = firm + all
        return !words.isEmpty && words.reduce(0) { $0 + $1.sure } / Double(words.count) < 0.67
    }

    /// Everything it wrote, also what most likely was no speech.
    var raw: String { Turns.join((firm + all).map(\.text)) }

    /// Whether a word or two on their own were said. For clicks, coughs and hums it wrote only these words, never “no” or “stop”, and was up to 0.65 sure.
    /// It can be as unsure as that of a “no” that was said. `heard` is what dictation wrote for the same sound.
    private static func counts(_ text: String, _ sure: Double, _ heard: String) -> Bool {
        if isSame(text, heard) { return true }
        let isMadeUp = text.split(separator: " ").contains { ["yeah", "okay", "ok", "oh", "uh", "um", "ah"].contains(Turns.plain(String($0))) }
        return sure >= (isMadeUp ? 0.7 : 0.4) || !isMadeUp && !heard.isEmpty
    }
    static func isSame(_ one: String, _ other: String) -> Bool {
        func plain(_ text: String) -> String { let text = Turns.plain(text); return ["ok": "okay", "yeah": "yes", "yep": "yes"][text] ?? text }
        return plain(one) == plain(other)
    }

    /// Somebody hums or breathes out loud.
    private static func isHum(_ text: String) -> Bool { ["hmm", "hm", "mm", "mmm", "mhm", "mmhmm"].contains(Turns.plain(text)) }

    // MARK: Names

    /// The name of an app, and its words as they are compared.
    struct Name: Sendable {
        let text: String, parts: [String]
        init(_ text: String) { (self.text, parts) = (text, text.split(whereSeparator: \.isWhitespace).map { Turns.plain(String($0)) }) }
    }

    /// Dictation is given the names of apps, and the reader is not. So where dictation wrote one of them, and the reader something that sounds like it, the name counts.
    static func name(_ words: [ReadWord], from dictation: String, names: [Name]) -> [ReadWord] {
        let heard = dictation.split(whereSeparator: \.isWhitespace), plain = heard.map { Turns.plain(String($0)) }
        var words = words
        guard !words.isEmpty, !heard.isEmpty else { return words }
        for name in names {
            guard let first = name.parts.first, let start = plain.indices.first(where: { plain[$0] == first && plain[$0...].starts(with: name.parts) }) else { continue }
            let end = start + name.parts.count, mine = words.map { Turns.plain($0.text) }
            func put(_ place: Range<Int>) {
                let last = words[place.upperBound - 1], tail = String(last.text.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
                words.replaceSubrange(place, with: [ReadWord(name.text + tail, from: words[place.lowerBound].from, to: last.to, sure: last.sure)])
            }
            if let same = mine.indices.first(where: { mine[$0...].starts(with: name.parts) }) {
                // “Notes” is the app, and “notes” can be anything.
                if name.parts.count == 1, heard[start].first?.isUppercase == true { put(same..<same + 1) }
                continue
            }
            // The words around it tell where it belongs.
            let before = start > 0 ? plain[start - 1] : nil, after = end < plain.count ? plain[end] : nil
            func fits(_ place: Range<Int>) -> Bool {
                guard place.upperBound <= mine.count else { return false }
                let left = place.lowerBound > 0 ? mine[place.lowerBound - 1] : nil, right = place.upperBound < mine.count ? mine[place.upperBound] : nil
                return left == before && right == after && mine[place].allSatisfy { !kept.contains($0) } && isLike(mine[place].joined(), name.parts.joined())
            }
            let places: [Range<Int>] = mine.indices.flatMap { [$0..<$0 + 1, $0..<$0 + 2] }
            if let place = places.first(where: fits) { put(place) }
        }
        return words
    }

    /// No app is worth losing one of these. “Do not send it” sounds like “Do Notes send it”.
    private static let kept: Set<String> = ["no", "not", "dont", "never", "stop", "wait", "cancel", "undo", "yes", "yeah", "ok", "okay"]

    /// “Valet” for “Volaire” and “dooman” for “Duman”, but not “notebooks” for “Notes”.
    static func isLike(_ one: String, _ other: String) -> Bool {
        func bones(_ text: String) -> [Character] { text.folding(options: .diacriticInsensitive, locale: nil).filter { !"aeiouyhw".contains($0) }.map { $0 == "z" ? "s" : $0 == "c" || $0 == "q" ? "k" : $0 } }
        let (one, other) = (bones(one), bones(other))
        guard let first = one.first, first == other.first, abs(one.count - other.count) < 2 else { return false }
        return one.last == other.last || one.count > 1 && other.count > 1 && one[1] == other[1] && max(one.count, other.count) < 4
    }
}
