import Foundation

/// A person chooses the two apps in order. No text from a source window
/// participates in resolving the destination, verb or authority to write.
public struct PassageTransfer: Equatable, Sendable {
    public enum Problem: LocalizedError {
        case pair, destination, local, length
        public var errorDescription: String? {
            switch self {
            case .pair: "Add two different apps, source first and destination second. Clear any marks and evidence."
            case .destination: "End with “into” and one exact field name in the second app. Use a complete native window."
            case .local: "On device, use “Copy … into …”. Choose ChatGPT to rewrite the passage."
            case .length: "This passage exceeds 500 characters. Narrow the topic or ask ChatGPT for a shorter version."
            }
        }
    }

    public let source: String
    public let page: ReadingPage?
    public let passage: VisiblePassage
    public let destination: WindowTarget
    public let goal: String
    public let frameID: UUID
    let compact: Bool

    /// Validate the destination before authorizing even a source scroll.
    static func resolve(_ goal: String, in frame: WorkspaceFrame) throws -> (String, WindowTarget) {
        guard frame.windows.count == 2, frame.windows[0].appName != frame.windows[1].appName else { throw Problem.pair }
        let output = frame.windows[1]
        try WindowPrompt.check(goal, limit: 2000)
        guard !ProposalPolicy.needsClarification(goal),
              !output.truncated, !output.webContentMissing,
              !output.elements.contains(where: { $0.role == "AXWebArea" }),
              let delimiter = goal.range(of: " into ", options: .caseInsensitive),
              delimiter == goal.range(of: " into ", options: [.caseInsensitive, .backwards])
        else { throw Problem.destination }
        let intent = goal[..<delimiter.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        var field = goal[delimiter.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if field.hasSuffix(".") { field.removeLast() }
        let fields = frame.targets.filter { target in
            target.app == output.appName && target.window == output.windowTitle &&
            target.verbs == [.replace] && ["AXTextArea", "AXTextField"].contains(target.role) &&
            [target.name, "\(target.name) in \(output.appName)"].contains {
                $0.caseInsensitiveCompare(field) == .orderedSame
            }
        }
        guard !intent.isEmpty, fields.count == 1, let target = fields.first,
              AutomaticControls.permittedLabel(target.name), AutomaticControls.shareable(target.app)
        else { throw Problem.destination }
        try AutomaticControls.validate(target, in: frame)
        return (intent, target)
    }

    public static func search(goal: String, in frame: WorkspaceFrame, page: ReadingPage?, local: Bool) throws -> PageSearch {
        let (intent, _) = try resolve(goal, in: frame)
        guard !local || intent.lowercased().hasPrefix("copy ") else { throw Problem.local }
        return try PageSearch(topic: intent, in: frame, page: page)
    }

    public init(goal: String, in frame: WorkspaceFrame, page: ReadingPage? = nil, compact: Bool = false,
                expectedPassage: VisiblePassage? = nil) throws {
        let (intent, target) = try Self.resolve(goal, in: frame)
        let origin = try frame.windows[0].readingPage(page)
        self.page = page
        source = [origin.appName, page?.title ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        destination = target
        self.compact = compact
        let full = try VisiblePassage.extract(from: origin, goal: intent)
        if let expectedPassage, full != expectedPassage { throw WindowOperationError.stale }
        if compact && Self.replacement(full, target).count > 500 {
            // Run the same block selector with a smaller budget, preserving
            // headings, table headers and qualifiers. Never cut at character 500.
            let matcher = try PageTopic(intent)
            guard let shorter = try? VisiblePassage.extract(from: origin, goal: intent, limit: 480),
                  shorter.isWeb == full.isWeb, matcher.matchesContent(shorter),
                  Self.replacement(shorter, target).count <= 500
            else { throw Problem.length }
            passage = VisiblePassage(text: shorter.text, isWeb: shorter.isWeb, partial: true)
        } else {
            passage = full
        }
        self.goal = goal
        frameID = frame.id
    }

    public func localDecision() throws -> WindowDecision {
        guard goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("copy ")
        else { throw Problem.local }
        let text = Self.replacement(passage, destination)
        guard text.count <= 500 else { throw Problem.length }
        return .act(destination.id, .replace, text)
    }

    private static func replacement(_ passage: VisiblePassage, _ destination: WindowTarget) -> String {
        destination.role == "AXTextField"
            ? passage.text.split(whereSeparator: \.isNewline).joined(separator: " · ") : passage.text
    }

    public func prompt() throws -> WindowPrompt {
        try WindowPrompt(goal: goal, targets: [destination], evidence: passage.text, progress: [])
    }
}

/// Before using a hosted plan, confirm the passage still refers to the
/// reviewed window and the only offered action still has the original target.
public protocol TransferChecking: WindowDriving {
    func checkTransfer(_ transfer: PassageTransfer) async throws
    func performTransfer(_ step: WindowStep, transfer: PassageTransfer) async throws -> WindowReceipt
}
