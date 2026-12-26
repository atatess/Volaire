import Foundation

/// Reads one typed English request to press a visible control, then optionally to find a topic
/// on the same surface: “Click Show details in Canvas, then find museum admission”.
///
/// Everything here comes from the operator's words and the list of running apps, never from a
/// screen. The label is limited to a closed list of wording that only reveals information. The
/// result says what was asked. It neither approves nor performs anything, and `label` still has
/// to match exactly one control.
public struct VisualRequest: Sendable, Equatable {
    public enum Problem: Error, Sendable, Equatable, LocalizedError {
        case unread, negated, compound, unsafe, unsupportedLabel, consequential
        case noSource, unknownApp, ambiguousApp, sensitiveApp, otherApp

        public var errorDescription: String? {
            switch self {
            case .unread: "Use “Click” or “Press”, the control’s name, then its app, such as “Click Show details in Canvas”."
            case .negated: "There may be a cancellation or a negation. Describe only what you want."
            case .compound: "Ask for one press. You can add only “then find” and one topic."
            case .unsafe: "The request looks like it holds a link, a secret or markup. Use the control’s name in plain words."
            case .unsupportedLabel: "Only controls that reveal information can be pressed this way, such as “Show details”, “View schedule” or “More information”."
            case .consequential: "This control’s name suggests a sensitive or lasting effect. Use it directly in the app."
            case .noSource: "Open the window to use first, or name its app."
            case .unknownApp: "No open app has exactly that name. Use its full name."
            case .ambiguousApp: "More than one open app could match. Name one app by its full name, or close the other."
            case .sensitiveApp: "Password managers aren’t read or changed."
            case .otherApp: "The topic is looked up where the control was pressed. Don’t name a different app for it."
            }
        }
    }

    public let source: AppChoice
    /// The control's whole name as typed, without quotes. Its capitals may differ from the screen's.
    public let label: String
    /// Read-only evidence to look for on the same surface after the one press.
    public let topic: String?

