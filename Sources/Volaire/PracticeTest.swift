import AppKit
import VolaireCore

/// Self-contained cross-process integration test. Only the practice child
/// receives input. No permission prompts, sign-in, or external data.
@MainActor enum PracticeTest {
    static func run(measure: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let (target, before) = try await PracticeAX.launch()
                do {
                    if measure {
                        try await benchmark(target, before)
                        await target.close()
                        exit(0)
                    }
                    try await exercise(target, before)
                    await target.close()
                    try await checkFocus()
                    print("PASS · cross-process AX edits, readback, pinned title, stale proposal, mid-run stop, focus refusal and replay")
                    exit(0)
                } catch {
                    await target.close()
                    throw error
                }
            } catch {
                print("Practice test unavailable or failed. \(error.localizedDescription)")
                exit(1)
            }
        }
        app.run()
    }

    /// Alternating known values removes model and app-startup time. Each
    /// sample includes the per-edit live precondition check and full readback.
    private static func benchmark(_ target: PracticeAX, _ initial: Snapshot) async throws {
        let executor = Executor()
        let update = try Practice.offline(Practice.example, source: Practice.source, before: initial, pins: [])
        let restore = initial.controls.map { Edit($0.id, $0.value) }
        var state = initial
        let durations = Samples()
        for round in 0..<20 {
            let proposal = try Proposal(before: state, edits: round.isMultiple(of: 2) ? update.edits : restore)
            guard proposal.edits.count == 5 else { throw Failure.invalidPlan }
            state = try await executor.run(proposal, on: target, lease: Lease()) { await durations.append($0.elapsed) }
        }
        let ms = await durations.values.sorted()
        guard state == initial, ms.count == 100 else { throw Failure.uncertain }
        let median = (ms[49] + ms[50]) / 2
        print(String(format: "100 verified AX field edits · median %.3f ms · p95 %.3f ms · max %.3f ms",
                     median, ms[94], ms[99]))
    }

    private actor Samples {
        private(set) var values: [Double] = []
        func append(_ elapsed: Duration) {
            let parts = elapsed.components
            values.append(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
        }
    }

    static func checkFocus() async throws {
        let (window, slide) = try await PracticeAX.launch(testFocus: true)
        do {
            let proposal = try Proposal(before: slide, edits: [Edit("metric", "99%")])
            do {
                _ = try await Executor().run(proposal, on: window, lease: Lease()) { _ in }
                throw Failure.uncertain
            } catch Failure.editing {}
            guard try await window.read() == slide else { throw Failure.uncertain }
            await window.close()
        } catch {
            await window.close()
            throw error
        }
    }

    static func exercise(_ target: PracticeAX, _ before: Snapshot) async throws {
        let executor = Executor()
        let plan = try Practice.offline(Practice.example, source: Practice.source, before: before, pins: [])
        guard plan.edits.count == 5 else { throw Failure.invalidPlan }
        let first = try await executor.run(plan, on: target, lease: Lease()) { receipt in
            print("Verified \(receipt.edit.id) in \(receipt.elapsed)")
        }
        let change = try Practice.offline(Practice.revision, source: Practice.source, before: first, pins: ["title"])
        let stopped = Lease()
        stopped.cancel()
        do {
            _ = try await executor.run(change, on: target, lease: stopped) { _ in }
            throw Failure.uncertain
        } catch Failure.stopped {}
        guard try await target.read() == first else { throw Failure.uncertain }
        let final = try await executor.run(change, on: target, lease: Lease()) { _ in }
        guard final.value("title") == first.value("title"), final.value("metric") == "+17 pts" else {
            throw Failure.uncertain
        }
        do {
            _ = try await executor.run(plan, on: target, lease: Lease()) { _ in }
            throw Failure.uncertain
        } catch Failure.stale {}
        guard try await target.read() == final else { throw Failure.uncertain }

        let restore = try Proposal(before: final, edits: Practice.initial.map {
            Edit($0.id, $0.id == "title" ? "A quarter of growth" : $0.value)
        })
        let stopAfterFirst = Lease()
        do {
            _ = try await executor.run(restore, on: target, lease: stopAfterFirst) { _ in stopAfterFirst.cancel() }
            throw Failure.uncertain
        } catch Failure.stopped {}
        let partial = try await target.read()
        guard partial == (try final.applying(restore.edits[0])) else { throw Failure.uncertain }
        let remaining = try Proposal(before: partial, edits: Array(restore.edits.dropFirst()), pins: ["title"])
        let reset = try await executor.run(remaining, on: target, lease: Lease()) { _ in }
        // Captured from a blind synthetic task. Replay exercises decoding
        // and live field binding without making a model request.
        let response = #"{"edits":[{"id":"metric","value":"+25%"},{"id":"detail","value":"Active pass holders rose from 12,000 in Q3 to 15,000 in Q4."},{"id":"credit","value":"Alba Transit Q4 report"},{"id":"layout","value":"split"}]}"#
        let proposal = try Planner.decode(response, before: reset, pins: ["title"])
        let revised = try await executor.run(proposal, on: target, lease: Lease()) { _ in }
        guard revised.value("title") == "A quarter of growth", revised.value("metric") == "+25%",
              revised.value("layout") == "split", revised.value("credit") == "Alba Transit Q4 report",
              revised.value("detail") == "Active pass holders rose from 12,000 in Q3 to 15,000 in Q4." else {
            throw Failure.uncertain
        }
    }
}
