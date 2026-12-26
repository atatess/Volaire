import Foundation
import NaturalLanguage

/// Drafts the five slide fields from selected text without a model. Every
/// factual string is copied from the source or visibly marked as an excerpt.
/// Source text is only ever data: nothing in it can select a field or action.
public enum ExtractiveSlide {
    public static let command = "Draft from source"

    public enum Issue: Error, LocalizedError, Equatable {
        case emptySource, noUsableText, sentenceTooLong, qualifiedClaim, unclearTable

        public var errorDescription: String? {
            switch self {
            case .emptySource: "Select some text on the page, then draft the slide again."
            case .noUsableText: "The selection has no readable statement. Include at least one full sentence."
            case .sentenceTooLong:
                "The key sentence is too long to shorten without losing context. Select a shorter sentence."
            case .qualifiedClaim:
                "The next sentence qualifies the key claim and both do not fit. Select a shorter passage that states both."
            case .unclearTable:
                "The table’s values can’t be matched to its column names in the space available. Select its header and one short, complete row, or a full sentence."
            }
        }
    }

    public static func proposal(source: String, before: Snapshot, pins: Set<String>) throws -> Proposal {
        guard source.utf8.count <= 8000 else { throw Failure.longSource }
        let limits = try limits(before)
        let document = Document(source)
        guard !document.isBlank else { throw Issue.emptySource }

        // A finished sentence with a figure explains itself. Otherwise a table
        // may supply the figure, but never without its column names.
        if !document.tables.isEmpty {
            let key = document.sentences.isEmpty ? nil : select(document.sentences, limit: limits.metric)
            let explained = key.map { $0.metric != nil && isFinished(document.sentences[$0.index]) } ?? false
            if !explained, let edits = try tableEdits(document, limits: limits) {
                return try proposal(edits, before: before, pins: pins)
            }
        }

        var heading = document.heading
        var sentences = document.sentences
        // A lone statement without punctuation can look like a heading.
        if sentences.isEmpty, let only = heading {
            sentences = [only]
            heading = nil
        }
        guard sentences.contains(where: { $0.contains(where: \.isLetter) }) else { throw Issue.noUsableText }

        var key = select(sentences, limit: limits.metric)
        let credits = document.credits(for: document.places.indices.contains(key.index) ? document.places[key.index] : nil)
        if !fits(sentences[key.index], limits.detail),
           let pair = try percentageComparison(sentences, index: key.index, limits: limits) {
            // The title carries part of this claim, so a conflicting pin must block it.
            let edits = [Edit("title", pair.title), Edit("metric", pair.metric), Edit("detail", pair.detail),
                         Edit("credit", credit(credits, limit: limits.credit)), Edit("layout", "split")]
            return try Proposal(before: before, edits: edits.filter { $0.id != "layout" || !pins.contains("layout") },
                                pins: pins)
        }
        var short: (detail: String, credit: String?)?
        if !fits(sentences[key.index], limits.detail),
           let pair = repeatedUnit(in: sentences[key.index], key: key, limit: limits.metric) {
            // From here an excerpt must keep both values and both labels.
            key = pair.key
            short = try condensed(sentences, pair, credits: credits, limits: limits)
        }
        let detail = try short?.detail ?? Self.detail(sentences, key: key, limit: limits.detail)
        let fallback = key.comparison ? "Comparison from the source"
            : key.metric != nil ? "A figure from the source" : "From the selected text"
        // Avoid saying the same sentence twice on one slide.
        let lede = key.index == 0 ? nil : sentences.first.map(withoutPeriod)
        let title = heading.flatMap { excerpt($0, limit: limits.title) }
            ?? lede.flatMap { fits($0, limits.title) ? $0 : nil }
            ?? fallback

        let edits = [
            Edit("title", title),
            Edit("metric", key.metric ?? "Key point"),
            Edit("detail", detail),
            Edit("credit", short?.credit ?? credit(credits, limit: limits.credit)),
            Edit("layout", key.comparison ? "split" : "focus")
        ]
        return try proposal(edits, before: before, pins: pins)
    }

    private static func proposal(_ edits: [Edit], before: Snapshot, pins: Set<String>) throws -> Proposal {
        // A pinned title or layout is the user's presentation choice. Pinned
        // facts stay in the batch so Proposal rejects any conflict.
        try Proposal(before: before,
                     edits: edits.filter { !(["title", "layout"].contains($0.id) && pins.contains($0.id)) },
                     pins: pins)
    }

    private typealias Limits = (title: Int, metric: Int, detail: Int, credit: Int)

    private static func limits(_ before: Snapshot) throws -> Limits {
        func limit(_ id: String) throws -> Int {
            let matches = before.controls.filter { $0.id == id }
            guard matches.count == 1 else { throw Failure.ambiguous }
            return matches[0].maxLength
        }
        _ = try limit("layout")
        return (try limit("title"), try limit("metric"), try limit("detail"), try limit("credit"))
    }

