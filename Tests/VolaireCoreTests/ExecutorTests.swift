import Foundation
import Testing
import VolaireCore

private actor Journal {
    private(set) var receipts: [Receipt] = []
    func record(_ receipt: Receipt) { receipts.append(receipt) }
}

/// Inject one event at a particular I/O boundary so races never rely on sleeps.
private actor ScriptedSurface: Surface {
    enum Event: Sendable {
        case refuse, ignore, delayed, changeAnotherField, loseReadback, stopAfterWrite
    }

    private(set) var state: Snapshot
    private(set) var attempts: [Edit] = []
    private(set) var reads = 0
    private let events: [Int: Event]
    private let onRead: @Sendable (Int) -> Void

    init(_ state: Snapshot, events: [Int: Event] = [:], onRead: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.state = state
        self.events = events
        self.onRead = onRead
    }

    func read() throws -> Snapshot {
        reads += 1
        onRead(reads)
        if events[attempts.count] == .delayed, reads == 3, let edit = attempts.last { state = try state.applying(edit) }
        if events[attempts.count] == .loseReadback { throw Failure.readingFailed }
        return state
    }

    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        attempts.append(edit)
        guard state == expecting else { throw Failure.stale }
        try lease.check()
        let event = events[attempts.count]
        if event == .refuse { throw Failure.noPermission }
        if event == .ignore || event == .delayed { return }
        state = try state.applying(edit)
        if event == .changeAnotherField { state = try state.applying(Edit("title", "Manual change")) }
        if event == .stopAfterWrite { lease.cancel() }
    }
}

@Suite struct ExecutorTests {
    private let slide = Snapshot(document: UUID(), controls: Practice.initial)
    private let edits = [Edit("metric", "58%"), Edit("layout", "split"), Edit("credit", "Q3")]

    @Test func delayedReadbackDoesNotDispatchTwice() async throws {
        let surface = ScriptedSurface(slide, events: [1: .delayed])
        let proposal = try Proposal(before: slide, edits: [edits[0]])
        let result = try await Executor().run(proposal, on: surface, lease: Lease()) { _ in }
        #expect(result.value("metric") == "58%")
        #expect(await surface.attempts == [edits[0]])
    }

