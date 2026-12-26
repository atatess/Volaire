import Foundation

public enum DiscoveryIntent: String, Sendable {
    case find, turnOn, turnOff, select

    public var title: String {
        switch self {
        case .find: "Find"
        case .turnOn: "Turn on"
        case .turnOff: "Turn off"
        case .select: "Select"
        }
    }
}

public struct DiscoveryGoal: Sendable, Equatable {
    public let label: String
    public let intent: DiscoveryIntent

    public init(label: String, intent: DiscoveryIntent) throws {
        try WindowPrompt.check(label, limit: 500)
        let clean = Redaction.clean(label, limit: 500)
        guard clean.text == label, !clean.redacted, !label.hasSuffix("…"),
              label.contains(where: { $0.isLetter || $0.isNumber }),
              !label.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .format || CharacterSet.controlCharacters.contains($0)
              }) else { throw WindowOperationError.invalidText }
        self.label = label
        self.intent = intent
    }

    private static let findPrefixes = ["find ", "please find ", "could you find ", "can you find ", "locate ", "where is "]

    public static func asksToFind(_ command: String) -> Bool {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard findPrefixes.contains(where: text.hasPrefix) else { return false }
        // Verbs inside labels such as "Enable guides" don't grant a write.
        // Only a separate instruction can turn a lookup into a change.
        let phrase = ProposalPolicy.phrase(text)
        return !["and", "then"].contains { join in
            ["turn", "select", "enable", "disable", "switch", "check", "uncheck"].contains {
                phrase.contains(" " + join + " " + $0 + " ")
            }
        }
    }

    public static func parse(_ command: String, app: String? = nil) throws -> Self {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ProposalPolicy.needsClarification(command) else { throw DiscoveryError.command }
        for intent in [DiscoveryIntent.find, .turnOn, .turnOff, .select] {
            let prefixes = intent == .find ? findPrefixes : [intent.title.lowercased() + " "]
            guard let prefix = prefixes.first(where: command.lowercased().hasPrefix) else { continue }
            var name = String(command.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if name.hasSuffix(".") || name.hasSuffix("?") { name.removeLast() }
            if let app, let suffix = name.range(of: " in " + app, options: [.anchored, .backwards, .caseInsensitive]) {
                name.removeSubrange(suffix)
            }
            if intent == .find, name.lowercased().hasPrefix("the ") { name.removeFirst(4) }
            if name.count > 1, (name.first == "“" && name.last == "”") ||
                (name.first == "\"" && name.last == "\"") {
                name = String(name.dropFirst().dropLast())
            } else {
                let ambiguous = ["and", "then", "in", "under", "inside", "within", "behind", "via", "using"]
                guard !ambiguous.contains(where: { AutomaticControls.mentions($0, in: name) }),
                      !name.contains(","), !name.contains(";"), !name.contains("?") else { throw DiscoveryError.command }
            }
            return try Self(label: name, intent: intent)
        }
        throw DiscoveryError.command
    }
}

enum DiscoveryError: Error, LocalizedError {
    case command, partial, count, visible, unsuitable
    var errorDescription: String? {
        switch self {
        case .command: "Name one control. Use Find, Turn on, Turn off or Select followed by its full label."
        case .partial: "Search needs a complete view of one window. Try another window or read again."
        case .count: "Choose one to seven controls to try in one window."
        case .visible: "That name is already visible. Check the controls or use Autopilot."
        case .unsuitable: "The name appeared, but the control can’t be used as requested. Inspect the app."
        }
    }
}

/// A single-use authorization. An exact destination is the only control
/// that may be absent at review. Never infer a nearby or partial match.
public struct DiscoveryPlan: Sendable {
    public let frameID: UUID
    public let goal: DiscoveryGoal
    public let candidates: [WindowTarget]
    public let app, window: String

    public init(goal: DiscoveryGoal, candidates: [WindowTarget], in frame: WorkspaceFrame) throws {
        guard let first = candidates.first, candidates.count <= 7 else { throw DiscoveryError.count }
        try Self.validate(candidates, in: frame)
        self.frameID = frame.id
        self.goal = goal
        self.candidates = candidates
        self.app = first.app
        self.window = first.window
        guard try lookup(goal.label, in: frame) == nil else { throw DiscoveryError.visible }
    }

