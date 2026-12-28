import CoreGraphics
import CoreVideo
import Foundation
import os
@testable import VolaireLive
@testable import VolaireTransport

func frame(width: Int = 320, height: Int = 200, number: Int = 1, quietRows: Int = 0, shown: TimeInterval = 0,
           fill: UInt32 = 0xFF20_2020, paint: [(CGRect, UInt32)] = []) -> Frame {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    let pixels = buffer!
    CVPixelBufferLockBaseAddress(pixels, [])
    let stride = CVPixelBufferGetBytesPerRow(pixels)
    let base = CVPixelBufferGetBaseAddress(pixels)!
    for y in 0..<height {
        let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
        for x in 0..<width {
            row[x] = paint.last { $0.0.contains(CGPoint(x: x, y: y)) }?.1 ?? fill
        }
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    return Frame(buffer: pixels, shown: shown, number: number, quietRows: quietRows)!
}

/// For stand-ins that need no names.
extension World {
    func newest(in area: CGRect) -> TimeInterval { newsShown }
    func find(_ name: String, scrolling: Bool) async -> Found { .none }
    func command(_ path: [String]) async -> Command { .silent }
    func draw(_ sketch: Sketch) async {}
    func clear() async {}
    func giveBack() {}
    var drawings: Int { get async { 0 } }
    func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect? { nil }
    func brightness(in area: CGRect) async -> Double? { nil }
    func application(_ name: String) async -> URL? { nil }
    var openable: [String: String]? { nil }
}

/// A scripted Mac. Every performed step can repaint the screen.
final class FakeWorld: World, @unchecked Sendable {
    struct State {
        var frame = VolaireLiveTests.frame()
        var news = 1
        var newsShown: TimeInterval = 0
        /// Until this moment the front window keeps changing its size, and then its title.
        var opensUntil: TimeInterval = 0
        var steps: [Step] = []
        var points: [[CGPoint]] = []
        var times: [TimeInterval] = []
        var target = Target(app: "Fixture", bundle: "test.fixture", role: "AXButton", names: ["Open"])
        /// What stands somewhere in particular, before `target` is asked.
        var places: [(area: CGRect, target: Target)] = []
        /// How often Volaire asked what is somewhere, and what happens right after such a look.
        var looks = 0, whenLooked: (@Sendable (Int, FakeWorld) -> Void)?
        /// How long each look takes, and whether it first gets what was found last, if that covers the place as well. Chrome does the latter.
        var lateLook: Duration?, remembers = false, lastFound: (area: CGRect, target: Target)?
        var focus = Target(app: "Fixture", bundle: "test.fixture", role: "AXTextField")
        var selection: Target? = Target()
        var front: pid_t = 100
        var app = "Fixture"
        var title = "Window"
        var releases = 0
        /// How many steps had run each time the pointer went back to the user.
        var returns: [Int] = []
        var opens = 0
        var fails: HandsIssue?
        var refusal: SightIssue?
        /// Runs after each step. By default every step visibly changes the screen.
        var after: (@Sendable (Step, FakeWorld) -> Void)? = { _, world in world.repaint() }
        var delay: Duration?
        /// How long it takes to learn what is in front, and where an app is.
        var lateFront: Duration?, lateApplication: Duration?, frontsAsked = 0, applicationsAsked = 0
        /// What happens when Volaire brings the window under the pointer to the front. Nil when nothing there needs it.
        var raised: (@Sendable (FakeWorld) -> Void)?
        var raises = 0
        /// Runs when Volaire asks what has the keyboard.
        var whenAsked: (@Sendable (FakeWorld) -> Void)?
        /// The apps that open without the model.
        var openable: [String: String]?
        /// Where the app is that an `open` step would start.
        var application: URL?
        /// The app an `open` step brings forward.
        var opened: pid_t?
        var hasWindow = true
        var window: CGRect?
        /// Something moves outside the front window. Only `newest(in:)` can tell.
        var elsewhere = false
        /// What the app in front has under a name. Each search takes the next answer, and the last one stays.
        var names: [String: [Found]] = [:]
        var commands: [[String]: Command] = [:]
        var searches: [String] = []
        var reading: Reading? = Reading(place: "Fixture — Window", lines: ["One", "Two"])
    }
    let lock = OSAllocatedUnfairLock(uncheckedState: State())
    let lens = Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 640, height: 400), picture: CGSize(width: 320, height: 200))

    var state: State { lock.withLockUnchecked { $0 } }
    func set(_ change: (inout State) -> Void) { lock.withLockUnchecked { change(&$0) } }

    func repaint(_ paint: [(CGRect, UInt32)] = []) {
        let number = state.news + 1
        let next = VolaireLiveTests.frame(number: number, fill: 0xFF20_2020 &+ UInt32(number), paint: paint)
        set { $0.news = number; $0.frame = next; $0.newsShown = hostTime() }
    }

    func open() async throws {
        set { $0.opens += 1 }
        if let refusal = state.refusal { throw refusal }
    }
    func close() {}
    func scene() async throws -> Scene { Scene(shots: [.init(lens: lens, frame: state.frame)]) }
    var changes: Int { state.news }
    var news: Int { state.news }
    var newsShown: TimeInterval { state.newsShown }
    var stirred: TimeInterval { min(hostTime(), state.opensUntil) }
    func newest(in area: CGRect) -> TimeInterval { state.elsewhere ? 0 : state.newsShown }
    func find(_ name: String, scrolling: Bool) async -> Found {
        lock.withLockUnchecked { state in
            state.searches.append(scrolling ? name : name + " again")
            guard var answers = state.names[name], let next = answers.first else { return .none }
            if answers.count > 1 { answers.removeFirst(); state.names[name] = answers }
            return next
        }
    }
    func command(_ path: [String]) async -> Command { state.commands[path] ?? .missing(path.last ?? "", among: ["New", "Close"]) }
    func changed(within seconds: TimeInterval) async {
        let before = news, end = hostTime() + seconds
        while news == before, hostTime() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
    }
    func front() async -> (pid: pid_t, text: String) {
        set { $0.frontsAsked += 1 }
        if let late = state.lateFront { try? await Task.sleep(for: late) }
        return (state.front, state.app + " — " + (state.opensUntil > hostTime() ? "Opening" : state.title))
    }
    var frontPID: pid_t { state.front }
    func hasWindow(_ pid: pid_t) -> Bool { state.hasWindow }
    var frontWindow: CGRect? { state.window }
    func reading() async throws -> Reading? { state.reading }
    func target(at point: CGPoint) async -> Target {
        let (target, asked, then, late) = lock.withLockUnchecked { state in
            state.looks += 1
            let found = state.places.first { $0.area.contains(point) } ?? (CGRect.zero, state.target)
            let answer = if state.remembers, let last = state.lastFound, last.area.contains(point) { last } else { found }
            state.lastFound = found
            return (answer.target, state.looks, state.whenLooked, state.lateLook)
        }
        if let late { try? await Task.sleep(for: late) }
        // As long as macOS waits for an app that does not answer.
        if target.unread { try? await Task.sleep(for: .milliseconds(350)) }
        then?(asked, self)
        return target
    }
    func raise(at point: CGPoint) async -> Bool { guard let raised = state.raised else { return false }; set { $0.raises += 1 }; raised(self); return true }
    func focus(submitting: Bool) async -> Target { state.whenAsked?(self); return state.focus }
    func selection(at point: CGPoint) async -> Target? { state.selection }
    func application(_ name: String) async -> URL? {
        set { $0.applicationsAsked += 1 }
        if let late = state.lateApplication { try? await Task.sleep(for: late) }
        return state.application
    }
    var openable: [String: String]? { state.openable }
    func release() { set { $0.releases += 1 } }
    func giveBack() { set { $0.returns.append($0.steps.count) } }
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        if let fails = state.fails {
            if let delay = state.delay { try await Task.sleep(for: delay) }
            throw fails
        }
        if let delay = state.delay { try await Task.sleep(for: delay) }
        set { $0.steps.append(step); $0.points.append(points); $0.times.append(hostTime()) }
        state.after?(step, self)
        if case .open = step { return state.opened }
        return nil
    }
}

