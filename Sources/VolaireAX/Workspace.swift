import Foundation

/// Ephemeral, local choices for one observation. A UUID only addresses this
/// exact observation in its owning driver. It isn't a persistent UI selector.
public struct WindowTarget: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let app, window, label, role, value: String
    public let verbs: [WindowVerb]
    public let allowsSequence: Bool
    /// Local selection metadata only. Never placed in a model request.
    public let allowsAutomatic: Bool
    public let navigationRadio: Bool
    public let toolbarRadio: Bool

    public init(id: UUID, app: String, window: String, label: String, role: String,
                value: String, verbs: [WindowVerb], allowsSequence: Bool = true,
                allowsAutomatic: Bool = true, navigationRadio: Bool = false, toolbarRadio: Bool = false) {
        self.id = id
        self.app = app
        self.window = window
        self.label = label
        self.role = role
        self.value = value
        self.verbs = verbs
        self.allowsSequence = allowsSequence
        self.allowsAutomatic = allowsAutomatic
        self.navigationRadio = navigationRadio
        self.toolbarRadio = toolbarRadio
    }

    public func actionLabel(_ verb: WindowVerb) -> String {
        guard verb == .toggle else { return verb.rawValue.capitalized }
        switch value {
        case "0", "false": return "Turn on"
        case "1", "true": return "Turn off"
        default: return "Toggle mixed state"
        }
    }

    public var name: String {
        if !label.isEmpty { return label }
        return role == "AXTextArea" ? "Text area" : role.replacingOccurrences(of: "AX", with: "")
    }
}

public struct WorkspaceFrame: Sendable {
    public let id: UUID
    public let windows: [WindowReport]
    public let targets: [WindowTarget]
    /// Selected radios have no action. Kept local so exact requests can skip them.
    public let selectedRadios: [WindowTarget]
    public var controls: [WindowTarget] { targets + selectedRadios }

    public init(id: UUID = UUID(), windows: [WindowReport], targets: [WindowTarget],
                selectedRadios: [WindowTarget] = []) {
        self.id = id
        self.windows = windows
        self.targets = targets
        self.selectedRadios = selectedRadios
    }
}

public enum WindowOperationError: Error, Equatable, LocalizedError {
    case screenLocked, scope, stale, busy, ambiguous, unsupported, invalidText, noChange, failed, uncertain
    public var errorDescription: String? {
        switch self {
        case .screenLocked: "Unlock the Mac, then read the apps again."
        case .scope: "Choose between one and four different running apps."
        case .stale: "The window or its contents changed. Read the apps again and review the new state."
        case .busy: "Show the app’s main window and finish any dialog before trying again."
        case .ambiguous: "These controls cannot be distinguished safely. Try a different view."
        case .unsupported: "That action is unavailable for this control."
        case .invalidText: "Use visible text up to 500 characters. Hidden characters and sensitive text are excluded."
        case .noChange: "The control already has that value."
        case .failed: "The window could not be read safely. Check its controls and try again."
        case .uncertain: "The action may have taken effect. Inspect the app before continuing. Nothing will be retried."
        }
    }
}

public struct WindowStep: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let frameID: UUID
    public let target: WindowTarget
    public let verb: WindowVerb
    public let text: String

    public init(_ decision: WindowDecision, in frame: WorkspaceFrame) throws {
        guard case let .act(id, verb, text) = decision,
              let target = frame.targets.first(where: { $0.id == id }),
              target.verbs.contains(verb) else { throw WindowOperationError.unsupported }
        guard frame.targets.filter({ $0.id == id }).count == 1,
              frame.targets.filter({ $0.app == target.app && $0.window == target.window &&
                  $0.name == target.name && $0.role == target.role }).count == 1,
              frame.windows.filter({ $0.appName == target.app && $0.windowTitle == target.window })
                  .flatMap(\.elements).filter({ $0.role == target.role && $0.label == target.label }).count <= 1
        else { throw WindowOperationError.ambiguous }
        if verb == .replace {
            guard !text.isEmpty, text.utf8.count <= 2000, text.count <= 500,
                  !text.unicodeScalars.contains(where: {
                      $0.value != 10 && (CharacterSet.controlCharacters.contains($0) ||
                      CharacterSet.newlines.contains($0) || $0.properties.generalCategory == .format)
                  }), !text.contains("\u{FFFC}"), !text.hasSuffix("…"),
                  !text.contains("\n") || target.role == "AXTextArea" else { throw WindowOperationError.invalidText }
            let cleaned = Redaction.clean(text, limit: 500)
            guard cleaned.text == text, !cleaned.redacted else { throw WindowOperationError.invalidText }
            guard text != target.value else { throw WindowOperationError.noChange }
        } else if !text.isEmpty { throw WindowOperationError.unsupported }
        self.frameID = frame.id
        self.target = target
        self.verb = verb
        self.text = text
    }
}

/// A button can change the visible view without proving a goal was achieved.
public enum WindowEffect: Sendable, Equatable {
    case verified(String)
    case changed
}

public struct WindowReceipt: Sendable {
    public let frame: WorkspaceFrame
    public let effect: WindowEffect
    public init(frame: WorkspaceFrame, effect: WindowEffect) {
        self.frame = frame
        self.effect = effect
    }
}

public protocol WindowDriving: Sendable {
    func read(_ apps: [AppChoice]) async throws -> WorkspaceFrame
    func perform(_ step: WindowStep) async throws -> WindowReceipt
    func clear() async
}

enum EffectCheck {
    static func verified(_ step: WindowStep, value: String, selected: Bool) -> Bool {
        switch step.verb {
        case .replace: return value == step.text
        case .increment, .decrement:
            guard let old = Double(step.target.value), let new = Double(value), old.isFinite, new.isFinite else { return false }
            return step.verb == .increment ? new > old : new < old
        case .select: return selected || (step.target.role != "AXRow" && ["1", "true"].contains(value))
        case .toggle:
            let off = ["0", "false"], on = ["1", "true"]
            return (step.target.value == "2" && (on + off).contains(value)) ||
                (off.contains(step.target.value) && on.contains(value)) ||
                (on.contains(step.target.value) && off.contains(value))
        case .press: return false
        }
    }

    /// Ignore focus, order, geometry and animation. A change here is evidence
    /// to show the operator. It is not a success signal for a button press.
    static func changed(_ before: WindowReport, _ after: WindowReport) -> Bool {
        func contents(_ report: WindowReport) -> [[String]: Int] {
            let rows = report.elements.filter { !$0.redacted && (!$0.label.isEmpty || !$0.value.isEmpty) }
                .map { [$0.role, $0.label, $0.value, String($0.enabled), String($0.selected)] }
            return Dictionary(grouping: rows, by: { $0 }).mapValues(\.count)
        }
        return before.windowTitle != after.windowTitle || contents(before) != contents(after)
    }
}