    /// Also used before the user spends a request on planning.
    public static func validate(_ choices: [WindowTarget], in frame: WorkspaceFrame) throws {
        guard let first = choices.first else { throw WindowPromptError.noTargets }
        guard choices.count <= 12, Set(choices.map(\.id)).count == choices.count else {
            throw DiscoveryError.count
        }
        for target in choices {
            guard target.app == first.app, target.window == first.window else {
                throw DiscoveryPrompt.Problem.mixedWindows
            }
            _ = try DiscoveryPrompt.Action(target)
            try WindowPrompt.check(target.label, limit: 500)
            guard !target.label.isEmpty, !target.label.hasSuffix("…"),
                  frame.targets.contains(target),
                  try unique(target.label, app: target.app, window: target.window, in: frame) == target
            else { throw WindowOperationError.stale }
            _ = try WindowStep(.act(target.id, target.verbs[0], ""), in: frame)
        }
    }

    /// A local Find can point at an already visible matching control without
    /// planning a search, even when the window has no revealers.
    public static func visible(_ goal: DiscoveryGoal, in window: WindowReport,
                               frame: WorkspaceFrame) throws -> WindowTarget? {
        guard goal.intent == .find else { return nil }
        return try unique(goal.label, app: window.appName, window: window.windowTitle, in: frame)
    }

    private static func unique(_ label: String, app: String, window: String,
                               in frame: WorkspaceFrame) throws -> WindowTarget? {
        let reports = frame.windows.filter { $0.appName == app && $0.windowTitle == window }
        guard reports.count == 1, let report = reports.first, !report.truncated, !report.webContentMissing else {
            throw DiscoveryError.partial
        }
        let key = SequencePrompt.key(label)
        let rows = report.rows(named: label)
        let controls = frame.controls.filter {
            $0.app == app && $0.window == window && SequencePrompt.key($0.label) == key
        }
        if rows.isEmpty && controls.isEmpty { return nil }
        guard rows.count <= 1, controls.count <= 1 else { throw WindowOperationError.ambiguous }
        guard let row = rows.first, let target = controls.first, row.role == target.role,
              row.enabled, !row.redacted, row.value == target.value, target.allowsSequence,
              target.label.caseInsensitiveCompare(label) == .orderedSame
        else { throw DiscoveryError.unsuitable }
        return target
    }

    private func lookup(_ label: String, in frame: WorkspaceFrame) throws -> WindowTarget? {
        try Self.unique(label, app: app, window: window, in: frame)
    }

    enum Decision {
        case advance(WindowStep)
        case complete(WindowTarget)
        case change(WindowStep)
        case exhausted
    }

    func next(in frame: WorkspaceFrame, tried: Int) throws -> Decision {
        guard (0...candidates.count).contains(tried) else { throw WindowOperationError.stale }
        if let found = try lookup(goal.label, in: frame) {
            if goal.intent == .find { return .complete(found) }
            guard ["0", "1", "false", "true"].contains(found.value) else { throw DiscoveryError.unsuitable }
            let on = ["1", "true"].contains(found.value)
            let verb: WindowVerb
            switch goal.intent {
            case .turnOn, .turnOff:
                guard found.role == "AXCheckBox", found.verbs == [.toggle] else { throw DiscoveryError.unsuitable }
                if on == (goal.intent == .turnOn) { return .complete(found) }
                verb = .toggle
            case .select:
                guard found.role == "AXRadioButton" else { throw DiscoveryError.unsuitable }
                if on && frame.selectedRadios.contains(found) { return .complete(found) }
                guard !on, found.verbs == [.select] else { throw DiscoveryError.unsuitable }
                verb = .select
            case .find: return .complete(found)
            }
            return .change(try WindowStep(.act(found.id, verb, ""), in: frame))
        }
        guard tried < candidates.count else { return .exhausted }
        let candidate = candidates[tried]
        guard let live = try lookup(candidate.label, in: frame),
              live.role == candidate.role, live.label == candidate.label,
              live.verbs == candidate.verbs, live.value == candidate.value else { throw WindowOperationError.stale }
        return .advance(try WindowStep(.act(live.id, live.verbs[0], ""), in: frame))
    }
}

public enum DiscoveryEvent: Sendable {
    case checking(WindowStep)
    case verified(WindowStep, Duration)
    case superseded(UUID)
}

public struct DiscoveryResult: Sendable {
    public let frame: WorkspaceFrame?
    public let found: WindowTarget?
    public init(frame: WorkspaceFrame?, found: WindowTarget?) {
        self.frame = frame
        self.found = found
    }
}

public protocol DiscoveryDriving: WindowDriving {
    func checkDiscovery(_ targets: [WindowTarget], frameID: UUID) async throws
    func discover(_ plan: DiscoveryPlan,
                  progress: @MainActor @Sendable (DiscoveryEvent) throws -> Void) async throws -> DiscoveryResult
}
