import Foundation

public struct Receipt: Sendable {
    public let edit: Edit
    public let snapshot: Snapshot
    public let elapsed: Duration
}

/// Dispatch is serialized even across actor reentrancy. A successful API call
/// alone never counts as a completed step.
public actor Executor {
    private var busy = false
    public init() {}

    public func run(
        _ proposal: Proposal, on surface: any Surface,
        unconfirmed: @Sendable (Edit) async -> Void = { _ in },
        lease: Lease,
        verified: @Sendable (Receipt) async -> Void
    ) async throws -> Snapshot {
        guard !busy else { throw Failure.stale }
        busy = true
        defer { busy = false }
        try lease.begin()
        defer { lease.cancel() }
        try lease.check()
        var state = proposal.before
        guard try await surface.read() == state else { throw Failure.stale }
        for (index, edit) in proposal.edits.enumerated() {
            let start = ContinuousClock.now
            try lease.check()
            let next = try state.applying(edit)
            do {
                try await surface.set(edit, expecting: state, lease: lease)
            } catch Failure.uncertain {
                await unconfirmed(edit)
                throw Failure.uncertain
            }
            var observed: Snapshot
            do {
                observed = try await surface.read()
                // Wait briefly for a deferred UI update, without dispatching
                // again or accepting an unexpected intermediate state.
                for delay in [15, 35, 70, 120] where observed == state || observed.receivedFirstURL(since: state) {
                    // Stop revokes the next dispatch. Still account for the
                    // input already admitted by the operating system.
                    try await Task.sleep(for: .milliseconds(delay))
                    observed = try await surface.read()
                }
                guard observed == next || observed.receivedFirstURL(since: next) else { throw Failure.uncertain }
            } catch {
                await unconfirmed(edit)
                throw Failure.uncertain
            }
            state = observed
            await verified(Receipt(edit: edit, snapshot: observed, elapsed: start.duration(to: .now)))
            if observed.receivedFirstURL(since: next), index + 1 < proposal.edits.count {
                // Finish one admitted field, then require review of the new file.
                throw Failure.fileAssigned
            }
        }
        try lease.check()
        let final = try await surface.read()
        guard final == state || final.receivedFirstURL(since: state) else { throw Failure.stale }
        try lease.check()
        return final
    }
}
