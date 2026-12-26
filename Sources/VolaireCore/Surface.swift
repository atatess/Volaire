import Foundation
import os

/// Control IDs are local to one document. The planner never supplies an app,
/// window, coordinate, or arbitrary action name.
public struct Control: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public var value: String
    public let choices: [String]
    public let maxLength: Int
    public let multiline: Bool
    public init(_ id: String, _ label: String, _ value: String, limit: Int, choices: [String] = [], multiline: Bool = false) {
        self.id = id
        self.label = label
        self.value = value
        self.maxLength = limit
        self.choices = choices
        self.multiline = multiline
    }
}

public struct Snapshot: Equatable, Sendable {
    public let document: UUID
    /// Local review state only. Never included in a planner request.
    public let fileURL: URL?
    public var controls: [Control]

    public init(document: UUID, controls: [Control], fileURL: URL? = nil) {
        self.document = document
        self.fileURL = fileURL
        self.controls = controls
    }

    public func value(_ key: String) -> String {
        controls.first { $0.id == key }?.value ?? ""
    }

    /// Only a file assignment on the same live controls can satisfy this.
    /// Never accept a rename, a disappearing URL or a changed field.
    func receivedFirstURL(since previous: Snapshot) -> Bool {
        previous.fileURL == nil && fileURL != nil &&
            document == previous.document && controls == previous.controls
    }

    public func applying(_ edit: Edit) throws -> Snapshot {
        guard Set(controls.map(\.id)).count == controls.count,
              let index = controls.firstIndex(where: { $0.id == edit.id }) else { throw Failure.ambiguous }
        let target = controls[index]
        guard !edit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              edit.value.utf8.count <= 1024, edit.value.count <= target.maxLength,
              !edit.value.unicodeScalars.contains(where: { !(target.multiline && $0.value == 10) && (CharacterSet.controlCharacters.contains($0)
                  || CharacterSet.newlines.contains($0) || (0x202A...0x202E).contains($0.value)
                  || (0x2066...0x2069).contains($0.value)) }),
              target.choices.isEmpty || target.choices.contains(edit.value) else {
            throw Failure.invalidValue(target.label)
        }
        var next = self
        next.controls[index].value = edit.value
        return next
    }
}

public enum Failure: Error, LocalizedError, Equatable {
    case ambiguous, stale, stopped, blocked, uncertain, invalidPlan, invalidValue(String), pinned(String)
    case noPermission, missingWindow, readingFailed, unsupported, editing
    case emptyRequest, longRequest, longSource, fileAssigned
    public var errorDescription: String? {
        switch self {
        case .ambiguous: "A control is missing or ambiguous. Nothing else will be changed."
        case .stale: "The document changed. Review its current state and ask again."
        case .fileAssigned: "The app assigned a file location. The last field was verified. Send again to review the file and remaining edits."
        case .stopped: "Stopped. Check any change already in progress."
        case .blocked: "The planner could not propose a change. Check the source and pinned fields."
        case .uncertain: "Could not verify the last change. Check the target before continuing."
        case .invalidPlan: "This proposal is incomplete or outside the permitted edits."
        case .emptyRequest: "Describe the change you want to make."
        case .longRequest: "Shorten the request to 2,000 UTF-8 bytes or less."
        case .longSource: "Shorten the source text to 8,000 UTF-8 bytes or less."
        case .invalidValue(let label): "The proposed value for \(label) is empty, too long or unsupported."
        case .pinned(let label): "\(label) is protected. Unpin it to allow this change."
        case .noPermission: "To use practice, add Volaire under System Settings → Privacy & Security → Accessibility. Local preview still works."
        case .missingWindow: "The practice window is closed or unavailable."
        case .readingFailed: "Could not read a complete, unique set of controls."
        case .editing: "Finish editing in the practice window, then refresh the fields."
        case .unsupported: "Try “Title: A new headline”, “Layout: split” or a sample below."
        }
    }
}

/// A lease is single-use per group. Cancellation never waits on an AX call.
/// An event admitted before cancellation may already be in the OS input queue.
public final class Lease: Sendable {
    private enum State { case ready, executing, stopped }
    private let state = OSAllocatedUnfairLock(initialState: State.ready)
    public init() {}
    public func cancel() { state.withLock { $0 = .stopped } }
    func begin() throws {
        try state.withLock {
            guard $0 == .ready else { throw Failure.stopped }
            $0 = .executing
        }
    }
    public func check() throws {
        if Task.isCancelled || state.withLock({ $0 == .stopped }) { throw Failure.stopped }
    }
}

public protocol Surface: Sendable {
    func read() async throws -> Snapshot
    /// Re-resolve the live target and compare the entire precondition, then check
    /// the lease again at the input boundary. Once input is dispatched, any
    /// failure must be reported as .uncertain. Never retry an uncertain write.
    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) async throws
}

public actor Preview: Surface {
    private var snapshot: Snapshot
    public init(_ initial: Snapshot) { snapshot = initial }
    public func read() -> Snapshot { snapshot }
    public func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        guard snapshot == expecting else { throw Failure.stale }
        let next = try snapshot.applying(edit)
        try lease.check()
        snapshot = next
    }
}