/// Replies from a list and records every request.
final class FakeMind: @unchecked Sendable {
    /// `text` is written into a call, `note` and `answer` are the model's own words.
    /// `until` holds the reply back for something the test does, however slow the Mac is.
    enum Part { case text(String), note(String), answer(String), pause(Duration), until(@Sendable () -> Bool), search, fail(PlanError) }
    private let lock = OSAllocatedUnfairLock(uncheckedState: (replies: [[Part]](), requests: [LiveRequest](), usage: LiveUsage()))

    convenience init(_ replies: [Part]..., usage: LiveUsage = LiveUsage()) { self.init(replies, usage: usage) }
    init(_ replies: [[Part]], usage: LiveUsage = LiveUsage()) { lock.withLockUnchecked { $0.replies = replies; $0.usage = usage } }

    var requests: [LiveRequest] { lock.withLockUnchecked { $0.requests } }
    func text(_ index: Int) -> String {
        // On a busy Mac a test can get here before the request. It then fails, but takes no other test with it.
        guard requests.indices.contains(index) else { return "" }
        return requests[index].fresh.flatMap(\.parts).compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }
    /// The user's own words in this request, as separate messages.
    func words(_ index: Int) -> [String] {
        guard requests.indices.contains(index) else { return [] }
        return requests[index].fresh.compactMap { item in
            guard case .user(let parts) = item, case .text(let text)? = parts.first, !text.hasPrefix("The Mac now") else { return nil }
            return text
        }
    }
    func jpegs(_ index: Int) -> [Data] { requests[index].fresh.flatMap(\.parts).compactMap { if case .jpeg(let data) = $0 { data } else { nil } } }
    func pictures(_ index: Int) -> Int {
        requests[index].fresh.flatMap(\.parts).filter { if case .jpeg = $0 { true } else { false } }.count
    }

