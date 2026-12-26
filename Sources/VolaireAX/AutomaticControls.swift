import Foundation

/// Shortlists are proposals, never marks or grants. The only ranking input
/// beyond native metadata and labels is the operator's own goal.
public enum AutomaticControls {
    public enum Purpose { case discover, sequence, single }

    public enum Problem: Error, LocalizedError {
        case scope, none, tooMany, unclear, manual

        public var errorDescription: String? {
            switch self {
            case .manual: "A named control needs a direct review. Check the control in the app or mark it explicitly."
            case .scope: "Name one workspace app in the goal or narrow the workspace to one app."
            case .none: "No clear matches. Try a more specific name or mark the controls you want to use."
            case .tooMany: "Too many controls match. Narrow the goal or mark a smaller set."
            case .unclear: "A matching control is ambiguous or unavailable. Read the app again or clarify the goal."
            }
        }
    }

    private static let filler: Set<String> = [
        "i", "use", "with", "where", "all", "please", "also", "would", "like", "back", "put", "its", "s",
        "a", "an", "the", "me", "my", "of", "by", "to", "for", "from", "in", "into", "and", "on", "off",
        "could", "can", "you", "want", "it", "this", "that", "then", "is", "make", "just",
        "show", "hide", "switch", "open", "close", "turn", "find", "locate", "select", "enable", "disable",
        "button", "control", "tab", "view", "menu", "panel", "bar", "options", "visible", "setting", "settings"
    ]

    // A label never proves reversibility. Exclude obvious consequences from
    // suggestions and require a visible review even for presentation controls.
    private static let restricted: Set<String> = [
        "delete", "erase", "remove", "reset", "send", "submit", "pay", "buy", "purchase", "subscribe",
        "share", "publish", "sync", "upload", "install", "download", "grant", "allow", "authorize",
        "permissions", "password", "security", "privacy", "tracking", "analytics", "diagnostics",
        "order", "checkout", "confirm", "post", "unsubscribe", "payment", "billing", "account", "location", "camera", "microphone", "record", "private",
        "telemetry", "automatic", "always", "never", "cancel", "quit", "sign", "login", "logout"
    ]

    private static func words(_ text: String) -> [String] {
        ProposalPolicy.phrase(text).split(separator: " ").map(String.init)
    }

    public static func mentions(_ label: String, in goal: String) -> Bool {
        let name = ProposalPolicy.phrase(label)
        return name != "  " && ProposalPolicy.phrase(goal).contains(name)
    }

