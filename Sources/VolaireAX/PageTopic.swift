import Foundation
import NaturalLanguage

public enum PageTopicError: Error, Sendable, Equatable, LocalizedError {
    case empty, negated, ambiguous, generic

    public var errorDescription: String? {
        switch self {
        case .empty: "Name what to look for on the page."
        case .negated: "There may be an exclusion or a negation. Describe only what you want to find, or put an exact name in quotes."
        case .ambiguous: "Ask for one topic at a time, with any quotation marks closed."
        case .generic: "That could describe almost any passage. Add a specific name or subject."
        }
    }
}

/// What an English request asks to find on a web page, read locally and without a model.
///
/// `score` only ranks text that may be worth revealing. `matches` judges a passage read after
/// scrolling, and prefers a miss to a wrong match. Neither approves nor performs anything.
public struct PageTopic: Sendable {
    /// Something the passage must say.
    private enum Need: Equatable {
        case word(String)
        /// Consecutive words, exactly. `cased` when only capitals tell a name from ordinary words.
        case name([String], cased: Bool)
        case amount(Amount)
        /// A number without a known unit, which means little away from the words beside it.
        case number(String, near: String?)
    }

    private var needs: [Need] = []
    /// Indices of the needs that are more than generic words.
    private var strong: Set<Int> = []
    /// Units asked for by name, as in “in hours”.
    private var units: [String] = []
    private var compares = false
    private var needsNumber = false
    /// The two things compared, when both are named.
    private var sides: Set<Int> = []

    public init(_ goal: String) throws {
        try WindowPrompt.check(goal, limit: 500)
        let (quotes, rest) = Self.quotes(in: goal)
        guard goal.contains(where: { $0.isLetter || $0.isNumber }) else { throw PageTopicError.empty }
        guard !rest.contains(where: { "\"“”«»".contains($0) }) else { throw PageTopicError.ambiguous }

        let request = Text.replace(Text.replace(rest, Vocabulary.place, with: " "), Vocabulary.format, with: " ")
        let tokens = Token.all(in: request)
        let keys = tokens.map(\.key)
        guard Vocabulary.negations.isDisjoint(with: keys), !keys.contains(where: { $0.hasSuffix("n't") }),
              !["stop", "cancel"].contains(keys.first) else { throw PageTopicError.negated }
        guard Vocabulary.alternatives.isDisjoint(with: keys), !Text.matches(request, Vocabulary.secondSentence),
              !zip(keys, keys.dropFirst()).contains(where: { $0 == "and" && Vocabulary.verbs.contains($1) })
        else { throw PageTopicError.ambiguous }
        compares = !Vocabulary.comparisons.isDisjoint(with: keys)

        for quote in quotes {
            let words = Token.all(in: quote)
            let specific = words.contains { !Vocabulary.isGeneric($0) }
            guard specific || (words.count > 1 && words.allSatisfy(\.isCapitalized)) else { throw PageTopicError.generic }
            add(.name(words.map(specific ? \.key : \.raw), cased: !specific), strong: true)
        }
        if quotes.count > 1 { sides = [0, 1] }
        read(tokens)
        guard !strong.isEmpty else { throw PageTopicError.generic }
    }

    // MARK: Reading the request

    private mutating func add(_ need: Need, strong isStrong: Bool) {
        guard !needs.contains(need) else { return }
        needs.append(need)
        if isStrong { strong.insert(needs.count - 1) }
    }

