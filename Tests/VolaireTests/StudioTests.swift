import Foundation
import Testing
import VolaireCore
@testable import Volaire

private actor InterruptedSurface: Surface {
    private var current: Snapshot
    private let manual: Edit
    private(set) var writes = 0
    init(_ initial: Snapshot, manual: Edit) { current = initial; self.manual = manual }
    func read() -> Snapshot { current }
    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        try lease.check()
        guard current == expecting else { throw Failure.stale }
        writes += 1
        current = try current.applying(edit)
        if writes == 1 { current = try current.applying(manual) }
    }
}

/// Deliver Stop after dispatch and before the first (stale) observation.
/// Only the second readback can confirm this edit.
private actor DelayedSurface: Surface {
    private var current: Snapshot
    private var pending: Edit?
    private var observedOld = false
    private var stop: (@MainActor @Sendable () -> Void)?
    private(set) var writes = 0
    init(_ initial: Snapshot) { current = initial }
    func onDispatch(_ handler: @escaping @MainActor @Sendable () -> Void) { stop = handler }
    func read() throws -> Snapshot {
        if let pending {
            if observedOld {
                current = try current.applying(pending)
                self.pending = nil
            } else { observedOld = true }
        }
        return current
    }
    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) async throws {
        try lease.check()
        guard current == expecting else { throw Failure.stale }
        writes += 1
        pending = edit
        await stop?()
    }
}

@Suite @MainActor struct StudioTests {
    private func settled(_ studio: Studio) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while studio.pending, ContinuousClock.now < deadline { await Task.yield() }
        try #require(!studio.pending)
    }

    @Test func stopDuringAnEditFinishesOnlyItsPendingReadback() async throws {
        let first = Snapshot(document: UUID(), controls: Practice.initial)
        let surface = DelayedSurface(first)
        let studio = Studio(first: first, surface: surface)
        await surface.onDispatch { [weak studio] in studio?.stop() }
        studio.run()
        try await settled(studio)
        #expect(studio.needsRefresh)
        #expect(studio.error == Failure.stopped.localizedDescription)
        #expect(studio.snapshot.value("title") == "More riders are coming back")
        #expect(studio.snapshot.value("metric") == "41%")
        #expect(await surface.writes == 1)
        studio.refresh()
        try await settled(studio)
        #expect(studio.pins.isEmpty && !studio.needsRefresh)
    }

    @Test func refreshProtectsOnlyTheManualChange() async throws {
        let first = Snapshot(document: UUID(), controls: Practice.initial)
        let surface = InterruptedSurface(first, manual: Edit("title", "Mine"))
        let studio = Studio(first: first, surface: surface)
        studio.goal = Practice.revision
        studio.run()
        try await settled(studio)
        #expect(studio.needsRefresh)
        #expect(studio.error == Failure.uncertain.localizedDescription)
        #expect(await surface.writes == 1)
        studio.run()
        #expect(!studio.pending)
        studio.refresh()
        try await settled(studio)
        #expect(!studio.needsRefresh)
        #expect(studio.snapshot.value("metric") == "+17 pts")
        #expect(studio.pins == ["title"])
        studio.goal = Practice.example
        studio.run()
        try await settled(studio)
        #expect(studio.error == nil)
        #expect(studio.snapshot.value("title") == "Mine")
        #expect(studio.snapshot.value("metric") == "58%")
    }

    @Test func aDifferentValueInTheAttemptedFieldStillGetsProtected() async throws {
        let first = Snapshot(document: UUID(), controls: Practice.initial)
        let surface = InterruptedSurface(first, manual: Edit("metric", "Mine"))
        let studio = Studio(first: first, surface: surface)
        studio.goal = Practice.revision
        studio.run()
        try await settled(studio)
        studio.refresh()
        try await settled(studio)
        #expect(studio.pins == ["metric"])
        studio.goal = Practice.example
        studio.run()
        try await settled(studio)
        #expect(studio.error == Failure.pinned("Metric").localizedDescription)
        #expect(await surface.writes == 1)
    }

    @Test func signInIsNeverAutomaticAndStopRevokesApproval() async throws {
        let studio = Studio()
        let first = studio.snapshot
        studio.engine = .hosted
        studio.run()
        #expect(studio.page == .account && !studio.pending && !studio.signedIn)
        let plan = try Proposal(before: first, edits: [Edit("title", "Never apply")])
        let item = Approval(content: .apply(plan))
        studio.approval = item
        studio.stop()
        studio.approve(item, usage: .includedOnly)
        #expect(studio.snapshot == first && !studio.locked)
    }

    @Test func staleApprovalCannotChangeAManualEdit() async throws {
        let first = Snapshot(document: UUID(), controls: Practice.initial)
        let preview = Preview(first)
        let studio = Studio(first: first, surface: preview)
        let plan = try Proposal(before: first, edits: [Edit("title", "Discard")])
        let item = Approval(content: .apply(plan))
        studio.approval = item
        try await preview.set(Edit("title", "Keep"), expecting: first, lease: Lease())
        studio.approve(item, usage: .includedOnly)
        try await settled(studio)
        #expect(studio.error == Failure.stale.localizedDescription)
        #expect(studio.pins == ["title"])
        #expect(await preview.read().value("title") == "Keep")
    }

    @Test func changingTheSourcePreservesTheUsersRequest() {
        let studio = Studio()
        studio.useSource("Example")
        #expect(studio.goal.isEmpty)
        studio.goal = "Compare riders across quarters"
        studio.useSource("Better example")
        #expect(studio.source == "Better example")
        #expect(studio.goal == "Compare riders across quarters")
    }

    @Test func presetRespectsPinnedClaimAndResetClearsPins() async throws {
        let studio = Studio()
        let before = studio.snapshot
        studio.pin("metric")
        studio.run()
        try await settled(studio)
        #expect(studio.snapshot == before)
        #expect(studio.error == Failure.pinned("Metric").localizedDescription)
        studio.resetPreview()
        #expect(studio.pins.isEmpty && studio.snapshot.document != before.document)
        studio.run()
        try await settled(studio)
        #expect(studio.snapshot.value("metric") == "58%")
        #expect(studio.error == nil)
    }
}
