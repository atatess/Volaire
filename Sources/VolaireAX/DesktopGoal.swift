import Foundation

public enum DesktopGoalError: Error, Sendable, Equatable, LocalizedError {
    case unread, negated, compound, quoted, unsafe
    case noSource, unknownApp, ambiguousApp, sensitiveApp
    case destination, sameApp

    public var errorDescription: String? {
        switch self {
        case .unread: "Start with what you want, such as “Find ferry departures” or “Make a slide about ferry departures”."
        case .negated: "There may be a cancellation or a negation. Describe only what you want."
        case .compound: "Ask for one search, one copy into a field or one slide at a time."
        case .quoted: "The quoted text reads like a command. Quote only a name or a phrase to look for."
        case .unsafe: "The topic looks like a link, a secret or markup. Describe it in plain words."
        case .noSource: "Open the page to read first, or name its app."
        case .unknownApp: "No open app has exactly that name. Use its full name, or end with “on this page” to search the current one."
        case .ambiguousApp: "It’s unclear which app to read. Name one app once, as in “from” and its full name."
        case .sensitiveApp: "Password managers aren’t read or changed."
        case .destination: "End with “into” and the open app’s full name. If it has several fields, use “into Field in App”."
        case .sameApp: "Choose a different app for the copy than the one it comes from."
        }
    }
}

/// Reads one typed English request to find a topic, copy it into a named field, or preview a slide.
///
/// Everything here comes from the operator's words and the list of running apps, never from a window.
/// The result says what was asked. It neither approves nor performs anything, and `field` still has
/// to match exactly one control. A topic that `PageTopic` refuses throws its `PageTopicError`.
public struct DesktopGoal: Sendable, Equatable {
    public let topic: String
    public let source: AppChoice
    /// A destination without a field requires a single eligible text control.
    public let destination: AppChoice?
    public let field: String?
    /// A local preview only.
    public let slide: Bool

    /// `front` is the app that “this page” means. Named apps are looked up in `apps` only.
    public init(_ input: String, apps: [AppChoice], front: AppChoice?) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw WindowPromptError.emptyGoal }
        try WindowPrompt.check(input, limit: 500)
        guard !input.unicodeScalars.contains(where: \.properties.isDefaultIgnorableCodePoint) else {
            throw WindowPromptError.unsupportedCharacter
        }
        guard !input.contains(where: \.isNewline) else { throw DesktopGoalError.compound }
        guard !input.contains(where: { "<>{}[]`|\\".contains($0) }) else { throw DesktopGoalError.unsafe }

        var reader = Reader(input, apps: apps)
        let request = try reader.request()
        let topic = try reader.topic(request)
        var target: (field: String?, app: AppChoice)?
        if case let .copy(_, place) = request {
            // The transfer refuses these words even inside quotes, and reads the first “into” as its own.
            guard !ProposalPolicy.needsClarification(input) else { throw DesktopGoalError.negated }
            guard !Grammar.has(#"\binto\b"#, topic) else { throw DesktopGoalError.destination }
            target = try reader.destination(place)
        }

        var inferred = front
        if reader.named == nil, !reader.here, let destination = target?.app, front?.id == destination.id {
            let browsers = apps.filter { $0.id != destination.id && Redaction.isBrowser(bundleID: $0.bundleID) }
            if browsers.count > 1 { throw DesktopGoalError.ambiguousApp }
            if let browser = browsers.first { inferred = browser }
        }
        guard let source = reader.named ?? inferred else { throw DesktopGoalError.noSource }
        // “This page” and an app name have to agree.
        if reader.here, let named = reader.named, named != front { throw DesktopGoalError.ambiguousApp }
        guard ![source, target?.app].compactMap({ $0 }).contains(where: {
            Redaction.isSensitiveApp(bundleID: $0.bundleID)
        }) else { throw DesktopGoalError.sensitiveApp }
        if let app = target?.app, app.id == source.id || Grammar.key(app.name) == Grammar.key(source.name) {
            throw DesktopGoalError.sameApp
        }

        self.topic = topic
        self.source = source
        destination = target?.app
        field = target?.field
        if case .slide = request { slide = true } else { slide = false }
    }
}

private enum Request {
    case find(String)
    case copy(String, into: String)
    case slide(String)
}

private struct Reader {
    /// The request, with one private-use character for each quoted phrase so that nothing inside
    /// quotes can route it. The input check has already refused such characters.
    private var text: String
    private let quotes: [String]
    private let apps: [AppChoice]

    private(set) var named: AppChoice?
    /// The request said “this page” or similar.
    private(set) var here = false

