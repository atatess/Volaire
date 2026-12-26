import Foundation

/// A self-check of one model request and reply, built only from invented data.
///
/// It reads no app or account. Its rows exist in no window, and `validate` returns no decision,
/// so a reply cannot be dispatched.
public struct PlanProbe: Sendable {
    public enum Failure: Error, Equatable, LocalizedError {
        case mismatch

        public var errorDescription: String? { "The self-check reply did not choose the expected step." }
    }

    public let prompt: WindowPrompt

    private let expectedTarget: UUID
    private static let phrase = "Paper Lantern Basics"

    public init() throws {
        func row(_ label: String, _ role: String, _ verb: WindowVerb) -> WindowTarget {
            WindowTarget(id: UUID(), app: "Practice Planner", window: "", label: label, role: role,
                         value: "", verbs: [verb])
        }
        // The expected row is not first, so always choosing the first row fails.
        let notes = row("Room notes", "AXTextField", .replace)
        let title = row("Session title", "AXTextField", .replace)
        let clear = row("Clear form", "AXButton", .press)
        prompt = try WindowPrompt(
            goal: "Fill in the Session title field with the workshop title from the evidence, exactly as written.",
            targets: [notes, title, clear],
            evidence: "Workshop title: \(Self.phrase)",
            progress: [])
        expectedTarget = title.id
    }

    /// Succeeds only for the one expected replacement. Errors carry nothing from the reply.
    public func validate(_ reply: String) throws {
        guard try prompt.decode(reply) == .act(expectedTarget, .replace, Self.phrase) else {
            throw Failure.mismatch
        }
    }
}
