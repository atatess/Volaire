import Foundation

/// Reads a short English command sequence against one observation's live labels,
/// without a model. Each clause is a command, a whole label, and optionally
/// "in" and a whole app name. Clauses are joined only by "then".
///
/// The answer is all or nothing: any unread text, second reading or unusable
/// control yields no steps. Matching neither approves nor performs an action.
public enum DirectSequence {
    public enum Match: Sendable, Equatable {
        /// Not one of these command sequences. Another planner may read the goal.
        case unread
        /// A command sequence, or the start of one, that is ambiguous, broken, too long
        /// or names an unusable control. No other planner should guess at it.
        case refused
        /// `changes` are in spoken order. `satisfied` controls are already as asked
        /// and need no step. `changes` is empty when the whole goal is already met.
        case matched(changes: [WindowDecision], satisfied: [WindowTarget])
    }

    private struct Command: Sendable {
        let words: String
        /// Whether these words can pick a radio button.
        let selects: Bool
        /// The state these words ask of a checkbox, or nil if they don't apply to one.
        let checks: Bool?
    }

    private struct Clause {
        let command: Command
        let label: String
        let app: String?
    }

    private static let commands = [
        Command(words: "switch to ", selects: true, checks: nil),
        Command(words: "select ", selects: true, checks: nil),
        Command(words: "show ", selects: true, checks: true),
        Command(words: "hide ", selects: false, checks: false),
        Command(words: "turn on ", selects: false, checks: true),
        Command(words: "turn off ", selects: false, checks: false),
        Command(words: "switch on ", selects: false, checks: true),
        Command(words: "switch off ", selects: false, checks: false),
        Command(words: "enable ", selects: false, checks: true),
        Command(words: "disable ", selects: false, checks: false),
        Command(words: "check ", selects: false, checks: true),
        Command(words: "uncheck ", selects: false, checks: false)
    ]
    private static let separators = [" then ", ", then ", " and then ", ", and then ", "; then ", ". then "]
    private static let stepLimit = 8

    /// The steps for a sequence in which every command changes something. Nil for
    /// anything else, including a goal that is partly or wholly met.
    public static func resolve(goal: String, targets: [WindowTarget]) -> [WindowDecision]? {
        guard case let .matched(changes, satisfied) = match(goal: goal, targets: targets),
              satisfied.isEmpty else { return nil }
        return changes
    }

    /// Like `resolve`, but also accepts commands whose state already holds, so a
    /// partly finished sequence can be resumed. A selected radio button needs no
    /// verbs to count as met; it must still be in `targets`.
    public static func match(goal: String, targets: [WindowTarget]) -> Match {
        guard goal.utf8.count <= 2000 else { return .refused }
        var text = Substring(goal.lowercased()).drop(while: \.isWhitespace)
        while text.last?.isWhitespace == true { text.removeLast() }

        func words(_ values: [String]) -> Set<String> {
            Set(values.map { $0.lowercased() }.filter { !$0.allSatisfy(\.isWhitespace) })
        }
        var reader = Reader(labels: words(targets.map(\.label)), apps: words(targets.map(\.app)))
        let found = reader.readings(of: text, steps: stepLimit)
        guard found.count == 1 else { return found.isEmpty && !reader.sawSequence ? .unread : .refused }

        var changes: [WindowDecision] = []
        var satisfied: [WindowTarget] = []
        var used = Set<UUID>()
        var selectionWindows = Set<[String]>()
        for clause in found[0] {
            let matches = targets.filter {
                $0.label.lowercased() == clause.label && (clause.app == nil || $0.app.lowercased() == clause.app)
            }
            guard matches.count == 1, let target = matches.first, target.allowsSequence,
                  used.insert(target.id).inserted, let on = state(target.value) else { return .refused }
            let wanted: Bool
            let verb: WindowVerb
            switch target.role {
            case "AXRadioButton":
                // A met selection counts too: a later one in its window could undo it.
                guard clause.command.selects,
                      selectionWindows.insert([target.app, target.window]).inserted else { return .refused }
                (wanted, verb) = (true, .select)
            case "AXCheckBox":
                guard let checks = clause.command.checks else { return .refused }
                (wanted, verb) = (checks, .toggle)
            default:
                return .refused
            }
            if on == wanted {
                // No step means `ControlSequence` never sees this control, so apply its look-alike rule here.
                guard targets.filter({
                    SequencePrompt.key($0.app) == SequencePrompt.key(target.app) &&
                        SequencePrompt.key($0.label) == SequencePrompt.key(target.label)
                }).count == 1 else { return .refused }
                satisfied.append(target)
            } else {
                guard target.verbs.contains(verb) else { return .refused }
                changes.append(.act(target.id, verb, ""))
            }
        }
        return .matched(changes: changes, satisfied: satisfied)
    }

