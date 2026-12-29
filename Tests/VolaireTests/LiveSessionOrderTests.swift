import CoreGraphics
import CoreVideo
import Foundation
import Testing
import VolaireTransport
import os
@testable import Volaire
@testable import VolaireLive

private final class QuietWorld: World, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(uncheckedState: [Step]())
    private let picture: Frame = {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, nil, &buffer)
        return Frame(buffer: buffer!, shown: 0, number: 1, quietRows: 0)!
    }()
    var steps: [Step] { state.withLockUnchecked { $0 } }
    func open() async throws {}
    func close() {}
    func scene() async throws -> VolaireLive.Scene {
        Scene(shots: [.init(lens: Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 320, height: 200), picture: CGSize(width: 320, height: 200)), frame: picture)])
    }
    let changes = 1, news = 1
    let newsShown: TimeInterval = 0
    let stirred: TimeInterval = 0
    func changed(within seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(min(seconds, 0.02))) }
    func front() async -> (pid: pid_t, text: String) { (1, "Fixture") }
    let frontPID: pid_t = 1
    func hasWindow(_ pid: pid_t) -> Bool { true }
    let frontWindow: CGRect? = nil
    func reading() async throws -> Reading? { nil }
    func target(at point: CGPoint) async -> Target { Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: point.x < 100 ? ["Open"] : ["Send"]) }
    func raise(at point: CGPoint) async -> Bool { false }
    func newest(in area: CGRect) -> TimeInterval { 0 }
    func find(_ name: String, scrolling: Bool) async -> Found { .none }
    func command(_ path: [String]) async -> Command { .silent }
    func focus(submitting: Bool) async -> Target { Target(app: "Fixture", role: "AXTextField") }
    func selection(at point: CGPoint) async -> Target? { Target() }
    func release() {}
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? { state.withLockUnchecked { $0.append(step) }; return nil }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct LiveSessionOrderTests {
    /// New words arrive in the moment in which the last answer is being reported.
    @Test func newWordsAreNotEndedByTheLastAnswer() async throws {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        let count = OSAllocatedUnfairLock(initialState: 0), world = QuietWorld()
        let live = LiveSession(studio: studio, world: world, mind: { _ in
            let n = count.withLock { $0 += 1; return $0 }
            return AsyncThrowingStream { sink in
                if n == 1 { sink.yield(.words("First answer.", final: true)) } else {
                    sink.yield(.call(id: "c\(n)")); sink.yield(.commands("click 10,10 Open\nclick 200,10 Send\n"))
                }
                sink.yield(.finished(LiveUsage()))
                sink.finish()
            }
        }, reading: 0)
        let reached = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        // Stretches the moment between the end of the reply and the report about it.
        live.trace = { kind, _ in if kind == "done" { reached.signal(); goOn.wait() } }
        live.submit("first")
        await withCheckedContinuation { done in DispatchQueue.global().async { reached.wait(); done.resume() } }
        live.submit("now send it")
        try await Task.sleep(for: .milliseconds(150))
        goOn.signal()
        var asking: Bool { if case .confirming = live.phase { true } else { false } }
        for _ in 0..<4000 where !asking { try await Task.sleep(for: .milliseconds(2)) }
        #expect(asking, "the panel says \(live.phase) “\(live.message)”, running \(live.running), requests \(count.withLock { $0 }), steps done \(world.steps.count)")
        live.stop()
    }
}