    private mutating func read(_ tokens: [Token]) {
        // Capitals mean nothing in a request typed entirely in them.
        let mixed = tokens.contains { $0.raw.contains(where: \.isLowercase) }
        func isName(_ index: Int) -> Bool {
            mixed && tokens.indices.contains(index) && tokens[index].isCapitalized
        }
        let start = Vocabulary.lead(of: tokens, isName: isName)
        var index = start
        var joined = false
        while index < tokens.count {
            let token = tokens[index], next = index + 1 < tokens.count ? tokens[index + 1] : nil
            let count = needs.count
            defer {
                if compares, joined, sides.isEmpty, count > 0, needs.count > count { sides = [count - 1, count] }
                if needs.count > count { joined = false }
            }
            if let amount = Amount.read(tokens, at: index) {
                if amount.unit != nil {
                    add(.amount(amount), strong: true)
                } else {
                    // “Chapter 3” belongs to the word before it, and “3 bedrooms” to the one after.
                    let beside = [index - 1, amount.end].filter { $0 >= start && $0 < tokens.count }.map { tokens[$0].key }
                    let near = beside.first { !Vocabulary.function.contains($0) }
                    add(.number(amount.value, near: near), strong: false)
                }
                index = amount.end
                continue
            }
            if token.isSymbol { index += 1; continue }
            // An unquoted trailing request for "the … results" describes
            // what to return. Keep qualifiers such as dates and prices.
            if !strong.isEmpty, index == tokens.count - 1,
               ["result", "results", "findings"].contains(token.key) {
                break
            }
            if !strong.isEmpty, index == tokens.count - 1, ["figures", "numbers", "times"].contains(token.key) {
                needsNumber = true
                break
            }
            if token.key == "in", let next, let unit = Amount.unit(next),
               index + 2 == tokens.count || Vocabulary.function.contains(tokens[index + 2].key) {
                units.append(unit)
                index += 2
                continue
            }
            if Vocabulary.function.contains(token.key) {
                // “US”, “IT” and “WHO” are names only while they keep their capitals.
                if mixed, token.isAcronym {
                    add(.name([token.raw], cased: true), strong: true)
                } else if Vocabulary.joiners.contains(token.key) {
                    joined = true
                }
                index += 1
                continue
            }
            var end = index + 1
            while isName(index), isName(end), !Vocabulary.function.contains(tokens[end].key), !tokens[end].isNumber { end += 1 }
            let first = index > 0 && tokens[index - 1].raw == "The" && isName(index) ? index - 1 : index
            let words = tokens[first..<end]
            let specific = words.contains { !Vocabulary.isGeneric($0) }
            add(words.count > 1 ? .name(words.map(\.key), cased: false) : .word(token.key), strong: specific)
            index = end
        }
    }

    private static func quotes(in goal: String) -> (quotes: [String], rest: String) {
        let quotes = Text.ranges(Vocabulary.quote, in: goal).map { String(goal[$0].dropFirst().dropLast()) }
        return (quotes, Text.replace(goal, Vocabulary.quote, with: " , "))
    }

    // MARK: Ranking

    /// How much a piece of text, on screen or not, looks like the topic. Zero when it shares nothing specific.
    func score(_ text: String, under heading: String? = nil) -> Int {
        let block = Block(String(text.prefix(4000)))
        let segments = block.kind == .row ? block.segments : [Array(block.segments.joined())]
        let body = found(in: segments)
        let measured = (compares || !units.isEmpty) && hasAmounts(in: segments)
        let context = heading.map { found(in: [Token.all(in: $0)]) } ?? []
        guard !body.isDisjoint(with: strong) || (measured && !context.isDisjoint(with: strong)) else { return 0 }
        var score = body.reduce(0) { $0 + (strong.contains($1) ? 10 : 3) }
        if body.union(context).count == needs.count { score += 20 }
        if measured { score += 30 }
        if block.kind == .prose || block.kind == .row { score += 5 }
        return score
    }

    // MARK: Judging a passage

    /// Whether a passage from a web page says something about the whole topic, rather than only naming it.
    public func matches(_ passage: VisiblePassage) -> Bool {
        passage.isWeb && matchesContent(passage)
    }

    /// Shared evidence test for a page or an explicitly scoped native document.
    func matchesContent(_ passage: VisiblePassage) -> Bool {
        let blocks = passage.text.components(separatedBy: "\n\n").map(Block.init)
        var labels = 0
        var heading: Int?
        for index in blocks.indices {
            switch blocks[index].kind {
            case .label:
                labels += 1
                // Three short lines in a row are a menu or a table of contents.
                heading = labels < 3 ? index : nil
                if !compares, blocks[index].statesValue, holds(blocks[index].segments) { return true }
                continue
            case .menu:
                // So is whatever follows “Contents”.
                (labels, heading) = (2, nil)
                continue
            case .value:
                if !compares, labels == 1, let heading, heading == index - 1,
                   isExactly(blocks[heading]), hasAmounts(in: blocks[index].segments) { return true }
            case .prose:
                if proseHolds(blocks, at: index, heading: heading) { return true }
            case .row:
                if index == 0 || blocks[index - 1].kind != .row {
                    let rows = blocks[index...].prefix { $0.kind == .row }.map(\.segments)
                    if tableHolds(rows, heading: heading.map { blocks[$0].segments } ?? []) { return true }
                }
            }
            labels = 0
        }
        return false
    }

