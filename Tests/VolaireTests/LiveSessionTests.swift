import CoreGraphics
import CoreVideo
import Foundation
import Testing
import VolaireTransport
import os
@testable import Volaire
@testable import VolaireLive

/// For stand-ins that need none of it. The app itself has no defaults, so nothing that is new gets lost on its way to the real Mac.
extension World {
    func draw(_ sketch: Sketch) async {}
    func clear() async {}
    func giveBack() {}
    var drawings: Int { get async { 0 } }
    func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect? { nil }
    func brightness(in area: CGRect) async -> Double? { nil }
    func application(_ name: String) async -> URL? { nil }
    var openable: [String: String]? { nil }
}

/// A still, blank screen that records what was done to it.
final class StillWorld: World, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(uncheckedState: (steps: [Step](), closes: 0, target: Target(app: "Fixture", role: "AXButton", names: ["Open"])))
    /// How long opening the picture takes.
    let opening: Duration
    private let log = OSAllocatedUnfairLock(initialState: [String]())
    var history: [String] { log.withLock { $0 } }

    init(opening: Duration = .zero) { self.opening = opening }
    private let picture: Frame = {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, nil, &buffer)
        return Frame(buffer: buffer!, shown: 0, number: 1, quietRows: 0)!
    }()
    var steps: [Step] { state.withLockUnchecked { $0.steps } }
    var closes: Int { state.withLockUnchecked { $0.closes } }
    func point(at target: Target) { state.withLockUnchecked { $0.target = target } }

    func open() async throws {
        if opening > .zero { try await Task.sleep(for: opening) }
        log.withLock { $0.append("open") }
    }
    func close() {
        state.withLockUnchecked { $0.closes += 1 }
        log.withLock { $0.append("close") }
    }
    func scene() async throws -> VolaireLive.Scene {
        Scene(shots: [.init(lens: Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 320, height: 200), picture: CGSize(width: 320, height: 200)), frame: picture)])
    }
    let changes = 1
    let news = 1
    let newsShown: TimeInterval = 0
    let stirred: TimeInterval = 0
    func changed(within seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(min(seconds, 0.02))) }
    func front() async -> (pid: pid_t, text: String) { (1, "Fixture") }
    let frontPID: pid_t = 1
    func hasWindow(_ pid: pid_t) -> Bool { true }
    let frontWindow: CGRect? = nil
    /// How bright the screen is where a bubble would be.
    nonisolated(unsafe) var bright: Double?
    func brightness(in area: CGRect) async -> Double? { bright }
    func reading() async throws -> Reading? { nil }
    func target(at point: CGPoint) async -> Target { state.withLockUnchecked { $0.target } }
    func raise(at point: CGPoint) async -> Bool { false }
    func newest(in area: CGRect) -> TimeInterval { 0 }
    func find(_ name: String, scrolling: Bool) async -> Found { .none }
    func command(_ path: [String]) async -> Command { .silent }
    func focus(submitting: Bool) async -> Target { Target(app: "Fixture", role: "AXTextField") }
    func selection(at point: CGPoint) async -> Target? { Target() }
    func release() {}
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        state.withLockUnchecked { $0.steps.append(step) }
        return nil
    }
}