    /// A sentence may be too free-form to resolve as a whole, but still
    /// contain an explicit direction for a switch. Only veto contradictions.
    public static func contradicts(_ target: WindowTarget, goal: String, choices: [WindowTarget]) -> Bool {
        guard target.role == "AXCheckBox", let on = state(target.value) else { return false }
        let words = ProposalPolicy.phrase(goal)
        let label = ProposalPolicy.phrase(target.label)
        let others = choices.filter { $0.id != target.id }
        var qualified = Set<Bool>(), named = Set<Bool>(), directions = Set<Bool>()
        for command in commands {
            guard let wanted = command.checks,
                  words.contains(ProposalPolicy.phrase(command.words)) else { continue }
            directions.insert(wanted)
            let prefix = command.words + target.label
            if words.contains(ProposalPolicy.phrase(prefix + " in " + target.app)) { qualified.insert(wanted) }
            guard words.contains(ProposalPolicy.phrase(prefix)) else { continue }
            // “Grid lines” and “Grid” can be separate controls. A shared
            // label across apps also needs an explicit app to disambiguate.
            let shadowed = others.contains {
                let longer = ProposalPolicy.phrase($0.label)
                return longer == label || (longer.hasPrefix(label) &&
                    words.contains(ProposalPolicy.phrase(command.words + $0.label)))
            }
            if !shadowed { named.insert(wanted) }
        }
        let intent = !qualified.isEmpty ? qualified : (!named.isEmpty ? named : directions)
        return intent == [on]
    }

    private static func state(_ value: String) -> Bool? {
        switch value {
        case "0", "false": false
        case "1", "true": true
        default: nil
        }
    }

    /// Labels may themselves contain "in" or "then", so splitting the text first would guess.
    private struct Reader {
        private struct Position: Hashable {
            let start: String.Index
            let steps: Int
        }

        let labels, apps: Set<String>
        /// Set once a whole clause is followed by more of a sequence, readable or not.
        private(set) var sawSequence = false
        private var known: [Position: [[Clause]]] = [:]

        init(labels: Set<String>, apps: Set<String>) {
            self.labels = labels
            self.apps = apps
        }

        /// Ways to read all of `text`, stopping once there are two. `text` must be a
        /// suffix of the goal: results are kept by where it starts, which bounds the work.
        mutating func readings(of text: Substring, steps: Int) -> [[Clause]] {
            guard steps > 0 else { return [] }
            let position = Position(start: text.startIndex, steps: steps)
            if let found = known[position] { return found }
            let found = read(text, steps: steps)
            known[position] = found
            return found
        }

        private mutating func read(_ text: Substring, steps: Int) -> [[Clause]] {
            var found: [[Clause]] = []
            for command in commands {
                guard let named = rest(of: text, after: command.words) else { continue }
                for label in labels {
                    guard let unqualified = rest(of: named, after: label) else { continue }
                    var endings: [(app: String?, tail: Substring)] = [(nil, unqualified)]
                    for app in apps {
                        let qualified = rest(of: unqualified, after: " in " + app)
                        if let qualified { endings.append((app, qualified)) }
                    }
                    for (app, tail) in endings {
                        let clause = Clause(command: command, label: label, app: app)
                        if tail.isEmpty || tail == "." {
                            found.append([clause])
                        } else if continuesSequence(tail) {
                            sawSequence = true
                        }
                        for separator in separators {
                            guard let next = rest(of: tail, after: separator) else { continue }
                            found += readings(of: next, steps: steps - 1).map { [clause] + $0 }
                        }
                        if found.count > 1 { return found }
                    }
                }
            }
            return found
        }
    }

    /// Whether the text after a whole clause goes on as a sequence, even a broken one.
    private static func continuesSequence(_ tail: Substring) -> Bool {
        var next = tail.drop { $0.isWhitespace || ",;.".contains($0) }
        guard next.startIndex != tail.startIndex else { return false }
        if next.isEmpty { return true }
        if let after = rest(of: next, after: "and"), after.first?.isWhitespace == true {
            next = after.drop(while: \.isWhitespace)
        }
        guard let after = rest(of: next, after: "then") else { return false }
        return after.first?.isLetter != true
    }

    private static func rest(of text: Substring, after prefix: String) -> Substring? {
        text.starts(with: prefix) ? text.dropFirst(prefix.count) : nil
    }
}