    private func proseHolds(_ blocks: [Block], at index: Int, heading: Int?) -> Bool {
        let title = heading.map { blocks[$0].segments } ?? []
        let segments = blocks[index].segments
        // Words far apart in a long paragraph may have nothing to do with each other.
        for start in 0..<max(segments.count - 1, 1) {
            // Joined, because “St. Louis” can be read as the end of one sentence and the start of another.
            let window = [Array(segments[start..<min(start + 2, segments.count)].joined())]
            if !found(in: window).isEmpty, holds(window, heading: title) { return true }
        }
        // A heading that names the whole topic speaks for the text right below it.
        guard let heading, heading == index - 1, found(in: title).count == needs.count else { return false }
        let section = blocks[index...].prefix { [.prose, .value].contains($0.kind) }.flatMap(\.segments)
        return holds(section, heading: title)
    }

    private func holds(_ body: [[Token]], heading: [[Token]] = []) -> Bool {
        let inBody = found(in: body)
        return inBody.union(found(in: heading)).count == needs.count && sides.isSubset(of: inBody) && hasAmounts(in: body)
    }

    /// Every value is read with its row and its own column's name, never a neighboring column's.
    private func tableHolds(_ rows: [[[Token]]], heading: [[Token]]) -> Bool {
        // Menus also arrive as cells, but without any figures.
        guard rows.joined().joined().contains(where: \.isNumber) else { return false }
        let hasHead = rows.count > 1 && !rows[0].joined().contains(where: \.isNumber)
        let above = found(in: heading)
        var cells: [(found: Set<Int>, amounts: [Amount])] = []
        for row in rows.dropFirst(hasHead ? 1 : 0) {
            for column in row.indices {
                let name = hasHead && rows[0].count == row.count ? rows[0][column] : []
                let unit = name.lazy.compactMap(Amount.unit).first
                let amounts = Amount.all(in: row[column]).map { $0.unit == nil ? $0.with(unit: unit) : $0 }
                let found = found(in: row + [name])
                guard !row[column].isEmpty, !found.isEmpty || above.count == needs.count else { continue }
                cells.append((found, amounts))
            }
        }
        guard compares else {
            return cells.contains { cell in
                cell.found.union(above).count == needs.count
                    && units.allSatisfy { unit in cell.amounts.contains { $0.isIn(unit) } }
            }
        }
        // “Mars rotation” is where that row and column meet, not everything else known about Mars.
        cells.removeAll { $0.amounts.isEmpty }
        let best = cells.map(\.found.count).max() ?? 0
        cells.removeAll { $0.found.count < best }
        let named = cells.reduce(into: Set<Int>()) { $0.formUnion($1.found) }
        return named.union(above).count == needs.count && sides.isSubset(of: named) && cells.count > 1
            && units.allSatisfy { unit in cells.filter { $0.amounts.contains { $0.isIn(unit) } }.count > 1 }
    }

    /// Whether a label names the topic and nothing more, so a bare value after it can only be the topic's.
    private func isExactly(_ block: Block) -> Bool {
        guard found(in: block.segments).count == needs.count else { return false }
        let words = needs.flatMap { need -> [String] in
            switch need {
            case let .word(word): [word]
            case let .name(words, _): words.map { $0.lowercased() }
            case .amount, .number: []
            }
        }
        return block.segments.joined().allSatisfy { token in
            token.isNumber || Vocabulary.function.contains(token.key) || words.contains { Text.same($0, token.key) }
        }
    }

    /// Whether the figures the request implies are there: two for a comparison, one for a unit.
    private func hasAmounts(in segments: [[Token]]) -> Bool {
        let amounts = segments.flatMap(Amount.all)
        if needsNumber && amounts.allSatisfy(\.isDate) { return false }
        func values(_ unit: String) -> Set<String> { Set(amounts.filter { $0.isIn(unit) }.map(\.value)) }
        guard units.isEmpty else { return units.allSatisfy { values($0).count >= (compares ? 2 : 1) } }
        guard compares, sides.isEmpty else { return true }
        let measured = Dictionary(grouping: amounts.filter { !$0.isDate }, by: \.unit)
        return measured.values.contains { Set($0.map(\.value)).count > 1 }
    }

    private func found(in segments: [[Token]]) -> Set<Int> {
        Set(needs.indices.filter { index in segments.contains { Self.says(needs[index], $0) } })
    }

