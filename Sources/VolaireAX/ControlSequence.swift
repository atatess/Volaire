import Foundation

/// Absolute changes to live controls in one observation. The driver consumes
/// the observation before the first native write, even if validation fails.
public struct ControlSequence: Sendable {
    public let steps: [WindowStep]
    public let satisfied: [WindowTarget]

    public static func supports(_ target: WindowTarget) -> Bool {
        !target.label.isEmpty && target.label != "…" && (try? SequencePrompt.Action(target)) != nil
    }

    /// This check runs before any paid request as well as at plan acceptance.
    public static func validate(_ target: WindowTarget, in frame: WorkspaceFrame) throws {
        guard supports(target), let verb = target.verbs.first else { throw WindowOperationError.unsupported }
        _ = try WindowStep(.act(target.id, verb, ""), in: frame)
        try distinct(target, in: frame)
    }

    private static func distinct(_ target: WindowTarget, in frame: WorkspaceFrame) throws {
        let name = SequencePrompt.key(target.label), app = SequencePrompt.key(target.app)
        guard !name.isEmpty, !app.isEmpty, frame.controls.filter({
            SequencePrompt.key($0.app) == app && SequencePrompt.key($0.label) == name
        }).count == 1 else { throw WindowOperationError.ambiguous }
    }

    public init(_ decisions: [WindowDecision], in frame: WorkspaceFrame, allowed: Set<UUID>,
                satisfied: [WindowTarget] = []) throws {
        guard !decisions.isEmpty, decisions.count + satisfied.count <= 8 else { throw SequencePrompt.Problem.stepCount }
        var used = Set<UUID>()
        var radios = Set<[String]>()
        func claim(_ t: WindowTarget) throws {
            guard used.insert(t.id).inserted else { throw SequencePrompt.Problem.repeatedControl }
            if t.role == "AXRadioButton", !radios.insert([t.app, t.window]).inserted {
                throw SequencePrompt.Problem.repeatedRadio
            }
            try Self.distinct(t, in: frame)
        }
        for target in satisfied {
            guard target.allowsSequence, frame.controls.contains(target),
                  Self.supports(target) || frame.selectedRadios.contains(target) else {
                throw WindowOperationError.unsupported
            }
            try claim(target)
        }
        self.satisfied = satisfied
        steps = try decisions.map { decision in
            let step = try WindowStep(decision, in: frame)
            guard allowed.contains(step.target.id), Self.supports(step.target), step.text.isEmpty else {
                throw WindowOperationError.unsupported
            }
            try claim(step.target)
            return step
        }
    }

    /// Independent final snapshot. It must still expose one unambiguous
    /// matching control with the desired value, including any skipped steps.
    public func unconfirmed(in fresh: WorkspaceFrame) -> Set<UUID> {
        func matches(_ target: WindowTarget, on: Bool) -> Bool {
            let candidates = fresh.controls.filter {
                $0.app == target.app && $0.window == target.window && $0.label == target.label && $0.role == target.role
            }
            guard candidates.count == 1, let current = candidates.first, current.allowsSequence,
                  (try? Self.distinct(current, in: fresh)) != nil else { return false }
            return (on ? ["1", "true"] : ["0", "false"]).contains(current.value)
        }
        var missing = Set<UUID>()
        for step in steps where !matches(step.target, on: ["0", "false"].contains(step.target.value)) {
            missing.insert(step.target.id)
        }
        for target in satisfied where !matches(target, on: ["1", "true"].contains(target.value)) {
            missing.insert(target.id)
        }
        return missing
    }
}

public protocol SequenceDriving: WindowDriving {
    func check(_ targets: [WindowTarget], frameID: UUID) async throws
    func execute(_ sequence: ControlSequence,
                 didVerify: @MainActor @Sendable (WindowStep, Duration) -> Void) async throws
}