    static func shareable(_ text: String) -> Bool {
        let clean = Redaction.clean(text, limit: 100)
        return !text.isEmpty && clean.text == text && !clean.redacted && !text.hasSuffix("…") &&
            !Redaction.shouldWithholdValue(context: [text]) &&
            !text.unicodeScalars.contains { $0.properties.isDefaultIgnorableCodePoint ||
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) } &&
            (try? WindowPrompt.check(text, limit: 200)) != nil
    }

    static func permittedLabel(_ text: String) -> Bool {
        shareable(text) && restricted.isDisjoint(with: words(text))
    }

    public static func searchWindow(goal: String, in frame: WorkspaceFrame) throws -> WindowReport {
        let windows = frame.windows.count == 1 ? frame.windows :
            frame.windows.filter { mentions($0.appName, in: goal) }
        guard windows.count == 1, let window = windows.first else { throw Problem.scope }
        guard !window.truncated, !window.webContentMissing else { throw DiscoveryError.partial }
        return window
    }

    private struct Match {
        let target: WindowTarget
        let score: Int
        let order: Int
        let hits: Set<String>
        let exact: Bool
        var relevant: Bool { exact || !hits.isEmpty }
    }

    /// A fresh, exact match in the accessibility report is required even if
    /// the duplicate is disabled or unsupported and absent from targets.
    static func validate(_ target: WindowTarget, in frame: WorkspaceFrame) throws {
        let windows = frame.windows.filter { $0.appName == target.app }
        let name = SequencePrompt.key(target.label)
        guard windows.count == 1, let window = windows.first, window.windowTitle == target.window,
              frame.controls.filter({ $0.app == target.app && SequencePrompt.key($0.label) == name }).count == 1
        else { throw Problem.unclear }
        let unnamedArea = target.label.isEmpty && target.role == "AXTextArea" && target.verbs == [.replace]
        let rows = unnamedArea ? window.elements.filter { $0.role == "AXTextArea" } : window.rows(named: target.label)
        guard rows.count == 1, let row = rows.first, row.enabled, !row.redacted,
              row.role == target.role, row.label == target.label, row.value == target.value,
              target.allowsAutomatic, target.allowsSequence, frame.targets.contains(target)
        else { throw Problem.unclear }
    }

    public static func propose(_ purpose: Purpose, goal: String, in frame: WorkspaceFrame,
                               hosted: Bool = true) throws -> [WindowTarget] {
        try WindowPrompt.check(goal, limit: 2_000)
        guard !ProposalPolicy.needsClarification(goal), !words(goal).isEmpty else { throw Problem.unclear }
        let search = purpose == .discover ? try searchWindow(goal: goal, in: frame) : nil
        let namedApps = Set(frame.windows.map(\.appName).filter { mentions($0, in: goal) })
        // Keep words in a destination such as "Add a clock", but remove
        // explicit app qualifiers such as "in Clock" before ranking labels.
        var phrase = ProposalPolicy.phrase(goal)
        for app in namedApps.sorted(by: { $0.count > $1.count }) {
            phrase = phrase.replacingOccurrences(of: " in" + ProposalPolicy.phrase(app), with: " ")
        }
        let appWords = search == nil ? Set(namedApps.flatMap(words)) : []
        let keywords = Set(words(phrase).filter { $0.count > 1 }).subtracting(filler).subtracting(appWords)
        let destination = try? DiscoveryGoal.parse(goal, app: search?.appName)
        var matches = [Match]()
        var excludedNamed = false
        for (index, target) in frame.targets.enumerated() {
            if let search {
                guard target.app == search.appName, target.window == search.windowTitle else { continue }
            } else if !namedApps.isEmpty && !namedApps.contains(target.app) { continue }
            let tokens = words(target.label)
            guard !tokens.isEmpty else { continue }
            let name = ProposalPolicy.phrase(target.label)
            let exact = phrase.contains(name) && (!Set(tokens).isSubset(of: filler) ||
                ["press", "select", "click", "turn on", "turn off"].contains { phrase.contains(" " + $0 + name) })
            guard target.allowsAutomatic, target.allowsSequence, permittedLabel(target.label), shareable(target.app) else {
                if exact { excludedNamed = true }
                continue
            }
            let hits = keywords.intersection(tokens)
            let relevant = exact || !hits.isEmpty
            let weight: Int
            switch purpose {
            case .discover:
                guard (try? DiscoveryPrompt.Action(target)) != nil else { continue }
                if let destination, name == ProposalPolicy.phrase(destination.label) { throw DiscoveryError.visible }
                switch target.role {
                case "AXDisclosureTriangle": weight = 2
                case "AXRadioButton":
                    // Don't explore arbitrary setting choices as if they were tabs.
                    guard target.navigationRadio || (target.toolbarRadio && relevant) else { continue }
                    weight = 3
                case "AXCheckBox":
                    // A presentation affordance with real goal overlap is the
                    // only switch we infer as a way to expose more controls.
                    guard relevant, let first = tokens.first,
                          ["show", "reveal", "expand", "display"].contains(first) else { continue }
                    // "Show Grid" may be Grid itself, not a route to Grid.
                    let subject = tokens.dropFirst().joined(separator: " ")
                    guard !subject.isEmpty, !mentions(subject, in: phrase) else { continue }
                    weight = 1
                default: continue
                }
            case .sequence:
                guard relevant, ControlSequence.supports(target) else { continue }
                weight = 0
            case .single:
                guard relevant else { continue }
                switch target.role {
                case "AXRadioButton", "AXCheckBox":
                    guard ControlSequence.supports(target) else { continue }
                case "AXButton", "AXTextField", "AXTextArea", "AXDisclosureTriangle", "AXSlider", "AXIncrementor":
                    guard exact else { continue }
                default: continue
                }
                weight = 0
            }

            let score = (exact ? 1000 : 0) + hits.count * 20 + weight
            matches.append(Match(target: target, score: score, order: index, hits: hits, exact: exact))
        }

        // A weak match cannot crowd out a named choice. Retain extra
        // keywords for goals with several actions across different apps.
        let covered = Set(matches.filter(\.exact).flatMap(\.hits))
        let exactNames = matches.filter(\.exact).map { ProposalPolicy.phrase($0.target.label) }
        let ranked = matches.filter { match in
            if match.exact {
                let name = ProposalPolicy.phrase(match.target.label)
                return !exactNames.contains { $0 != name && $0.contains(name) &&
                    !phrase.replacingOccurrences(of: $0, with: " ").contains(name) }
            }
            return match.hits.isEmpty || !match.hits.isSubset(of: covered)
        }
            .sorted { a, b in a.score == b.score ? a.order < b.order : a.score > b.score }
        let limit = purpose == .discover ? (hosted ? 12 : 7) : 12
        var offered = [WindowTarget]()
        for match in ranked {
            if !match.relevant && ranked.first?.relevant == true { break }
            // Don't mix tab changes with controls that belong to the pane
            // they replace. Their original references may disappear.
            if purpose == .discover, let first = offered.first,
               (first.role == "AXRadioButton") != (match.target.role == "AXRadioButton") { continue }
            do {
                try validate(match.target, in: frame)
            } catch {
                if match.exact { throw error }
                continue
            }
            if offered.count == limit {
                if match.relevant { throw Problem.tooMany }
                break
            }
            offered.append(match.target)
        }
        guard !offered.isEmpty else { throw excludedNamed ? Problem.manual : Problem.none }
        return offered
    }
}

/// Preflight for automatic visible controls, including fields
/// and buttons that cannot be represented by a ControlSequence.
public protocol AutomaticRequestChecking: WindowDriving {
    func checkAutomatic(_ targets: [WindowTarget], frameID: UUID) async throws
}