    private static func says(_ need: Need, _ tokens: [Token]) -> Bool {
        switch need {
        case let .word(word):
            return tokens.contains { Text.same($0.key, word) }
        case let .name(words, cased):
            guard tokens.count >= words.count else { return false }
            return (0...(tokens.count - words.count)).contains { start in
                words.indices.allSatisfy { (cased ? tokens[start + $0].raw : tokens[start + $0].key) == words[$0] }
            }
        case let .amount(wanted):
            return Amount.all(in: tokens).contains { $0.value == wanted.value && $0.isIn(wanted.unit ?? "") }
        case let .number(value, near):
            return Amount.all(in: tokens).contains { amount in
                let around = tokens[max(amount.start - 2, 0)..<min(amount.end + 2, tokens.count)]
                return amount.value == value && (near.map { near in around.contains { Text.same($0.key, near) } } ?? true)
            }
        }
    }
}

// MARK: - Text

/// One paragraph, heading, list item or table row of a passage. Which one is inferred from its text.
private struct Block {
    enum Kind { case prose, row, value, label, menu }

    let kind: Kind
    /// Sentences, or the cells of a row.
    let segments: [[Token]]
    /// A label that carries its own value, such as “Deadline: 12 May”.
    let statesValue: Bool

    init(_ text: String) {
        if text.contains(" | ") {
            segments = text.components(separatedBy: " | ").map(Token.all)
            (kind, statesValue) = (.row, false)
            return
        }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        let sentences = tokenizer.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }
        segments = sentences.map(Token.all)
        let words = segments.reduce(0) { $0 + $1.count }
        // Headings can be long or end in a question mark, so only a statement counts.
        let isProse = zip(sentences, segments).contains { $1.count > 3 && Text.matches($0, Vocabulary.statement) }
            || text.split(separator: "\n").contains { !$0.hasSuffix("?") && $0.split(separator: " ").count > 13 }
        if Text.matches(text, Vocabulary.menu) {
            kind = .menu
        } else if isProse {
            kind = .prose
        } else {
            let opening = Amount.all(in: segments.first ?? []).first
            let isValue = words < 7 && opening?.isMeasured == true && (opening?.start ?? 9) < 2
                && segments.last?.last?.key != "read"
            kind = isValue ? .value : .label
        }
        statesValue = kind == .label && text.firstIndex(of: ":").map {
            Amount.all(in: Token.all(in: String(text[$0...]))).contains(where: \.isMeasured)
        } == true
    }
}

/// A word, a number or a unit sign.
private struct Token: Equatable {
    let raw: String
    /// Folded, without a possessive ending or digit grouping.
    let key: String