/// Answers by the user's newest words. `slow` replies pause before their last line.
private func mind(_ replies: [String: String], slow: Duration = .zero) -> Mind {
    { request in
        let said = request.fresh.compactMap { item in
            if case .user(let parts) = item, case .text(let text)? = parts.first { text.split(separator: "\n").last.map(String.init) } else { nil }
        }
        let reply = said.lazy.reversed().compactMap { replies[$0] }.first ?? "done checked"
        return AsyncThrowingStream { sink in
            let work = Task {
                sink.yield(.call(id: UUID().uuidString))
                let lines = reply.split(separator: "\n")
                for (index, line) in lines.enumerated() {
                    if index == lines.count - 1, slow > .zero { try? await Task.sleep(for: slow) }
                    if Task.isCancelled { return }
                    sink.yield(.commands(line + "\n"))
                }
                sink.yield(.finished(LiveUsage()))
                sink.finish()
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct LiveSessionTests {
    private func session(_ mind: @escaping Mind, world: StillWorld = StillWorld(), signedIn: Bool = true, reading: TimeInterval = 0,
                         plan: FictionalPlan = FictionalPlan()) async throws -> LiveSession {
        plan.catalog = [PlanModel(id: "gpt-6.3-astra", name: "Astra"), PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        if signedIn {
            studio.signIn()
            while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
            try #require(studio.signedIn)
        }
        return LiveSession(studio: studio, world: world, mind: mind, reading: reading)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition())
    }

    @Test func picksTheNewestTerra() {
        let models = ["gpt-6.3-astra", "gpt-5.9-terra", "gpt-6.10-terra", "gpt-6.1-terra", "gpt-6.x-terra", "gpt-7-luna"]
            .map { PlanModel(id: $0, name: $0) }
        #expect(LiveModel.pick(from: models)?.id == "gpt-6.10-terra")
        #expect(LiveModel.pick(from: models.filter { !$0.id.hasSuffix("terra") })?.id == "gpt-7-luna")
        #expect(LiveModel.pick(from: [models[0]])?.id == "gpt-6.3-astra")
        #expect(LiveModel.pick(from: []) == nil)
    }

    @Test func aRequestRunsToItsAnswer() async throws {
        let world = StillWorld()
        let live = try await session(mind(["open it": "say On it\nclick 10,10 Open\ndone Opened"]), world: world)
        var changes: [Bool] = []
        live.changed = { changes.append($0) }
        live.submit("  open it ")
        #expect(live.running)
        try await until { !live.running }
        #expect(live.phase == .finished)
        #expect(live.message == "On it\n\nchecked")
        #expect(world.steps.count == 1)
        #expect(live.modelName == "Terra")
        #expect(live.notice == nil)
        #expect(changes == [true, false])
    }

    @Test func stopIsImmediateAndTheNextRequestIsNotTouchedByIt() async throws {
        let live = try await session(mind(["first": "click 10,10 Open\nclick 20,20 Open", "second": "done Second answer"], slow: .milliseconds(400)))
        live.submit("first")
        try await until { live.status.hasPrefix("Clicking") }
        live.stop()
        #expect(live.phase == .stopped)
        live.submit("second")
        #expect(live.phase == .working)
        try await until { !live.running }
        #expect(live.phase == .finished)
        #expect(live.message == "Second answer")
    }

    @Test func aRiskyStepWaitsForAYes() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let live = try await session(mind(["send it": "click 10,10 Send"]), world: world)
        var asks: [Bool] = []
        live.confirming = { asks.append($0) }
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        #expect(asks.last == true)
        #expect(world.steps.isEmpty)
        live.decide(true)
        #expect(asks.last == false)
        try await until { !live.running }
        #expect(world.steps.count == 1)
        #expect(live.phase == .finished)
    }

    @Test func theTimeLeavesOutTheWaitForAYes() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let live = try await session(mind(["send it": "click 10,10 Send", "again": "done Nothing to do"]), world: world)
        let start = Date()
        live.submit("send it")
        #expect(live.time == nil)
        try await until { if case .confirming = live.phase { true } else { false } }
        let asked = Date()
        try await Task.sleep(for: .milliseconds(300))
        let waited = Date().timeIntervalSince(asked)
        live.decide(true)
        #expect(live.time == nil)
        try await until { !live.running }
        let time = try #require(live.time)
        #expect(time > 0)
        #expect(time <= Date().timeIntervalSince(start) - waited)
        live.submit("again")
        #expect(live.time == nil)
        try await until { !live.running }
        #expect(try #require(live.time) < Date().timeIntervalSince(start) - waited)
    }

    @Test func theTimeLeavesOutTheWritingOfACorrection() async throws {
        let live = try await session(mind(["wait for it": "wait 1", "and then": "done Nothing to do"], slow: .milliseconds(200)))
        let start = Date()
        live.hold(true)
        live.submit("wait for it")
        live.hold(false)
        try await Task.sleep(for: .milliseconds(50))
        let held = Date()
        live.hold(true)
        try await Task.sleep(for: .milliseconds(600))
        live.submit("and then")
        live.hold(false)
        let writing = Date().timeIntervalSince(held)
        #expect(writing >= 0.6)
        try await until { !live.running }
        let time = try #require(live.time)
        #expect(time > 0.04)
        #expect(time <= Date().timeIntervalSince(start) - writing + 0.05)
    }

    @Test func theResultLineShowsTheTime() {
        var meter = PilotMeter()
        meter.actions = 4
        meter.input = 900
        meter.output = 100
        #expect(LivePanel.usage(meter, time: nil).hasPrefix("4 steps · "))
        #expect(LivePanel.usage(meter, time: 3.44).hasSuffix("4 s · " + LivePanel.usage(meter, time: nil)))
        #expect(LivePanel.usage(meter, time: 9.97).hasPrefix("10 s · 4 steps"))
        #expect(LivePanel.usage(meter, time: 13.2).hasPrefix("13 s · 4 steps"))
        #expect(LivePanel.usage(meter, time: 59.6).hasPrefix("1 min 0 s · 4 steps"))
        #expect(LivePanel.usage(meter, time: 125).hasPrefix("2 min 5 s · 4 steps"))
    }

    @Test func stoppingWhileAStepWaitsDoesNotRunIt() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let live = try await session(mind(["send it": "click 10,10 Send"]), world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.stop()
        live.decide(true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(world.steps.isEmpty)
        #expect(live.phase == .stopped)
    }

    @Test func escapeTwiceStops() async throws {
        let live = try await session(mind(["first": "click 10,10 Open\nclick 20,20 Open"], slow: .seconds(3)))
        live.submit("first")
        try await until { live.status.hasPrefix("Clicking") }
        live.took(.escape)
        #expect(live.running)
        live.took(.escape)
        #expect(live.phase == .stopped)
    }

    @Test func aSpokenStopDoesNotStartWork() async throws {
        let world = StillWorld()
        let live = try await session(mind([:]), world: world)
        live.submit("Stop")
        #expect(live.phase == .idle)
        #expect(!live.running)
    }

    @Test func withoutASignInNothingRuns() async throws {
        let world = StillWorld()
        let live = try await session(mind([:]), world: world, signedIn: false)
        live.submit("open it")
        try await until { !live.running }
        #expect(live.phase == .failed)
        #expect(world.steps.isEmpty)
    }

    @Test func closingThePanelEndsTheWorkAndThePicture() async throws {
        let world = StillWorld()
        let live = try await session(mind(["first": "click 10,10 Open\nclick 20,20 Open"], slow: .seconds(3)), world: world)
        live.submit("first")
        try await until { live.status.hasPrefix("Clicking") }
        live.leave()
        #expect(live.phase == .idle)
        #expect(live.message.isEmpty)
        try await until { world.closes == 1 }
        #expect(world.steps.count == 1)
    }

    @Test func aSecondClickDoesNotAnswerTheNextQuestion() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let live = try await session(mind(["send both": "click 10,10 Send\nclick 60,60 Send"]), world: world, reading: 3)
        live.submit("send both")
        try await until { if case .confirming = live.phase { true } else { false } }
        guard case .confirming(_, let first, _) = live.phase else { return }
        live.decide(true, id: first)
        #expect(live.phase == .confirming("Press “Send” in Mail?", id: first, hand: false), "Nobody can have read it yet")
        try await Task.sleep(for: .milliseconds(3020))
        live.decide(true, id: first)
        #expect(live.phase == .working)
        try await until { if case .confirming = live.phase { true } else { false } }
        live.decide(true, id: first)
        live.decide(true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(world.steps.count == 1)
        // A no is always safe.
        live.decide(false)
        try await until { !live.running }
        #expect(world.steps.count == 1)
    }

    @Test func aRequestThatNeedsASignInComesBack() async throws {
        let live = try await session(mind([:]), signedIn: false)
        var words: [String] = []
        live.returned = { words.append($0) }
        live.submit("open it")
        live.submit("and close it")
        try await until { !live.running }
        try await Task.sleep(for: .milliseconds(40))
        #expect(words == ["open it\nand close it"])
    }

    @Test func signingOutForgetsTheConversation() async throws {
        let seen = OSAllocatedUnfairLock(initialState: [Int]())
        let answer = mind(["first": "note secret\ndone First answer", "second": "done Second answer"])
        let live = try await session { request in
            seen.withLock { $0.append(request.history.count) }
            return answer(request)
        }
        live.submit("first")
        try await until { live.phase == .finished }
        live.submit("second")
        try await until { live.message == "Second answer" }
        live.signedOut()
        #expect(live.message.isEmpty && live.request.isEmpty)
        live.submit("second")
        try await until { live.phase == .finished }
        let counts = seen.withLock { $0 }
        #expect(counts.count == 3 && counts[0] == 0 && counts[1] > 0 && counts[2] == 0)
    }

    @Test func writingInThePanelPausesEvenARequestThatJustBegan() async throws {
        let world = StillWorld()
        let live = try await session(mind(["first": "click 10,10 Open"]), world: world)
        live.hold(true)
        live.submit("first")
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.steps.isEmpty)
        #expect(live.running)
        live.hold(false)
        try await until { !live.running }
    }

    @Test func aPictureThatIsStillOpeningClosesWithThePanel() async throws {
        let world = StillWorld(opening: .milliseconds(1400))
        let live = try await session(mind([:]), world: world)
        live.prepare()
        try await Task.sleep(for: .milliseconds(50))
        live.leave()
        // It opens first, and nothing may be left open after that.
        try await until { world.history.last == "close" }
    }

    @Test func thePanelsPlaceIsKnownOffTheMainThread() async {
        let place = PanelPlace()
        #expect(!place.covers(.zero))
        place.update(frame: CGRect(x: 10, y: 20, width: 100, height: 50), key: true)
        #expect(await Task.detached { place.covers(CGPoint(x: 50, y: 40)) && place.hasKeys }.value)
        #expect(!place.covers(CGPoint(x: 5, y: 40)))
    }

    /// The panel lets clicks through for a moment, so a click there reaches the app below and is the user's own.
    @Test func aClickThroughThePanelIsTheUsers() async throws {
        let place = PanelPlace()
        place.update(frame: CGRect(x: 0, y: 0, width: 440, height: 50), key: false)
        let seen = OSAllocatedUnfairLock(initialState: [Bool]())
        let desk = PanelDesk(place: place) { _ in seen.withLock { $0.append(place.clear) } }
        // `look` posts no event, so nothing happens on this Mac.
        _ = try? await desk.perform(.look(Spot(0, 0), width: 1, height: 1), at: [CGPoint(x: 100, y: 20)])
        #expect(seen.withLock { $0 } == [false, true])
        #expect(!place.clear)
    }

    /// Without it, naming an app would still wait for the model, and nothing would say so.
    @Test func thePanelKnowsWhatOpensByName() {
        #expect(PanelDesk(place: PanelPlace()) { _ in }.openable?["safari"] == "Safari")
    }

    /// Words given while the last answer is on its way.
    @Test func wordsAreNotLostWhenAnAnswerArrivesFirst() async throws {
        let sent = OSAllocatedUnfairLock(initialState: [String]())
        let live = try await session({ request in
            sent.withLock { $0.append("\(request.fresh)") }
            return AsyncThrowingStream { sink in
                let work = Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    sink.yield(.words("First answer.", final: true))
                    sink.yield(.finished(LiveUsage()))
                    sink.finish()
                }
                sink.onTermination = { _ in work.cancel() }
            }
        })
        // Volaire is the front app and needs a moment to step aside.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(300)) }
        live.submit("first")
        try await until { !sent.withLock { $0.isEmpty } }
        live.submit("and also the second")
        try await until { sent.withLock { $0.contains { $0.contains("and also the second") } } }
        try await until { !live.running }
        #expect(live.phase == .finished)
    }

    /// A code from a message is an answer like any other, but not one to keep.
    @Test func aCodeGivenAsAnAnswerIsNotKept() async throws {
        let live = try await session(mind(["fill in the form": "ask What is the login code you got by SMS?", "AB 5532": "done Filled in."]))
        let name = "code-\(UUID().uuidString)", folder = URL.temporaryDirectory.appending(path: name)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let diary = Diary(folder: folder, defaults: UserDefaults(suiteName: name)!, version: "1")
        live.diary = diary
        live.submit("fill in the form")
        try await until { live.phase == .asking }
        live.submit("AB 5532")
        try await until { live.phase == .finished }
        diary.settle()
        let text = try String(contentsOf: diary.file, encoding: .utf8)
        #expect(!text.contains("5532") && text.contains("fill in the form") && text.contains("not kept"))
    }
}