    @Test func stopWaitsForDelayedReadbackButDoesNotDispatchAgain() async throws {
        let lease = Lease()
        let surface = ScriptedSurface(slide, events: [1: .delayed]) { if $0 == 2 { lease.cancel() } }
        let proposal = try Proposal(before: slide, edits: edits)
        let journal = Journal()
        await #expect(throws: Failure.stopped) {
            try await Executor().run(proposal, on: surface, lease: lease) { await journal.record($0) }
        }
        #expect(await journal.receipts.map(\.edit) == [edits[0]])
        #expect(await surface.attempts == [edits[0]])
    }

    @Test func verifiesEveryIntermediateStateAndSkipsUnchangedFields() async throws {
        let same = Edit("title", slide.value("title"))
        let plan = try Proposal(before: slide, edits: [same] + edits, pins: ["title"])
        let surface = ScriptedSurface(slide)
        let journal = Journal()
        let result = try await Executor().run(plan, on: surface, lease: Lease()) { await journal.record($0) }

        var expected = slide
        var states = [Snapshot]()
        for (index, value) in [(1, "58%"), (4, "split"), (3, "Q3")] {
            expected.controls[index].value = value
            states.append(expected)
        }
        let receipts = await journal.receipts
        #expect(receipts.map(\.edit) == edits)
        #expect(receipts.map(\.snapshot) == states)
        #expect(receipts.allSatisfy { $0.elapsed >= .zero })
        #expect(await surface.attempts == edits)
        #expect(await surface.reads == 1 + edits.count + 1)
        #expect(result == expected)
    }

    @Test func staleDocumentContentOrSchemaBlocksEvenTheFirstWrite() async throws {
        let plan = try Proposal(before: slide, edits: edits)
        let copy = Snapshot(document: UUID(), controls: slide.controls)
        var renamed = slide
        renamed.controls[0] = Control("title", "Heading", slide.value("title"), limit: 58)
        let manual = try slide.applying(Edit("title", "Human title"))
        for current in [copy, manual, renamed] {
            let surface = ScriptedSurface(current)
            await #expect(throws: Failure.stale) {
                try await Executor().run(plan, on: surface, lease: Lease()) { _ in Issue.record("Unexpected receipt") }
            }
            #expect(await surface.attempts.isEmpty)
            #expect(await surface.state == current)
        }
    }

    @Test func unreadablePreflightPropagatesItsCauseWithoutAttemptingAWrite() async throws {
        let plan = try Proposal(before: slide, edits: edits)
        let surface = ScriptedSurface(slide, events: [0: .loseReadback])
        await #expect(throws: Failure.readingFailed) {
            try await Executor().run(plan, on: surface, lease: Lease()) { _ in Issue.record("Unexpected receipt") }
        }
        #expect(await surface.attempts.isEmpty)
        #expect(await surface.reads == 1)
    }

    @Test func noOpStillVerifiesTheDocumentWithoutIssuingAReceipt() async throws {
        let plan = try Proposal(before: slide, edits: [Edit("title", slide.value("title"))], pins: ["title"])
        let surface = ScriptedSurface(slide)
        let result = try await Executor().run(plan, on: surface, lease: Lease()) { _ in
            Issue.record("Unchanged field reported as a new effect")
        }
        #expect(result == slide)
        #expect(await surface.attempts.isEmpty)
        let other = Preview(Snapshot(document: UUID(), controls: slide.controls))
        await #expect(throws: Failure.stale) {
            try await Executor().run(plan, on: other, lease: Lease()) { _ in Issue.record("Unexpected receipt") }
        }
    }

    @Test(arguments: [
        (ScriptedSurface.Event.refuse, Failure.noPermission),
        (.ignore, .uncertain), (.changeAnotherField, .uncertain), (.loseReadback, .uncertain),
    ])
    fileprivate func partialFailureNeverRetriesOrReportsUnverifiedWork(
        _ event: ScriptedSurface.Event, _ failure: Failure
    ) async throws {
        let plan = try Proposal(before: slide, edits: edits, pins: ["title"])
        let surface = ScriptedSurface(slide, events: [2: event])
        let journal = Journal()
        let lease = Lease()
        await #expect(throws: failure) {
            try await Executor().run(plan, on: surface, lease: lease) { await journal.record($0) }
        }
        #expect(throws: Failure.stopped) { try lease.check() }
        let first = try slide.applying(edits[0])
        #expect(await journal.receipts.map(\.snapshot) == [first])
        #expect(await surface.attempts == Array(edits.prefix(2)))
        #expect(await surface.reads == (event == .refuse ? 2 : event == .ignore ? 7 : 3))
        var residual = first
        if event == .loseReadback || event == .changeAnotherField { residual = try first.applying(edits[1]) }
        if event == .changeAnotherField { residual = try residual.applying(Edit("title", "Manual change")) }
        #expect(await surface.state == residual)
    }

    @Test func manualTakeoverBetweenWritesPreservesBothEarlierWorkAndHumanEdit() async throws {
        let plan = try Proposal(before: slide, edits: edits, pins: ["title"])
        let preview = Preview(slide)
        let executor = Executor()
        let manual = Edit("title", "Human title")
        let first = try slide.applying(edits[0])
        await #expect(throws: Failure.stale) {
            try await executor.run(plan, on: preview, lease: Lease()) { receipt in
                #expect(receipt.snapshot == first)
                do { try await preview.set(manual, expecting: first, lease: Lease()) }
                catch { Issue.record(error) }
            }
        }
        let current = try first.applying(manual)
        #expect(await preview.read() == current)
        let revised = try Proposal(before: current, edits: [edits[1]], pins: ["title"])
        let result = try await executor.run(revised, on: preview, lease: Lease()) { _ in }
        #expect(result.value("title") == manual.value)
        #expect(result.value("layout") == "split")
    }

    @Test func manualChangeDuringLastCallbackInvalidatesCompletion() async throws {
        let plan = try Proposal(before: slide, edits: [edits[0]], pins: ["title"])
        let preview = Preview(slide)
        let manual = Edit("title", "Human title")
        let verified = try slide.applying(edits[0])
        await #expect(throws: Failure.stale) {
            try await Executor().run(plan, on: preview, lease: Lease()) { receipt in
                #expect(receipt.snapshot == verified)
                do { try await preview.set(manual, expecting: verified, lease: Lease()) }
                catch { Issue.record(error) }
            }
        }
        let actual = try verified.applying(manual)
        #expect(await preview.read() == actual)
    }

    @Test func stopBeforeOrDuringPreflightBlocksDispatch() async throws {
        let plan = try Proposal(before: slide, edits: edits)
        for cancelEarly in [true, false] {
            let lease = Lease()
            if cancelEarly { lease.cancel() }
            let surface = ScriptedSurface(slide) { _ in lease.cancel() }
            await #expect(throws: Failure.stopped) {
                try await Executor().run(plan, on: surface, lease: lease) { _ in Issue.record("Unexpected receipt") }
            }
            #expect(await surface.reads == (cancelEarly ? 0 : 1))
            #expect(await surface.attempts.isEmpty)
            let preview = Preview(slide)
            await #expect(throws: Failure.stopped) {
                try await preview.set(edits[0], expecting: slide, lease: lease)
            }
            #expect(await preview.read() == slide)
        }
    }

    @Test(arguments: [1, 3])
    func stopAfterDispatchReconcilesTheInFlightEditWithoutClaimingCompletion(_ stopAt: Int) async throws {
        let plan = try Proposal(before: slide, edits: edits)
        let surface = ScriptedSurface(slide, events: [stopAt: .stopAfterWrite])
        let journal = Journal()
        await #expect(throws: Failure.stopped) {
            try await Executor().run(plan, on: surface, lease: Lease()) { await journal.record($0) }
        }
        let admitted = Array(edits.prefix(stopAt))
        #expect(await surface.attempts == admitted)
        #expect(await journal.receipts.map(\.edit) == admitted)
        #expect(await surface.reads == stopAt + 1)
    }

    @Test func taskCancellationAloneAlsoRevokesDispatch() async throws {
        let plan = try Proposal(before: slide, edits: edits)
        let surface = ScriptedSurface(slide)
        let lease = Lease()
        let task = Task {
            try await Executor().run(plan, on: surface, lease: lease) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: Failure.stopped) { try await task.value }
        #expect(await surface.attempts == [edits[0]])
    }

    @Test func stopDuringFinalReadPreventsSuccessEvenWhenTheEffectWasVerified() async throws {
        let plan = try Proposal(before: slide, edits: [edits[0]])
        let lease = Lease()
        let surface = ScriptedSurface(slide) { read in
            if read == 3 { lease.cancel() }
        }
        let journal = Journal()
        await #expect(throws: Failure.stopped) {
            try await Executor().run(plan, on: surface, lease: lease) { await journal.record($0) }
        }
        #expect(await journal.receipts.map(\.edit) == plan.edits)
        #expect(await surface.attempts == plan.edits)
    }

    @Test func reentrantExecutionIsRejectedUntilVerificationReturns() async throws {
        let plan = try Proposal(before: slide, edits: [edits[0]])
        let executor = Executor()
        let other = ScriptedSurface(slide)
        let result = try await executor.run(plan, on: Preview(slide), lease: Lease()) { _ in
            await #expect(throws: Failure.stale) {
                try await executor.run(plan, on: other, lease: Lease()) { _ in }
            }
        }
        #expect(await other.reads == 0)
        let subsequent = try await executor.run(plan, on: other, lease: Lease()) { _ in }
        #expect(subsequent == result)
    }

    @Test func leaseCannotBeReusedByAnotherExecutorDuringOrAfterItsGroup() async throws {
        let plan = try Proposal(before: slide, edits: [edits[0]])
        let lease = Lease()
        let other = ScriptedSurface(slide)
        _ = try await Executor().run(plan, on: Preview(slide), lease: lease) { _ in
            await #expect(throws: Failure.stopped) {
                try await Executor().run(plan, on: other, lease: lease) { _ in }
            }
        }
        await #expect(throws: Failure.stopped) {
            try await Executor().run(plan, on: other, lease: lease) { _ in }
        }
        #expect(await other.reads == 0)
        #expect(await other.attempts.isEmpty)
    }

    @Test func competingWritersCannotBothCommitAgainstOneSnapshot() async throws {
        let preview = Preview(slide)
        let winners = await withTaskGroup(of: Edit?.self) { group in
            for edit in edits {
                group.addTask {
                    do {
                        try await preview.set(edit, expecting: slide, lease: Lease())
                        return edit
                    } catch Failure.stale { return nil }
                    catch {
                        Issue.record(error)
                        return nil
                    }
                }
            }
            var committed = [Edit]()
            for await case let edit? in group { committed.append(edit) }
            return committed
        }
        try #require(winners.count == 1)
        let expected = try slide.applying(winners[0])
        #expect(await preview.read() == expected)
    }
}