    /// `nil` when the request doesn't ask for a press, so `DesktopGoal` should read it instead.
    /// `front` is the app to use when none is named, and has to be in `apps`. An unusable topic
    /// throws a `PageTopicError` or a `DesktopGoalError`.
    public static func parse(_ input: String, apps: [AppChoice], front: AppChoice?) throws -> VisualRequest? {
        var text = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let range = range(of: opening, in: text) { text.removeSubrange(range) }

        // `DesktopGoal` accepts no request that starts in any of these ways.
        guard !has(#"^(?:i )?(?:do not|don['’]?t|never|not|avoid|stop|cancel)\b.*\b(?:click|press)"#, text) else {
            throw Problem.negated
        }
        guard has(#"^(?:(?:double|triple|right|left|middle|long|force)[- ]?)?(?:click|press)\b|^tap\b|^(?:in|on) [^,]+, (?:click|press)\b"#, text)
        else { return nil }

        try WindowPrompt.check(input, limit: 500)
        guard !input.unicodeScalars.contains(where: \.properties.isDefaultIgnorableCodePoint) else {
            throw WindowPromptError.unsupportedCharacter
        }
        guard !input.contains(where: { "<>{}[]`|\\".contains($0) }) else { throw Problem.unsafe }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline) else {
            throw Problem.compound
        }
        guard let verb = range(of: #"^(?:click|press)(?: on)?(?: the)? (?=.)"#, in: text) else { throw Problem.unread }

        let whole = text[verb.upperBound...]
        var body = whole
        while let end = body.range(of: #"(?:,? (?:please|for me|thanks|thank you))?[.!?]*$"#, options: [.regularExpression, .caseInsensitive]),
              !end.isEmpty { body = body[..<end.lowerBound] }

        // The shortest reading of each part, so the first “in” ends the label and the first
        // “then find” starts the topic. Whatever is left over fails the exact checks below.
        let form = #/(?<label>.+?)(?: (?:button|link))?(?: (?<here>here|(?:on|in) (?:this|the (?:current|front)) (?:page|website|window|tab|screen|app))| in (?<app>.+?))?(?:,?(?: and)? then find\b(?<topic>.*))?/#
        guard let parts = try form.ignoresCase().wholeMatch(in: body)?.output else { throw Problem.unread }

        let head = parts.topic.map { body[..<$0.startIndex] } ?? body
        guard !ProposalPolicy.needsClarification(String(head)) else { throw Problem.negated }

        let label = unquoted(String(parts.label))
        guard reveals(label) else { throw refusal(label, else: .unsupportedLabel) }

        let apps = Array(Set(apps))
        let source = try source(named: parts.app, here: parts.here, whole: whole, apps: apps, front: front)
        guard !Redaction.isSensitiveApp(bundleID: source.bundleID) else { throw Problem.sensitiveApp }
        let topic = try parts.topic.map { try self.topic(String($0), apps: apps, source: source) }
        return VisualRequest(source: source, label: label, topic: topic)
    }

    // MARK: The control

    /// Whole names only. No word here is free text, so nothing else can ride along.
    private static func reveals(_ label: String) -> Bool {
        let kind = "(?:all|full|more|additional|event|exhibition|visitor|daily|weekly)"
        let subject = "(?:details?|information|info|overview|summary|description|schedule|timetable|agenda|itinerary|(?:opening |visiting )?hours|specifications|specs|features|highlights|contents)"
        let names = "^(?:(?:show|view|see|expand) (?:the )?(?:\(kind) ){0,2}\(subject)|(?:\(kind) ){1,2}\(subject)|(?:show|view|see|read|learn) more|(?:show|view|see) all)$"
        // Case folding equates a few other letters with ASCII ones. The shared list is a second check.
        return label.allSatisfy(\.isASCII) && has(names, label) && RouteLink.safe(label)
    }

    /// The most useful reason for refusing words that matched nothing.
    private static func refusal(_ text: String, else problem: Problem) -> Problem {
        if Redaction.clean(text, limit: 500).redacted { return .unsafe }
        if has(#"\b(?:and|then|or|also|plus|before|after|while)\b|[,;:&+]"#, text) { return .compound }
        return problem == .unsupportedLabel && !RouteLink.safe(text) ? .consequential : problem
    }

    // MARK: The app

    private static func source(
        named name: Substring?, here: Substring?, whole: Substring, apps: [AppChoice], front: AppChoice?
    ) throws -> AppChoice {
        guard let name else {
            // An app may itself be called “This Window”.
            if let here, let place = here.firstIndex(of: " "),
               matches(String(here[place...]), in: apps).contains(where: { $0 != front }) { throw Problem.ambiguousApp }
            guard let front, apps.contains(front) else { throw Problem.noSource }
            return front
        }
        let found = matches(String(name), in: apps)
        guard let app = found.first else { throw refusal(String(name), else: .unknownApp) }
        guard found.count == 1 else { throw Problem.ambiguousApp }

        // “Canvas for me” and “Canvas, then find” could also be the start of a longer app name.
        let rest = key(String(whole[name.startIndex...])).replacingOccurrences(of: "^the ", with: "", options: .regularExpression)
        guard !apps.contains(where: { other in
            let longer = key(other.name)
            return longer.count > key(app.name).count && rest.hasPrefix(longer)
                && rest.dropFirst(longer.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
        }) else { throw Problem.ambiguousApp }
        return app
    }

    /// Every app with exactly this name, however it is capitalized. “The … app” is optional, and
    /// two apps that differ only by that are both returned.
    private static func matches(_ name: String, in apps: [AppChoice]) -> [AppChoice] {
        var forms = [name, unquoted(name)]
        forms += forms.compactMap { form in range(of: "^the ", in: form).map { String(form[$0.upperBound...]) } }
        forms += forms.compactMap { form in range(of: " app(?:lication)?$", in: form).map { String(form[..<$0.lowerBound]) } }
        forms += forms.map(unquoted)
        let keys = Set(forms.map(key)).subtracting([""])
        return apps.filter { keys.contains(key($0.name)) }
    }

    /// How a name reads on screen. Invisible characters can't make two apps look alike but differ.
    private static func key(_ name: String) -> String {
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: name.unicodeScalars.lazy.filter { !$0.properties.isDefaultIgnorableCodePoint })
        let key = SequencePrompt.key(String(visible)).replacingOccurrences(of: "’", with: "'")
        return key.replacingOccurrences(of: #"[\s.!?]+$"#, with: "", options: .regularExpression)
    }

    // MARK: The topic

    /// Read as its own “find” request in the same app, so both kinds of request accept the same topics.
    private static func topic(_ text: String, apps: [AppChoice], source: AppChoice) throws -> String {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw PageTopicError.empty }
        guard text.hasPrefix(" ") else { throw Problem.compound }
        let goal: DesktopGoal
        do {
            goal = try DesktopGoal("Find" + text, apps: apps, front: source)
        } catch let error as DesktopGoalError {
            switch error {
            case .compound, .destination, .sameApp, .unread: throw Problem.compound
            case .ambiguousApp: throw Problem.otherApp
            default: throw error
            }
        }
        guard goal.destination == nil, !goal.slide else { throw Problem.compound }
        guard goal.source == source else { throw Problem.otherApp }
        return goal.topic
    }

    // MARK: Text

    private static let opening = #"^(?:actually|instead|please|kindly|(?:can|could|would|will) you|i(?: want|['’]d like| would like| need)(?: you)? to|help me|ok(?:ay)?|hey|hi|hello),? "#

    /// The words inside the quotes when the text is one quoted phrase and nothing else.
    private static func unquoted(_ text: String) -> String {
        has(#"^(?:"[^"“”]+"|“[^"“”]+”|«[^«»]+»|'[^'‘’]+'|‘[^'‘’]+’)$"#, text) ? String(text.dropFirst().dropLast()) : text
    }

    private static func range(of pattern: String, in text: String) -> Range<String.Index>? {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    }

    private static func has(_ pattern: String, _ text: String) -> Bool { range(of: pattern, in: text) != nil }
}