    var mind: Mind {
        { [lock] request in
            let (parts, usage, number) = lock.withLockUnchecked { state in
                state.requests.append(request)
                return (state.replies.isEmpty ? [Part.text("done nothing left")] : state.replies.removeFirst(), state.usage, state.requests.count)
            }
            return AsyncThrowingStream { sink in
                let work = Task {
                    var called = false
                    for part in parts {
                        switch part {
                        case .text(let text):
                            if !called { sink.yield(.call(id: "call-\(number)")) }
                            called = true
                            sink.yield(.commands(text))
                        case .note(let text): sink.yield(.words(text, final: false))
                        case .answer(let text): sink.yield(.words(text, final: true))
                        case .search: sink.yield(.searching)
                        case .pause(let time): try? await Task.sleep(for: time)
                        case .until(let happened): _ = await eventually { happened() }
                        case .fail(let error): sink.finish(throwing: error); return
                        }
                        if Task.isCancelled { return }
                    }
                    sink.yield(.finished(usage))
                    sink.finish()
                }
                sink.onTermination = { _ in work.cancel() }
            }
        }
    }
}

final class Log: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(uncheckedState: [PilotEvent]())
    var events: [PilotEvent] { lock.withLockUnchecked { $0 } }
    var add: @Sendable (PilotEvent) -> Void { { [lock] event in lock.withLockUnchecked { $0.append(event) } } }

    func has(_ event: PilotEvent) -> Bool { events.contains(event) }
    var ended: Bool {
        events.contains { switch $0 { case .finished, .stopped, .failed, .asked: true; default: false } }
    }
    var finished: String? { events.compactMap { if case .finished(let text) = $0 { text } else { nil } }.last }
    var failure: String? { events.compactMap { if case .failed(let text) = $0 { text } else { nil } }.last }
    var question: String? { questions.last?.text }
    var questions: [(text: String, id: Int)] { events.compactMap { if case .confirm(let text, let id, _) = $0 { (text, id) } else { nil } } }
}

func eventually(_ seconds: Double = 4, _ condition: @Sendable () async -> Bool) async -> Bool {
    let end = hostTime() + seconds
    while hostTime() < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(4))
    }
    return await condition()
}

/// Takes half a second to say what is at a point. `hangs` when it does not notice that nobody waits any more.
final class SlowWorld: World, @unchecked Sendable {
    var hangs = false
    let inner = FakeWorld()
    private(set) var isAsked = false
    func open() async throws { try await inner.open() }
    func close() {}
    func scene() async throws -> Scene { try await inner.scene() }
    var changes: Int { inner.changes }
    var news: Int { inner.news }
    var newsShown: TimeInterval { inner.newsShown }
    var stirred: TimeInterval { inner.stirred }
    func newest(in area: CGRect) -> TimeInterval { inner.newest(in: area) }
    func find(_ name: String, scrolling: Bool) async -> Found { await inner.find(name, scrolling: scrolling) }
    func command(_ path: [String]) async -> Command { await inner.command(path) }
    func changed(within seconds: TimeInterval) async { await inner.changed(within: seconds) }
    func front() async -> (pid: pid_t, text: String) { await inner.front() }
    var frontPID: pid_t { inner.frontPID }
    func hasWindow(_ pid: pid_t) -> Bool { inner.hasWindow(pid) }
    var frontWindow: CGRect? { inner.frontWindow }
    func reading() async throws -> Reading? { try await inner.reading() }
    func target(at point: CGPoint) async -> Target {
        isAsked = true
        if hangs { await withCheckedContinuation { go in DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { go.resume() } } } else { try? await Task.sleep(for: .milliseconds(300)) }
        return await inner.target(at: point)
    }
    func raise(at point: CGPoint) async -> Bool { await inner.raise(at: point) }
    func focus(submitting: Bool) async -> Target { await inner.focus(submitting: submitting) }
    func selection(at point: CGPoint) async -> Target? { await inner.selection(at: point) }
    func application(_ name: String) async -> URL? { await inner.application(name) }
    func release() { inner.release() }
    func giveBack() { inner.giveBack() }
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? { try await inner.perform(step, at: points) }
}