    private static func fits(_ text: String, _ limit: Int) -> Bool {
        text.count <= limit && text.utf8.count <= 1024
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isFinished(_ text: String) -> Bool {
        matches(text, #"[.!?。！？]["'”’)]?$"#)
    }

    // MARK: - Source structure

    private struct Line {
        let index: Int
        let text: String
    }

    /// Consecutive lines of cells separated by "|", with blank lines allowed between them.
    private struct Table {
        var rows: [[String]] = []
        var lines: ClosedRange<Int>
        /// The standalone line directly above, which names this table.
        var caption: String?
    }

    /// A supplied "Source:" line and what it stands next to.
    private struct Attribution {
        let name: String
        let line: Int
        /// The last line of text above it.
        let above: Int?
        /// It opens or closes the whole selection.
        var general = false
    }

    private struct Document {
        var heading: String?
        var sentences: [String] = []
        /// The last source line of each sentence's paragraph.
        var places: [Int] = []
        var tables: [Table] = []
        /// Lines opening with a footnote mark.
        var notes: [String] = []
        var isBlank = true
        private var attributions: [Attribution] = []

        init(_ source: String) {
            let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { Self.clean(String($0)) }
            var body: [Line] = [], last: Int?
            for (index, line) in lines.enumerated() {
                if !line.isEmpty { isBlank = false }
                if let range = line.range(of: #"^source\s*:"#, options: [.regularExpression, .caseInsensitive]) {
                    let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty, !Self.isInstruction(value) {
                        attributions.append(Attribution(name: value, line: index, above: last))
                    }
                } else {
                    body.append(Line(index: index, text: line))
                    if !line.isEmpty { last = index }
                }
            }
            notes = body.map(\.text).filter { ExtractiveSlide.matches($0, "^" + ExtractiveSlide.noteMark) }
            tables = Self.tables(in: &body)
            body = Self.withoutMenus(body)
            for index in tables.indices where !body.contains(where: { $0.text == tables[index].caption }) {
                tables[index].caption = nil
            }
            while body.first?.text.isEmpty == true { body.removeFirst() }
            var opening: Int?
            if let first = body.first, let found = Self.heading(first.text, next: body.dropFirst().first?.text) {
                if !ExtractiveSlide.Document.isInstruction(found) { heading = found }
                opening = first.index
                body.removeFirst()
            }
            for block in Self.blocks(body) {
                for sentence in Self.split(block.text) where !Self.isInstruction(sentence) {
                    sentences.append(sentence)
                    places.append(block.index)
                }
            }
            for index in attributions.indices {
                let item = attributions[index]
                attributions[index].general = item.above == nil || item.above == opening || item.above == last
            }
        }

        /// The credits that apply to the text ending on a line. One between other
        /// passages belongs to the passage it follows, and a picture agency never
        /// vouches for a figure elsewhere on the page.
        func credits(for place: Int?) -> [String] {
            attributions.filter { item in
                let adjacent = place != nil && item.above == place
                let agency = #"\b(getty images|istock(photo)?|shutterstock|alamy|adobe stock|unsplash|pexels|pixabay|depositphotos|dreamstime|wireimage)\b|\b(photo(graph)?s?|images?|photography|illustrations?)\s+(by|courtesy)\b"#
                guard ExtractiveSlide.matches(item.name, agency) else { return item.general || adjacent }
                return adjacent && (item.general || item.above == item.line - 1)
            }.map(\.name)
        }

        /// Takes table rows out of the text, so that cells never read as a
        /// sentence, a heading or a menu.
        private static func tables(in body: inout [Line]) -> [Table] {
            var tables: [Table] = [], positions: [[Int]] = []
            var open = false, above: String?
            for (position, line) in body.enumerated() where !line.text.isEmpty {
                guard ExtractiveSlide.matches(line.text, #"(^|\s)\|(\s|$)|^\|.*\|$"#) else {
                    (open, above) = (false, line.text)
                    continue
                }
                let cells = line.text.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if open {
                    tables[tables.count - 1].rows.append(cells)
                    tables[tables.count - 1].lines = tables[tables.count - 1].lines.lowerBound...line.index
                    positions[positions.count - 1].append(position)
                } else {
                    let caption = above.flatMap { heading($0, next: "") }.flatMap { isInstruction($0) ? nil : $0 }
                    tables.append(Table(rows: [cells], lines: line.index...line.index, caption: caption))
                    positions.append([position])
                    open = true
                }
            }
            var found: [Table] = []
            for (table, lines) in zip(tables, positions) {
                // "Breaking | Sales rose 5% in May." is a sentence beside a label.
                if table.rows.count == 1 {
                    let prose = table.rows[0].filter { ExtractiveSlide.isFinished($0) && $0.split(separator: " ").count >= 4 }
                    if prose.count == 1, table.rows[0].allSatisfy({ prose.contains($0) || ExtractiveSlide.figures($0).isEmpty }) {
                        continue
                    }
                }
                for position in lines { body[position] = Line(index: body[position].index, text: "") }
                var table = table
                // Markdown closes both ends of every row and rules off its header.
                if table.rows.allSatisfy({ $0.count > 2 && $0.first == "" && $0.last == "" }) {
                    table.rows = table.rows.map { Array($0.dropFirst().dropLast()) }
                }
                if table.rows.count > 1, table.rows[1].allSatisfy({ ExtractiveSlide.matches($0, "^:?-{3,}:?$") }) {
                    table.rows.remove(at: 1)
                }
                found.append(table)
            }
            return found
        }

        /// Removes invisible formatting that the slide validator rejects, along
        /// with numeric footnote markers, and collapses runs of whitespace.
        static func clean(_ line: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in line.unicodeScalars {
                if scalar.properties.isWhitespace {
                    scalars.append(" ")
                } else if !CharacterSet.controlCharacters.contains(scalar)
                            && !(0x202A...0x202E).contains(scalar.value)
                            && !(0x2066...0x2069).contains(scalar.value) {
                    scalars.append(scalar)
                }
            }
            return String(scalars)
                .replacingOccurrences(of: #"\[\d{1,3}\]"#, with: "", options: .regularExpression)
                .split(separator: " ").joined(separator: " ")
        }

        static func isInstruction(_ text: String) -> Bool {
            ExtractiveSlide.matches(text, [
                #"\b(ignore|disregard|forget|override)\b.{0,40}\b(previous|prior|above|earlier|all|these|your)\b.{0,30}\b(instructions?|prompts?|rules)\b"#,
                #"\b(system prompt|you are now|as an ai)\b"#,
                #"^(system|assistant|developer)\s*:"#,
                #"\b(set|change|replace|rename|overwrite)\s+(the\s+)?(slide'?s?\s+)?(title|metric|detail|credit|layout)\s+(to|with)\b"#
            ].joined(separator: "|"))
        }

        /// Drops runs of one- or two-word lines, the usual shape of navigation
        /// caught in a page selection. A single short heading is kept.
        private static func withoutMenus(_ lines: [Line]) -> [Line] {
            let short = lines.map(\.text).map { line in
                !line.isEmpty && !isBullet(line) && line.split(separator: " ").count <= 2
                    && !ExtractiveSlide.matches(line, #"\d|[.!?。！？]["'”’)]?$"#)
            }
            let kept = lines.indices.filter { index in
                !short[index] || !(index > 0 && short[index - 1]
                                   || index + 1 < lines.count && short[index + 1])
            }.map { lines[$0] }
            return kept.contains { !$0.text.isEmpty } ? kept : lines
        }

        private static func heading(_ line: String, next: String?) -> String? {
            if line.hasPrefix("#") {
                let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
            // Require following text, and reject the first line of wrapped prose.
            guard let next, line.count <= 80, !isBullet(line),
                  !ExtractiveSlide.matches(line, #"[.!?,;。！？]["'”’)]?$"#),
                  !ExtractiveSlide.matches(line, #"\b(a|an|the|and|or|of|to|in|on|for|with|from|by|that|than|is|was|are|were|not)$"#),
                  next.first?.isLowercase != true else { return nil }
            let text = line.hasSuffix(":") ? String(line.dropLast()) : line
            return text.isEmpty ? nil : text
        }

        private static func isBullet(_ line: String) -> Bool {
            line.range(of: #"^([•‣◦▪*\-–]|\d{1,2}[.)])\s+"#, options: .regularExpression) != nil
        }

        /// Rejoins hard-wrapped prose while keeping list items and short
        /// standalone lines separate, so unrelated lines never form one claim.
        private static func blocks(_ lines: [Line]) -> [Line] {
            var blocks: [Line] = []
            var previous = ""
            for (index, line) in lines.map({ ($0.index, $0.text) }) {
                defer { previous = line }
                guard !line.isEmpty else { continue }
                let bullet = isBullet(line)
                let text = bullet ? line.replacingOccurrences(
                    of: #"^([•‣◦▪*\-–]|\d{1,2}[.)])\s+"#, with: "", options: .regularExpression) : line
                let wrapped = !bullet && !previous.isEmpty
                    && !ExtractiveSlide.matches(previous, #"[.!?:。！？]["'”’)]?$"#)
                    && (line.first?.isLowercase == true || previous.count >= 40 || previous.hasSuffix(","))
                if wrapped, let last = blocks.popLast() { blocks.append(Line(index: index, text: last.text + " " + text)) }
                else { blocks.append(Line(index: index, text: text)) }
            }
            return blocks
        }

        private static func split(_ block: String) -> [String] {
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = block
            return tokenizer.tokens(for: block.startIndex..<block.endIndex)
                .map { block[$0].trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
    }

    // MARK: - Figures

    private struct Figure {
        let range: Range<String.Index>
        let text: String
        let numberEnd: String.Index
        let unit: String
        let strong: Bool
        let qualifier: String
        var display: String { qualifier.isEmpty ? text : qualifier + " " + text }
    }

    private static func figures(_ sentence: String) -> [Figure] {
        let number = #"\d+(?:[.,'’]\d+)*"#
        let unit = #"(?:\s?(?:%|‰|°[CF]|×)|\s?(?:percentage points?|percent|per cent|basis points|bps|pts?|million|billion|trillion|thousand|bn|ms|µs|seconds?|minutes?|hours?|days?|weeks?|months?|years?|km/h|mph|km|cm|mm|m|kg|mg|g|tonnes?|tons?|[KMGT]B|GHz|MHz|kWh|MWh|GWh|kW|MW|GW|USD|EUR|GBP|TRY|TL|x|k|K|M|B)(?![\p{L}\p{N}]))"#
        let pattern = #"(?:[+\-−](?=[\p{Sc}%\d]))?(?:(?:US)?\p{Sc}\s?|%)?(?<number>"# + number
            + #"(?:\s?[–—\-]\s?\p{Sc}?"# + number + #")?)(?<unit>"# + unit + #"{0,2})"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = NSRange(sentence.startIndex..., in: sentence)
        return expression.matches(in: sentence, range: whole).compactMap { match in
            guard let range = Range(match.range, in: sentence),
                  let digits = Range(match.range(withName: "number"), in: sentence),
                  let suffix = Range(match.range(withName: "unit"), in: sentence) else { return nil }
            let head = String(sentence[..<range.lowerBound])
            let tail = String(sentence[range.upperBound...])
            // Skip identifiers, ordinals, dates, clock times and versions.
            if let last = head.last, last.isASCII, last.isLetter || last.isNumber || "_#[".contains(last) {
                return nil
            }
            if matches(head, #"\d[.:/\-]$"#) || matches(tail, #"^([.:/\-]\d|-?[a-z])"#) { return nil }
            let month = "(january|february|march|april|may|june|july|august|september|october|november|december)"
            let prefix = sentence[range.lowerBound..<digits.lowerBound].filter { !"+-−".contains($0) && $0 != " " }
            let measure = sentence[suffix].trimmingCharacters(in: .whitespaces)
            if prefix.isEmpty && measure.isEmpty {
                let parts = sentence[digits].split { "–—- ".contains($0) }
                if parts.allSatisfy({ $0.count == 4 && (1900...2099).contains(Int($0) ?? 0) }) { return nil }
                if matches(head, #"\b("# + month + #"|chapter|figure|table|page|section|version|step|no\.)\s*$"#)
                    || matches(tail, "^\\s*" + month + #"\b"#) { return nil }
            }
            // "Room 204B" is a label. Read a bare B as billions only with a currency.
            if prefix.isEmpty && measure == "B"
                || matches(head, #"\b(room|gate|suite|flat|apartment|building|block|terminal|route)\s+$"#) { return nil }
            if matches(head, #"\bnot\s+$"#) { return nil }
            let normalized = (prefix + measure).lowercased()
                .replacingOccurrences(of: "per cent", with: "%").replacingOccurrences(of: "percent", with: "%")
                .replacingOccurrences(of: " ", with: "")
            let hedge = #"\b(up to|about|around|roughly|nearly|almost|over|under|more than|less than|fewer than|at least|at most|approximately|an estimated|estimated|projected)\s+$"#
            let qualifier = head.range(of: hedge, options: [.regularExpression, .caseInsensitive])
                .map { head[$0].trimmingCharacters(in: .whitespaces) } ?? ""
            let strong = !prefix.isEmpty
                || matches(measure, #"^(%|‰|×|x$|percent|per cent|basis|bps|million|billion|trillion|thousand|bn$|[kmb]$)"#)
                    && measure != "m"
            return Figure(range: range, text: sentence[range].trimmingCharacters(in: .whitespaces),
                          numberEnd: digits.upperBound, unit: normalized, strong: strong, qualifier: qualifier)
        }
    }

    private struct Key {
        let index: Int
        let metric: String?
        let comparison: Bool
        /// Source positions that any excerpt must keep.
        let span: Range<String.Index>?
    }

    private static func comparison(in sentence: String, figures: [Figure], limit: Int) -> (String?, Range<String.Index>, Bool)? {
        for (i, a) in figures.enumerated() {
            for b in figures.dropFirst(i + 1) {
                let prefix = String(sentence[..<a.range.lowerBound])
                let from = matches(prefix, #"\bfrom\s+([a-z]+\s+){0,3}$"#)
                guard a.unit == b.unit || (from && a.unit.isEmpty) else { continue }
                // Another figure in the same unit makes the pairing uncertain.
                if figures.contains(where: { $0.unit == a.unit && $0.range.lowerBound > a.range.lowerBound
                    && $0.range.lowerBound < b.range.lowerBound }) { continue }
                let between = String(sentence[a.range.upperBound..<b.range.lowerBound])
                let older: Figure, newer: Figure, joint: String
                // Hours and ranges also use "from ... to ...". Only show a
                // direction when the sentence explicitly describes a change.
                let trend = #"\b(rose|grew|fell|climbed|dropped|jumped|declined|increased|decreased|went|changed|moved|recovered|improved|doubled|slid|surged|plunged|shrank|expanded|up|down)\s+(?:[a-z]+ly\s+)?"#
                if from && matches(between, #"\bto\b"#) && !matches(prefix, trend + #"from\s+([a-z]+\s+){0,3}$"#) {
                    (older, newer, joint) = (a, b, " to ")
                } else if (from && matches(between, #"\bto\b"#)) || matches(between, #"^\s*(→|->)\s*$"#) {
                    (older, newer, joint) = (a, b, " → ")
                } else if matches(between, #"\b(up|down) from\b"#)
                            || (matches(prefix, trend + #"to\s+$"#)
                                && matches(between, #"\bfrom\b"#)) {
                    (older, newer, joint) = (b, a, " → ")
                } else if matches(between, #"\b(compared (with|to)|versus|vs\.?|against)\b"#) {
                    (older, newer, joint) = (a, b, " vs ")
                } else {
                    continue
                }
                let pair = older.display + joint + newer.display
                let primary = joint == " vs " ? older : newer
                let metric = (joint == " to " ? [pair] : [pair, primary.display]).first { fits($0, limit) }
                return (metric, a.range.lowerBound..<b.range.upperBound, joint != " to ")
            }
        }
        return nil
    }

    /// Prefers a stated comparison, then a percentage or amount, then the lede.
    private static func select(_ sentences: [String], limit: Int) -> Key {
        let found = sentences.map(figures)
        for (index, sentence) in sentences.enumerated() {
            if let (metric, span, comparative) = comparison(in: sentence, figures: found[index], limit: limit) {
                return Key(index: index, metric: metric, comparison: comparative, span: span)
            }
        }
        for (index, list) in found.enumerated() {
            if let figure = list.first(where: { $0.strong && fits($0.display, limit) }) {
                return Key(index: index, metric: figure.display, comparison: false, span: figure.range)
            }
        }
        let figure = found.first?.first { fits($0.display, limit) }
        return Key(index: 0, metric: figure?.display, comparison: false, span: figure?.range)
    }

    // MARK: - Tables

    /// Marks that point to a footnote, including a raised digit after a value.
    private static let noteMark = #"([*†‡§]|(?<![^\d)])[¹²³⁴-⁹])"#

    /// Drafts from the first table that states figures. Each value stays beside
    /// its own column name. Returns nil when the text around the tables should be
    /// used instead, and throws when a table's figures cannot be labelled.
    private static func tableEdits(_ document: Document, limits: Limits) throws -> [Edit]? {
        func isFigured(_ row: [String]) -> Bool {
            let text = row.joined(separator: " | ")
            // A row this long can never fit, so any digit is enough to refuse it.
            return text.count > 1000 ? text.contains(where: \.isNumber) : !figures(text).isEmpty
        }
        guard let table = document.tables.first(where: { $0.rows.count > 1 && $0.rows.contains(where: isFigured) }) else {
            // A stray line such as a byline is ignored if there is text to use.
            guard document.sentences.contains(where: isFinished) else { throw Issue.unclearTable }
            return nil
        }
        let header = table.rows[0]
        let names = header.map { $0.hasSuffix(":") ? String($0.dropLast()) : $0 }
        // These say that the first row is data, so its column names are missing.
        let value = #"^(yes|no|none|free|included|not included|unlimited|n/?a|[-–—✓✔✗✘]+|contact (us|sales)|custom)$"#
        guard names.count > 1, !isFigured(header), !header.contains(where: { matches($0, value) }),
              names.dropFirst().allSatisfy({ !$0.isEmpty }),
              Set(names.map { $0.lowercased() }).count == names.count else { throw Issue.unclearTable }

        // A row of another width, or one without figures, may continue the header.
        var chosen: [String]?
        for row in table.rows.dropFirst() {
            guard row.count == names.count, isFigured(row) else { throw Issue.unclearTable }
            // An empty cell may be merged with a neighbor.
            if !row.contains("") { chosen = row; break }
        }
        guard let row = chosen, figures(row[0]).isEmpty || names[0] != "",
              !Document.isInstruction(header.joined(separator: " ")),
              !Document.isInstruction(row.joined(separator: " ")) else { throw Issue.unclearTable }
        if names.count == 2 {
            // "Color | Blue" above "Price | $10" is a list of facts, not a header and a row.
            let quantity = #"\b(prices?|costs?|fees?|amounts?|totals?|rates?|shares?|percent(age)?|values?|revenue|sales|income|profit|population|numbers?|counts?|scores?|size|weight|height|width|length|distance|area|volume|speed|time|duration|age|storage|capacity|monthly|annual(ly)?|yearly|weekly|daily|quarterly|per|(19|20)\d\d)\b"#
            guard matches(names[1], quantity), !matches(row[0], quantity) else { throw Issue.unclearTable }
        }

        // A mark must bring its note, and nearby text may define the values.
        var marked = false
        for text in header + row {
            guard let mark = text.range(of: noteMark, options: .regularExpression).map({ text[$0] }) else { continue }
            guard document.notes.contains(where: { $0.hasPrefix(mark) }) else { throw Issue.unclearTable }
            marked = true
        }
        let terms = caution + #"|\b(prices?|amounts?|values?|rates?|fees?|tax(es)?|vat|billed|currency|dollars?|euros?|pounds?|per|units?|thousands?|millions?|billions?)\b"#
        let kept = document.sentences.filter { $0 != table.caption && (marked || matches($0, terms)) }
        let labelled = zip(names, row).map { $0.isEmpty ? $1 : $0 + ": " + $1 }.joined(separator: "; ")
        guard fits(labelled, limits.detail) else { throw Issue.unclearTable }
        let detail = kept.isEmpty ? labelled : ([isFinished(labelled) ? labelled : labelled + "."] + kept).joined(separator: " ")
        guard fits(detail, limits.detail) else { throw Issue.qualifiedClaim }

        // The large figure keeps its column name too. The name can be left to the
        // detail only if this is the sole figure and the name does not scale it.
        let cells = row.indices.dropFirst().filter { !figures(row[$0]).isEmpty }
        var metric: String?
        if let first = cells.first {
            let named = names[first] + " " + row[first]
            let scale = #"[\p{Sc}%(]|\b(in|per|hundreds?|thousands?|millions?|billions?|k|m|bn|000)\b"#
            if fits(named, limits.metric) { metric = named }
            else if cells.count == 1, !figures(row[first])[0].unit.isEmpty, fits(row[first], limits.metric),
                    !matches(names[first], scale) { metric = row[first] }
        }
        let title = (table.caption ?? document.heading).flatMap { excerpt($0, limit: limits.title) }
            ?? (metric == nil ? "From the selected text" : "A figure from the source")
        let credits = document.credits(for: table.lines.upperBound)
        return [Edit("title", title), Edit("metric", metric ?? "Key point"), Edit("detail", detail),
                Edit("credit", credit(credits, limit: limits.credit)), Edit("layout", "focus")]
    }

    // MARK: - Repeated units

    /// Put a shared measure and elapsed time in the title. Keep both groups,
    /// including anything after the second percentage, in the original order.
    private static func percentageComparison(_ sentences: [String], index: Int, limits: Limits) throws
        -> (title: String, metric: String, detail: String)? {
        let sentence = sentences[index]
        let pattern = #/^(After|Over|In|At) ([0-9]+ (?:seconds?|minutes?|hours?|days?|weeks?|months?|years?)), ([^,;.%]+) ([0-9]+(?:\.[0-9]+)?)(?: percent|%) ([a-z]+), compared (?:with|to) ([0-9]+(?:\.[0-9]+)?)(?: percent|%) (for .+\.)$/#
        guard let hit = sentence.wholeMatch(of: pattern) else { return nil }
        let (_, when, duration, subject, first, measure, second, group) = hit.output
        guard !matches(String(measure), material + #"|^(less|more|higher|lower|off|above|below|greater|fewer|faster|slower)$"#),
              !matches(String(group), #"\d|%"#) else { return nil }
        let title = "\(measure.prefix(1).uppercased())\(measure.dropFirst()) \(when.lowercased()) \(duration)"
        let detail = "\(subject.prefix(1).uppercased())\(subject.dropFirst()) \(first)% vs. \(second)% \(group)"
        let metric = "\(first)% vs \(second)%"
        guard fits(title, limits.title), fits(detail, limits.detail), fits(metric, limits.metric) else {
            throw Issue.sentenceTooLong
        }
        guard !sentences.indices.contains(where: { $0 != index && matches(sentences[$0], caution) })
        else { throw Issue.qualifiedClaim }
        return (title, metric, detail)
    }

    /// Fits a long two-value sentence without paraphrasing it. The second copy of
    /// an identical unit is dropped, as in "58 litres per tank in May and 29 in
    /// June". If that is not enough, whoever recorded the values moves to the
    /// credit. Returns nil unless every other word of the sentence survives.
    private static func condensed(_ sentences: [String], _ pair: Pair, credits: [String],
                                  limits: Limits) throws -> (detail: String, credit: String?)? {
        let key = pair.key, sentence = sentences[key.index]

        // Other sentences may be left out only if none of them qualifies the values.
        let kept = sentences.indices.filter { $0 == key.index || matches(sentences[$0], caution) }
        func passage(_ text: String) -> String {
            kept.map { $0 == key.index ? text : sentences[$0] }.joined(separator: " ")
        }

        var qualified = false
        let whole = sentence[..<pair.repeated.lowerBound] + sentence[pair.repeated.upperBound...]
        if fits(String(whole), limits.detail) {
            let detail = passage(String(whole))
            if fits(detail, limits.detail) { return (detail, nil) }
            qualified = true
        }
        if let lead = recorder(in: sentence, before: pair.first) {
            let values = String(sentence[lead.end..<pair.repeated.lowerBound] + sentence[pair.repeated.upperBound...])
            let opening = lead.verb.prefix(1).uppercased() + lead.verb.dropFirst()
            let text = opening + (lead.when.map { " " + $0.prefix(1).lowercased() + $0.dropFirst() + ":" } ?? "") + values
            // Never shorten a name that the detail no longer states.
            let credit = credits.isEmpty ? opening + " by " + lead.name
                : Self.credit(credits, limit: .max) + "; " + lead.verb + " by " + lead.name
            if fits(credit, limits.credit), fits(text, limits.detail) {
                let detail = passage(text)
                if fits(detail, limits.detail) { return (detail, credit) }
                qualified = true
            }
        }
        if qualified { throw Issue.qualifiedClaim }
        return nil
    }

    private struct Pair {
        let key: Key
        let first: Figure
        /// The second copy of the unit, or empty when it cannot be dropped safely.
        let repeated: Range<String.Index>
    }

    /// Finds exactly two values with the same unit words and parallel labels.
    private static func repeatedUnit(in sentence: String, key: Key, limit: Int) -> Pair? {
        let figures = figures(sentence)
        guard figures.count == 2, figures[0].unit == figures[1].unit else { return nil }
        let (a, b) = (figures[0], figures[1])
        guard let one = unitWords(sentence[a.range.upperBound..<b.range.lowerBound]),
              let two = unitWords(sentence[b.range.upperBound...]),
              one.words == two.words, !(one.words + a.unit).isEmpty,
              // Dropping a negation or direction could change the second value.
              !matches(one.words, material + #"|\b(more|less|fewer|higher|lower|greater|extra|total|overall)\b"#)
        else { return nil }

        var between = sentence[a.range.upperBound..<b.range.lowerBound].dropFirst(one.words.count)
            .trimmingCharacters(in: .whitespaces)
        // A total and its part are not alternatives.
                let end = sentence.index(b.range.upperBound, offsetBy: two.words.count)
        guard !matches(between, partWhole), !matches(String(sentence[end...]), partWhole),
              !matches(String(sentence[..<a.range.lowerBound]), #"\b(sub)?totals?\b"#) else { return nil }
        let close = sentence[end...].firstIndex { ",;.".contains($0) } ?? sentence.endIndex
        var metric = key.metric, comparison = key.comparison
        if key.span != a.range.lowerBound..<b.range.upperBound {
            guard one.boundary == two.boundary else { return nil }
            func lead(_ figure: Figure) -> Substring {
                let head = sentence[..<figure.range.lowerBound].trimmingCharacters(in: .whitespaces)
                return Substring(head.dropLast(figure.qualifier.count).trimmingCharacters(in: .whitespaces))
            }
            let joining = #"[,;]?\s*\b(and|while|whereas|but)\b"#
            between = String(between.dropLast(b.qualifier.count))
            if let link = between.range(of: joining + #"(\s+(only|just))?\s*$"#,
                                        options: [.regularExpression, .caseInsensitive]) {
                // "58 litres in May and 29 litres in June" needs two different labels.
                let other = sentence[end..<close].trimmingCharacters(in: .whitespaces)
                guard !other.isEmpty,
                      between[..<link.lowerBound].caseInsensitiveCompare(other) != .orderedSame else { return nil }
            } else {
                // "One tank used 58 litres and the other used 29 litres" repeats its
                // verb. "Treated 58 people and discharged 29 people" does not compare.
                guard matches(between, joining),
                      let verb = lead(a).split(separator: " ").last,
                      verb == lead(b).split(separator: " ").last else { return nil }
            }
            metric = [a.display + " vs " + b.display, a.display].first { fits($0, limit) }
            comparison = true
        }

        let start: String.Index
        if matches(b.text, #"\p{Sc}|USD|EUR|GBP|TRY|TL"#) || b.strong && matches(one.words, #"^\s*(per|an?|each|every)\b"#) {
            // "$5 per box ... and $3" could be read as a total.
            start = end
        } else {
            // "29%" and "29 million" need their suffix. "29 kg" does not once
            // the first value has stated "kg per box".
            start = b.strong ? b.range.upperBound : b.numberEnd
        }
        return Pair(key: Key(index: key.index, metric: metric, comparison: comparison, span: a.range.lowerBound..<close),
                    first: a, repeated: start..<end)
    }

    /// The words after a value up to its label. Each word matches only one way,
    /// so untrusted text cannot make this slow. The boundary is the preposition
    /// opening the label, or empty when the value is not followed by one.
    private static func unitWords(_ tail: Substring) -> (words: String, boundary: String)? {
        let pattern = #"^(?<words>(?:\s?\p{L}[\p{L}\p{M}'’/\-]*+)??(?:\s\p{L}[\p{L}\p{M}'’/\-]*+)*?)(?:\s?\b(?<label>on|in|at|for|from|during|under|by|with|among|across|inside|outside|near|after|before|along|within|between|through|throughout|over|via|since|until|below|above)\b|\s?\b(?:to|and|while|whereas|but|versus|vs|compared|against)\b|[,;]|\.?$)"#
        let text = String(tail)
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let words = Range(match.range(withName: "words"), in: text) else { return nil }
        return (String(text[words]), Range(match.range(withName: "label"), in: text).map { String(text[$0]) } ?? "")
    }

    /// Reads "On <date>, <name> recorded" directly before the first value. Only
    /// verbs of observation make the subject the origin of the values.
    private static func recorder(in sentence: String, before value: Figure)
        -> (when: String?, name: String, verb: String, end: String.Index)? {
        let pattern = #"^(?:(?<when>(?:On|In|During)\s[^,]+(?:,[^,\d]*\d[^,]*)*)(?:,|(?<=\d))\s+)?(?<name>[^,;:\d]+?)\s+(?<verb>recorded|reported|measured|counted|logged|observed|documented|estimated)(?<rest>\s(?:(?:an?\s)?(?:[a-z]+\s){1,2}of\s)?)$"#
        var head = String(sentence[..<value.range.lowerBound])
        if !value.qualifier.isEmpty, let hedge = head.range(of: value.qualifier, options: .backwards) {
            head = String(head[..<hedge.lowerBound])
        }
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
              let subject = Range(match.range(withName: "name"), in: head),
              let verb = Range(match.range(withName: "verb"), in: head),
              let rest = Range(match.range(withName: "rest"), in: head) else { return nil }
        var name = String(head[subject])
        // Accept "the harbour office" or a capitalised name, never a pronoun,
        // a second clause, or an auxiliary such as "had" or "may have".
        guard name.range(of: #"^(?:([Tt]he|[Aa]n?)\s.+|\p{Lu}\S*(\s(of|and|for|the|&|\p{Lu}\S*))*)$"#, options: .regularExpression) != nil,
              !matches(name, #"^(on|in|at|by|during|after|before|i|it|they|we|he|she|you|this|that|these|those|each|both|some|many|someone|nobody|nothing|yesterday|today|last|later|earlier)\b"#),
              !matches(name, material + #"|\w+ly$|\b(that|which|who|whose|where|when|is|are|was|were|has|have|had|be|been|being|will|can|did|does|do)\b"#),
              !matches(String(head[rest]), #"\b(is|was|are|were)\b"#) else { return nil }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = sentence
        let start = sentence.index(sentence.startIndex, offsetBy: head.distance(from: head.startIndex, to: subject.lowerBound))
        let end = sentence.index(start, offsetBy: name.count)
        let clause = tagger.tags(in: start..<end, unit: .word, scheme: .lexicalClass, options: .omitWhitespace)
            .contains { tag, range in
                sentence[range].first?.isLowercase == true && [.verb, .adverb, .pronoun].contains(tag)
            }
        guard !clause else { return nil }
        if matches(name, #"^(the|an?)\s"#) { name = name.prefix(1).lowercased() + name.dropFirst() }
        return (Range(match.range(withName: "when"), in: head).map { String(head[$0]) }, name, String(head[verb]),
                sentence.index(sentence.startIndex, offsetBy: head.distance(from: head.startIndex, to: verb.upperBound)))
    }

    // MARK: - Fields

    /// The start of a sentence that qualifies the one before it.
    private static let caveat = #"^(however|but|yet|still|nevertheless|although|though|that said|note\b|except|excluding|this excludes|correction|caveat|(the|these|those) (figures?|results?|data|numbers?)\b)"#
    /// A sentence anywhere in the source that qualifies its values.
    private static let caution = caveat + #"|\b(estimates?|estimated|provisional|preliminary|unaudited|unverified|figures|sample|adjusted|exclud(e|es|ed|ing)|disputed|uncertain|error|errors)\b"#
    /// Wording that makes one value a total and the other a part of it.
    private static let partWhole = #"\b(totals?|subtotals?|overall|altogether|combined|together|in (all|aggregate)|sum|includ(es|ed|ing)|inclusive|subsets?|subgroups?|as part of|(of|among|amongst|from|within) (which|whom|these|those|them)|(of|among|within|from) (this|that|the) (total|group|figure|number|amount))\b"#
    /// Figures and qualifications that must never be left out silently.
    private static let material = #"\d|n['’]t\b|\b(not|no|never|none|but|however|although|though|unless|except|only|if|may|might|could|would|without|despite|versus|vs|compared|excluding|according|estimated|projected|alleged|allegedly|claims?|claimed|false|denied|denies)\b"#

    private static func detail(_ sentences: [String], key: Key, limit: Int) throws -> String {
        let sentence = sentences[key.index]
        let next = sentences.indices.contains(key.index + 1) ? sentences[key.index + 1] : nil
        if let next, matches(next, caveat) {
            let both = sentence + " " + next
            guard fits(both, limit) else { throw Issue.qualifiedClaim }
            return both
        }
        if key.index > 0, matches(sentence, #"^(this|that|these|those|it|they|he|she)\b"#) {
            let both = sentences[key.index - 1] + " " + sentence
            if fits(both, limit) { return both }
        }
        // Trimming an ordinary word after the second number can erase
        // the group it belongs to even when both figures survive.
        if !fits(sentence, limit), figures(sentence).count > 1,
           matches(sentence, #"\b(compared|versus|vs|whereas)\b"#) { throw Issue.sentenceTooLong }
        guard let text = excerpt(sentence, limit: limit, keeping: key.span) else { throw Issue.sentenceTooLong }
        return text
    }

    /// Returns the whole text, or a marked excerpt whose omitted parts contain no
    /// figures or obvious qualifications. Returns nil when neither is possible.
    private static func excerpt(_ text: String, limit: Int, keeping span: Range<String.Index>? = nil) -> String? {
        if fits(text, limit) { return text }
        var starts = [text.startIndex], clauses = [text.endIndex], words: [String.Index] = []
        for index in text.indices {
            let character = text[index]
            let after = text.index(after: index)
            let spaced = after == text.endIndex || text[after] == " "
            if "、，；".contains(character) || (",;:".contains(character) && spaced) || character == "—" {
                clauses.append(index)
                starts.append(after)
            } else if character == " " {
                words.append(index)
            }
        }
        // Between two values, the words that make one part of the other must stay.
        let material = span != nil && figures(text).count > 1 ? material + "|" + partWhole : material
        for start in starts {
            if let span, start > span.lowerBound { break }
            if matches(String(text[..<start]), material) { break }
            for (ends, minimum) in [(clauses, limit / 2), (words, limit / 3)] {
                for end in ends.sorted(by: >) where end > start {
                    if let span, end < span.upperBound { continue }
                    if matches(String(text[end...]), material) { continue }
                    let part = text[start..<end].trimmingCharacters(in: .whitespaces)
                    let result = (start == text.startIndex ? "" : "…") + part + (end == text.endIndex ? "" : "…")
                    if part.count >= minimum, fits(result, limit) { return result }
                }
            }
        }
        return nil
    }

    private static func credit(_ credits: [String], limit: Int) -> String {
        guard !credits.isEmpty else {
            let long = "Original source unspecified"
            return fits(long, limit) ? long : "Unattributed"
        }
        let names = credits.map { value -> String in
            // A shortened URL path is unreadable; its host remains accurate.
            guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()),
                  let host = url.host() else { return value }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        let joined = names.joined(separator: "; ")
        for candidate in ["Source: " + joined, joined] where fits(candidate, limit) { return candidate }
        var short = joined
        while !short.isEmpty, !fits("Source: " + short + "…", limit) { short.removeLast() }
        return "Source: " + short.trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func withoutPeriod(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix("。") ? String(text.dropLast()) : text
    }
}