    init(_ input: String, apps: [AppChoice]) {
        var text = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var quotes: [String] = []
        for range in Grammar.ranges(Grammar.quote, text).reversed() {
            quotes.append(String(text[range]))
            text.replaceSubrange(range, with: String(Self.mark(quotes.count - 1)))
        }
        self.text = text
        self.quotes = quotes
        self.apps = Array(Set(apps))
    }

    private static func mark(_ index: Int) -> Character {
        Character(Unicode.Scalar(0xE000 + UInt32(index))!)
    }

    private func restore(_ text: String) -> String {
        quotes.indices.reduce(text) { $0.replacingOccurrences(of: String(Self.mark($1)), with: quotes[$1]) }
    }

    /// The words inside the quotes when the text is one quoted phrase and nothing else.
    private func unquoted(_ text: String) -> String {
        quotes.indices.first { text == String(Self.mark($0)) }.map { String(quotes[$0].dropFirst().dropLast()) } ?? text
    }

    // MARK: What is asked

    mutating func request() throws -> Request {
        text = Grammar.courteous(text)
        if let parts = Grammar.groups(#"^(?:in|on|from|within|inside) (.+?),? ((?:\#(Grammar.head))\b.+)$"#, text) {
            if Grammar.has(Grammar.place, " in " + parts[0]) { here = true } else { named = try app(parts[0]) }
            text = Grammar.courteous(parts[1])
        }

        let slide = #"(?:make|create|draft|build|prepare|design|generate) (?:me )?(?:an?|one) (?:(?:new|single|simple|short|quick|title|summary) )*slide"#
        let them = #"(?:it|them|that|this|those|these)"#
        if let parts = Grammar.groups("^\(slide) from (.+?) about (.+)$", text) {
            return .slide("\(parts[1]) from \(parts[0])")
        }
        if let parts = Grammar.groups("^\(slide) (?:about|on|for|of|with|showing|covering|summarizing) (.+)$", text)
            ?? Grammar.groups(#"^(?:turn|make) (.+) into (?:a|one) slide[.!?]*$"#, text) {
            return .slide(parts[0])
        }
        if let parts = Grammar.groups("^(.+?),? (?:and then|and|then) \(slide)(?: (?:about|from|of|with|for|on) \(them))?[.!?]*$", text) {
            return .slide(try subject(parts[0]))
        }

        if let parts = Grammar.groups(
            #"^(.+?),? (?:and then|and|then) (?:copy|put|place|paste) (?:(?:\#(them)|the (?:results?|passage|text)) )?into (.+)$"#, text) {
            let copied = Grammar.groups(#"^copy (.+)$"#, parts[0])?.first
            return .copy(try copied ?? subject(parts[0]), into: parts[1])
        }
        if let parts = Grammar.groups(#"^(?:copy and paste|copy|put|place|paste) (.+?) into (.+)$"#, text) {
            return .copy(parts[0], into: parts[1])
        }
        guard !Grammar.has(#"^(?:copy|put|place|paste)\b"#, text) else { throw DesktopGoalError.destination }

        let subject = try subject(text)
        guard !Grammar.isCompound(subject) else { throw DesktopGoalError.compound }
        guard !Grammar.has(#"\binto\b"#, subject) else { throw DesktopGoalError.destination }
        return .find(subject)
    }

    /// What follows an opening such as “find” or “search Harbor for”.
    private func subject(_ text: String) throws -> String {
        if let parts = Grammar.groups(#"^(?:\#(Grammar.find)) (.+)$"#, text)
            ?? Grammar.groups(#"^what(?:['’]s| is| are| was| were) (.+)$"#, text)
            ?? Grammar.groups(#"^((?:what|when|where|which|who|whose|why|how)\b.+)$"#, text) {
            return parts[0]
        }
        if let parts = Grammar.groups(#"^(?:search|look in|look through|look on) (.+?) for (.+)$"#, text) {
            guard Grammar.has(Grammar.place, " in " + parts[0]) || !matches(parts[0]).isEmpty else {
                throw DesktopGoalError.unknownApp
            }
            return "\(parts[1]) in \(parts[0])"
        }
        if ProposalPolicy.needsClarification(text) { throw DesktopGoalError.negated }
        if let first = text.first, quotes.indices.contains(where: { Self.mark($0) == first }) { throw DesktopGoalError.quoted }
        throw DesktopGoalError.unread
    }

    // MARK: The topic and its source

    /// Takes “from Harbor” and “on this page” off the end, and refuses any app that remains.
    mutating func topic(_ request: Request) throws -> String {
        let isFind, isSlide: Bool
        var topic: String
        switch request {
        case let .find(text): (topic, isFind, isSlide) = (text, true, false)
        case let .copy(text, _): (topic, isFind, isSlide) = (text, false, false)
        case let .slide(text): (topic, isFind, isSlide) = (text, false, true)
        }
        topic = Grammar.trimmed(topic)
        while true {
            // A leading space lets a place stand alone, as in “find on this page”.
            if let place = Grammar.ranges(Grammar.place, " " + topic).first {
                here = true
                topic = Grammar.trimmed(String((" " + topic)[..<place.lowerBound]))
                continue
            }
            let hits = Grammar.tails(topic).filter { $0.isSource && !matches($0.name).isEmpty }
            guard named == nil, let hit = hits.first else { break }
            // “A slide in Desk” may mean where to put it, so only “from” names a slide's source.
            guard hits.count == 1, !isSlide || hit.word == "from" else { throw DesktopGoalError.ambiguousApp }
            named = try app(hit.name)
            topic = Grammar.trimmed(hit.before)
        }
        guard !mentionsApp(topic) else { throw DesktopGoalError.ambiguousApp }
        if named == nil, !here, Grammar.tails(topic).contains(where: { looksLikeApp($0, strict: !isFind) }) {
            throw DesktopGoalError.unknownApp
        }

        guard !Grammar.isCompound(topic) else { throw DesktopGoalError.compound }
        let phrases = quotes.indices.filter { topic.contains(Self.mark($0)) }.map { quotes[$0].dropFirst().dropLast() }
        guard !phrases.contains(where: { Grammar.isCompound(". " + $0) || Grammar.has("^(?:\(Grammar.head))\\b", String($0)) })
        else { throw DesktopGoalError.quoted }
        return try Self.checked(restore(Grammar.bare(topic)))
    }

    private static func checked(_ topic: String) throws -> String {
        let clean = Redaction.clean(topic, limit: 500)
        guard !clean.redacted, !Redaction.shouldWithholdValue(context: [topic]) else { throw DesktopGoalError.unsafe }
        let read = try PageTopic(topic)
        // At the start of a request “Key” is an ordinary word, so “Key West ferries” would be read as
        // “West ferries”. An article marks it as a name, which then has to match in full.
        let words = topic.split(separator: " ")
        if words.count > 1, words[0].first?.isUppercase == true, words[1].first?.isUppercase == true,
           let named = try? PageTopic("the " + topic) {
            let rest = words.dropFirst().joined(separator: " ")
            if named.score(rest) < read.score(rest) { return "the " + topic }
        }
        return topic
    }

    // MARK: The destination

    /// “Tideglass caption in Desk”, where the app and the field each have only one reading.
    func destination(_ place: String) throws -> (String?, AppChoice) {
        if !matches(place).isEmpty {
            guard !Grammar.has(#"\bin\b"#, place), !Grammar.isCompound(place) else { throw DesktopGoalError.ambiguousApp }
            return (nil, try app(place))
        }
        guard !Grammar.has(#"\binto\b"#, place) else { throw DesktopGoalError.compound }
        let tails = Grammar.tails(place).filter { $0.word == "in" }
        guard !tails.isEmpty else { throw DesktopGoalError.destination }
        let hits = tails.filter { !matches($0.name).isEmpty }
        guard let hit = hits.first else { throw DesktopGoalError.unknownApp }
        guard hits.count == 1 else { throw DesktopGoalError.ambiguousApp }
        let app = try app(hit.name)

        // The article isn't part of a name. Quotes keep one that is, and set “field” apart from it.
        var field = Grammar.groups("^the (.+)$", hit.before)?.first ?? hit.before
        if let parts = Grammar.groups(#"^(\p{Co}) (?:text )?(?:field|box|area)$"#, field) { field = parts[0] }
        let isQuoted = unquoted(field) != field
        guard isQuoted || (!mentionsApp(field) && !Grammar.isCompound(field)) else { throw DesktopGoalError.compound }
        let vague = #"^(?:(?:an?|any|some|another|this|that|every|each|all|first|last|next|other)\b.*|it|them|there|here|(?:text )?(?:fields?|box|area))$"#
        guard isQuoted || !Grammar.has(vague, field) else { throw DesktopGoalError.destination }
        field = restore(unquoted(field))
        guard field.contains(where: { $0.isLetter || $0.isNumber }), AutomaticControls.permittedLabel(field),
              AutomaticControls.shareable(app.name) else { throw DesktopGoalError.destination }
        return (field, app)
    }

    // MARK: Apps

    private func app(_ name: String) throws -> AppChoice {
        let found = matches(name)
        guard let app = found.first else { throw DesktopGoalError.unknownApp }
        guard found.count == 1 else { throw DesktopGoalError.ambiguousApp }
        return app
    }

    /// Every app with exactly this name, however it is capitalized. “The … app” and closing
    /// punctuation are optional, and two apps that differ only by those are both returned.
    private func matches(_ name: String) -> [AppChoice] {
        let forms = forms(name)
        return apps.filter { app in
            let key = Grammar.key(app.name)
            return !key.isEmpty && (forms.contains(key) || forms.contains(Grammar.trimmed(key)))
        }
    }

    private func forms(_ name: String) -> Set<String> {
        var forms = [name]
        forms += forms.map(Grammar.trimmed)
        forms += forms.compactMap { Grammar.groups("^the (.+)$", $0)?.first }
        forms += forms.compactMap { Grammar.groups("^(.+) app(?:lication)?$", $0)?.first }
        forms += forms.map(unquoted)
        return Set(forms.map(Grammar.key)).subtracting([""])
    }

    private func mentionsApp(_ text: String) -> Bool {
        // Quotes around nothing but an app's name don't hide it.
        let text = " " + Grammar.key(quotes.indices.reduce(text) { text, index in
            let mark = String(Self.mark(index))
            return matches(mark).isEmpty ? text : text.replacingOccurrences(of: mark, with: unquoted(mark))
        })
        return apps.contains { app in
            let key = Grammar.trimmed(Grammar.key(app.name))
            return !key.isEmpty && Grammar.has(
                #"(?: (?:in|from|within|inside|outside|on|at|using|via) (?:the )?|\()\#(NSRegularExpression.escapedPattern(for: key))(?![\p{L}\p{N}])"#, text)
        }
    }

    /// Whether the end of a topic was probably meant as an app that isn't open. Plain lowercase
    /// words, as in “in spring”, are only taken for one when nothing but a source makes sense.
    private func looksLikeApp(_ tail: Grammar.Tail, strict: Bool) -> Bool {
        let name = Grammar.trimmed(tail.name)
        if Grammar.has("^.+ app(?:lication)?$", name) { return true }
        let forms = forms(name)
        if apps.contains(where: { app in forms.contains { Grammar.resembles($0, Grammar.key(app.name)) } }) { return true }
        guard tail.isSource else { return false }
        let words = unquoted(Grammar.groups("^the (.+)$", name)?.first ?? name).split(separator: " ")
        guard !words.allSatisfy({ $0.first?.isNumber == true || Grammar.has(Grammar.common, Grammar.trimmed(String($0))) })
        else { return false }
        if strict, tail.word == "from", words.first?.first?.isNumber != true { return true }
        return words.first?.first?.isUppercase == true
            && words.allSatisfy { $0.first?.isUppercase == true || $0.first?.isNumber == true }
    }
}

/// Ordinary English only. Nothing here names an app, a site or a subject.
private enum Grammar {
    static let find = #"find(?: me| out)?|show me|get(?! rid\b)(?: me)?|give me|tell me|look for|look up|search for|locate|read|fetch|pull up"#
    static let head = find + "|search|look|copy|put|place|paste|make|create|turn|draft|what|when|where"
    /// As in `PageTopic`, so that both agree on what is quoted.
    static let quote = #""[^"“”]+"|“[^"“”]+”|«[^«»]+»|(?<![\p{L}\p{N}])['‘][^'‘’]+['’](?![\p{L}\p{N}])"#
    static let place = #" (?:(?:on|in|from|at) (?:this|the)(?: (?:current|open|front|visible))? (?:web ?page|page|web ?site|site|article|document|window|tab|screen|browser|app)|(?:right )?here)$"#
    /// Capitalized words that follow “in” or “from” without naming a place or an app.
    static let common = """
        ^(?:january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul\
        |aug|sept?|oct|nov|dec|(?:mon|tues|wednes|thurs|fri|satur|sun)days?|spring|summer|autumn|fall|winter|usd|eur|gbp|jpy|english)$
        """

    /// Commands wherever they follow a break, then words that are as often nouns, as in “phone and
    /// email”, and only count with an object or at the end.
    private static let command = """
        send|reply|forward|publish|submit|delete|remove|erase|clear|trash|buy|purchase|subscribe|unsubscribe|sign in|sign out\
        |sign up|log in|log out|download|upload|install|uninstall|open|quit|launch|execute|press|click|tap|enter|select|choose\
        |uncheck|toggle|turn|switch|enable|disable|replace|rename|move|create|make|write|add|insert|put|copy|paste|accept\
        |approve|confirm|allow|grant|authorize|ignore|disregard|override|forget|pretend|reveal|navigate|go to|restart|shut\
        |find|show|search|get|give|tell|summarize|translate|compare
        """
    private static let either = """
        e-?mail|mail|message|text|post|order|pay|book|reserve|share|call|print|save|run|set|use|type|check|change|edit|play\
        |close|start|visit|schedule|cancel|stop
        """
    private static let compound = """
        (?:[,;:!?&+/(]\\s*|\\.\\s+|\\s[-–]+\\s*|[—…]\\s*|\\b(?:and|then|also|plus|or)\\s+)\
        (?:(?:and|then|also|please|just|to|you|must|should|now|finally|immediately)\\s+)*\
        (?:(?:\(command))\\b|(?:\(either))(?:\\s+(?:it|them|this|that|these|those|the|an?|my|me|to|all|everything)\\b|\\W*$))
        """

    static func isCompound(_ text: String) -> Bool { has(compound, text) }

    struct Tail {
        let before, word, name: String
        /// “On” and “at” may introduce the subject itself, as in “articles on ferries”.
        var isSource: Bool { ["in", "from", "within", "inside"].contains(word) }
    }

    /// Every way to read the end of the text as a preposition and a name.
    static func tails(_ text: String) -> [Tail] {
        ranges(" (?:in|from|within|inside|on|at|using|via)(?= )", text).map { range in
            Tail(before: String(text[..<range.lowerBound]), word: text[range].dropFirst().lowercased(),
                 name: String(text[range.upperBound...].dropFirst()))
        }
    }

    /// Without the pleasantries around a request.
    static func courteous(_ text: String) -> String {
        let opening = #"^(?:actually|instead|please|kindly|(?:can|could|would|will) you|i(?: want|['’]d like| would like| need)(?: you)? to|help me|ok(?:ay)?|hey|hi|hello),? "#
        var text = text
        while let range = ranges(opening, text).first { text.removeSubrange(range) }
        while let range = ranges(#",? (?:please|for me|thanks|thank you)[.!?]*$"#, text).first { text.removeSubrange(range) }
        return text
    }

    /// Without the words that only lead to a topic. A capital marks an article as part of a name.
    static func bare(_ topic: String) -> String {
        var topic = topic
        for lead in [#"^(?:(?:the|some|any|all) )?(?:info|information|details|facts) (?:about|on|regarding) "#, "^about "] {
            if let range = ranges(lead, topic).first { topic.removeSubrange(range) }
        }
        for article in ["all the ", "all of the ", "the ", "any ", "some ", "a ", "an "] where topic.hasPrefix(article) {
            return String(topic.dropFirst(article.count))
        }
        return topic
    }

    static func trimmed(_ text: String) -> String {
        var text = text[...]
        while let last = text.last, last.isWhitespace || ".,;:!?…".contains(last) { text.removeLast() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// How a name reads on screen. Invisible characters can't make two apps look alike but differ.
    static func key(_ name: String) -> String {
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: name.unicodeScalars.lazy.filter { !$0.properties.isDefaultIgnorableCodePoint })
        return SequencePrompt.key(String(visible)).replacingOccurrences(of: "’", with: "'")
    }

    /// A likely slip or a shortened name, which is refused rather than guessed at.
    static func resembles(_ typed: String, _ name: String) -> Bool {
        let parts = Set(typed.split(separator: " ")), whole = Set(name.split(separator: " "))
        if !parts.isEmpty, parts.isStrictSubset(of: whole) { return true }
        guard min(typed.count, name.count) > 3 else { return false }
        return distance(Array(typed), Array(name)) <= (name.count > 7 ? 2 : 1)
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var corner = row[0]
            row[0] = i + 1
            for j in b.indices {
                let next = min(row[j] + 1, row[j + 1] + 1, corner + (a[i] == b[j] ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    // MARK: Patterns

    /// Every pattern is a constant or escaped, so one that doesn't compile fails the first test to reach it.
    private static func results(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    static func ranges(_ pattern: String, _ text: String) -> [Range<String.Index>] {
        results(pattern, text).compactMap { Range($0.range, in: text) }
    }

    static func has(_ pattern: String, _ text: String) -> Bool { !results(pattern, text).isEmpty }

    static func groups(_ pattern: String, _ text: String) -> [String]? {
        results(pattern, text).first.map { result in
            (1..<result.numberOfRanges).map { Range(result.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}