    private static let grouped = Text.pattern(#"^-?\d{1,3}(,\d{3})+(\.\d+)?$"#)
    private static let speed = Text.pattern(#"\bkm/h\b"#)
    private static let token = Text.pattern(#"(?<![\p{L}\p{N}])[-−]?\p{Nd}+(?:[.,]\p{Nd}+)*|\p{L}[\p{L}\p{M}\p{Nd}]*(?:['’]\p{L}+)*|[$€£¥₺₹%]|°[CF]?"#)

    var isNumber: Bool { key.last?.isNumber == true && key.allSatisfy { $0.isNumber || "-.,".contains($0) } }
    var isSymbol: Bool { !key.contains { $0.isLetter || $0.isNumber } }
    var isCapitalized: Bool { raw.first?.isUppercase == true }
    var isAcronym: Bool { (2...3).contains(raw.count) && raw.allSatisfy(\.isUppercase) }

    init(_ raw: String) {
        self.raw = raw
        var key = raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "−", with: "-")
        if key.hasSuffix("'s") { key.removeLast(2) }
        if key.contains(","), Text.matches(key, Self.grouped) { key.removeAll { $0 == "," } }
        self.key = key
    }

    static func all(in text: String) -> [Token] {
        var tokens: [Token] = []
        var end: String.Index?
        let text = Text.replace(text, speed, with: "kmh")
        for range in Text.ranges(token, in: text) {
            let token = Token(String(text[range]))
            // “3D” is one word, while “24h” is an amount.
            if end == range.lowerBound, let last = tokens.last, last.isNumber, !token.isSymbol, Amount.unit(token) == nil {
                tokens[tokens.count - 1] = Token(last.raw + token.raw)
            } else {
                tokens.append(token)
            }
            end = range.upperBound
        }
        return tokens
    }
}

/// A number with its scale and unit, such as “24.6 hours” or “$3 million”.
private struct Amount: Equatable {
    let value: String
    var unit: String?
    let start: Int
    let end: Int
    var isDate = false

    var isMeasured: Bool { unit != nil || isDate }

    static func == (a: Amount, b: Amount) -> Bool { a.value == b.value && a.unit == b.unit }

    func with(unit: String?) -> Amount {
        var copy = self
        copy.unit = unit
        return copy
    }

    /// “Pounds” covers both money and weight, and “degrees” covers every scale.
    func isIn(_ wanted: String) -> Bool { unit == wanted || unit?.hasPrefix(wanted + " ") == true }

    static func all(in tokens: [Token]) -> [Amount] {
        var amounts: [Amount] = [], index = 0
        while index < tokens.count {
            if let amount = read(tokens, at: index) {
                amounts.append(amount)
                index = amount.end
            } else { index += 1 }
        }
        return amounts
    }

    static func read(_ tokens: [Token], at start: Int) -> Amount? {
        var index = start
        var unit: String?
        if "$€£¥₺₹".contains(tokens[index].key), index + 1 < tokens.count {
            unit = Self.unit(tokens[index])
            index += 1
        }
        guard tokens[index].isNumber else { return nil }
        var value = tokens[index].key
        let year = value.count == 4 && Int(value).map { (1500...2199).contains($0) } == true && !tokens[index].raw.contains(",")
        index += 1
        if index < tokens.count, ["thousand", "million", "billion", "trillion"].contains(tokens[index].key) {
            value += " " + tokens[index].key
            index += 1
        }
        if unit == nil, index < tokens.count, let found = Self.unit(tokens[index]) {
            unit = found
            index += 1
        }
        let beside = [start - 1, index].filter(tokens.indices.contains).map { tokens[$0].key }
        let isDate = unit == nil && (year || !Vocabulary.months.isDisjoint(with: beside))
        return Amount(value: value, unit: unit, start: start, end: index, isDate: isDate)
    }

    static func unit(_ token: Token) -> String? {
        // “5G” is not five grams.
        token.raw.count == 1 && token.isCapitalized ? nil : units[token.key]
    }

    private static let units: [String: String] = {
        let names = """
            second: seconds sec secs|minute: minutes min mins|hour: hours hr hrs h|day: days|week: weeks wk wks
            month: months|year: years yr yrs|millimeter: millimeters millimetre millimetres mm
            centimeter: centimeters centimetre centimetres cm|meter: meters metre metres
            kilometer: kilometers kilometre kilometres km|inch: inches|foot: feet ft|yard: yards|mile: miles mi
            gram: grams g|kilogram: kilograms kg kgs|ounce: ounces oz|pound: pounds|pound weight: lb lbs
            ton: tons tonne tonnes|liter: liters litre litres|milliliter: milliliters millilitre millilitres ml
            gallon: gallons|percent: % pct|degree: degrees °|degree c: °c|degree f: °f|dollar: dollars $ usd
            euro: euros € eur|pound sterling: £ gbp|yen: ¥ jpy|lira: ₺|rupee: rupees ₹ inr|mph: mph|kmh: kmh kph
            watt: watts|kilowatt: kilowatts kw|kwh: kwh|megabyte: megabytes mb|gigabyte: gigabytes gb
            terabyte: terabytes tb|hertz: hz|megahertz: mhz|gigahertz: ghz
            """
        var units: [String: String] = [:]
        for line in names.split(whereSeparator: { $0 == "|" || $0 == "\n" }) {
            let parts = line.split(separator: ":")
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            units[name] = name
            for alias in parts[1].split(separator: " ") { units[String(alias)] = name }
        }
        return units
    }()
}

private enum Text {
    /// Every pattern is a constant, so one that doesn't compile fails the first test to reach it.
    static func pattern(_ source: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source, options: .caseInsensitive)
    }

    static func ranges(_ pattern: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func replace(_ text: String, _ pattern: NSRegularExpression, with replacement: String) -> String {
        pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }

    /// Equal but for a regular plural. “Parking” is not “park”, and “planes” are not “plans”.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (one, many) = a.count < b.count ? (a, b) : (b, a)
        guard one.count > 2, many.hasSuffix("s"), many != "news" else { return false }
        if many == one + "s" { return !one.hasSuffix("s") }
        if many == one + "es" { return ["s", "x", "z", "ch", "sh", "o"].contains(where: one.hasSuffix) }
        return one.hasSuffix("y") && many == one.dropLast() + "ies"
    }
}

/// Ordinary English only. Nothing here names a site, an app or a subject.
private enum Vocabulary {
    static let format = Text.pattern(#"\s+(?:briefly|concisely|in\s+(?:one|two|three|\d+)\s+(?:words?|sentences?|bullets?))\s*[.?!]?$"#)
    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    static let negations = set("don't dont not never no nor none neither nothing avoid without except excluding exclude unless ignore skip instead rather but")
    static let alternatives = set("or either then maybe perhaps whichever whatever etc")
    static let comparisons = set("compare compares compared comparing comparison comparisons contrast versus vs difference differences")
    static let joiners = set("and with to versus vs against than")
    static let months = set("""
        january february march april may june july august september october november december \
        jan feb mar apr jun jul aug sep sept oct nov dec
        """)
    static let verbs = set("""
        find show tell get give locate look search read copy pull grab extract quote check see bring fetch scroll go jump \
        summarize summarise explain describe list identify compare contrast collect draft write make create \
        rewrite condense shorten paraphrase
        """)
    /// Words that carry no topic wherever they appear.
    static let function = comparisons.union(set("""
        a an the of to for from in on at by with into onto as and than between against per about regarding concerning \
        is are was were be been do does did has have had can could would should will it its this that these those there here \
        what which who whom whose when where why how i me my we us our you your they their he she his her \
        both each every any some all so if also only just please
        """))
    /// Words that can open a request before its topic.
    private static let opening = verbs.union(function).union(set("""
        want need like know learn let up out information info detail details fact facts evidence section passage paragraph \
        part text sentence statement page article content key main important relevant exact specific much many
        """))
    private static let extents = set("long far often old big tall high fast soon late early deep large heavy wide")
    /// Real words that fit too many passages to identify one.
    private static let weak = opening.union(extents).union(set("""
        data table chart graph list number numbers value values name names date dates time times price prices cost costs \
        item items result results type types example examples overview summary introduction conclusion home menu contact \
        link links button image images picture video thing things stuff topic subject title heading headline caption label \
        website site web webpage document window screen tab new latest recent current best good better top first last next \
        more most other same different total average amount amounts size sizes option options feature features question \
        questions answer answers note notes point points quote source sources word words
        """))

    static func isGeneric(_ token: Token) -> Bool {
        token.isNumber || token.isSymbol || token.key.count < 2 || Amount.unit(token) != nil
            || weak.contains(token.key) || weak.contains { Text.same($0, token.key) }
    }

    /// Where the topic starts: “please show me how long” opens a request, but “Key West” is a name.
    static func lead(of tokens: [Token], isName: (Int) -> Bool) -> Int {
        var index = 0
        while index < tokens.count {
            let key = tokens[index].key
            if isName(index), tokens[index].isAcronym || (index > 0 && key != "the" && isName(index + 1)) { break }
            // A unit phrase belongs to the topic, and so does anything an amount follows.
            if key == "in", index + 1 < tokens.count, Amount.unit(tokens[index + 1]) != nil { break }
            guard opening.contains(key) || (index > 0 && tokens[index - 1].key == "how" && extents.contains(key)) else { break }
            index += 1
        }
        return index
    }

    static let quote = Text.pattern(#""([^"“”]+)"|“([^"“”]+)”|«([^«»]+)»|(?<![\p{L}\p{N}])['‘]([^'‘’]+)['’](?![\p{L}\p{N}])"#)
    /// Dotted leaders in a table of contents don't end a sentence, and footnote marks may follow one, even cut in two.
    static let statement = Text.pattern(#"(?<!\.)[.!]["'”’)\]*†‡]*(?:\[\d*\]?)*\s*$"#)
    static let place = Text.pattern(#"\b(?:on|in|from|of|at)\s+(?:this|the|that)\s+(?:(?:current|open|visible|same)\s+)?(?:web\s?page|page|web\s?site|site|article|document|window|tab|screen|browser)\b"#)
    static let secondSentence = Text.pattern(#"[!?;\n]\s*[\p{L}\p{N}]|\p{L}{5,}\.\s+\p{L}"#)
    static let menu = Text.pattern(#"^\W*(?:(?:table of )?contents\b|(?:in|on) this (?:article|page|section|guide)\b|(?:jump|skip) to\b|see also\b|read more\b|related\b)"#)
}
