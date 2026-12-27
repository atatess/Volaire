import AppKit
import Observation
import VolaireLive
import VolaireTransport
import os

/// Which plan model runs live work. Terra answers fastest among those that still see well.
enum LiveModel {
    static let families = ["terra", "luna", "sol"]

    static func pick(from models: [PlanModel]) -> PlanModel? {
        func version(_ id: String, _ family: String) -> [Int]? {
            guard id.hasPrefix("gpt-"), id.hasSuffix("-" + family) else { return nil }
            let parts = id.dropFirst(4).dropLast(family.count + 1).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.isEmpty || parts.contains(nil) ? nil : parts.compactMap { $0 }
        }
        for family in families {
            let found = models.compactMap { model in version(model.id, family).map { (model, $0) } }
            if let best = found.max(by: { $0.1.lexicographicallyPrecedes($1.1) }) { return best.0 }
        }
        return models.first
    }
}

/// How live work asks the model. Only measurement builds change it.
struct LiveSetup: Decodable {
    /// Picture size in 32-pixel squares.
    var patches = 1600.0
    var effort: String? = "none"
    var fast = true
    var model: String?

#if TRIAL
    static let current = Trial.plan?.setup ?? LiveSetup()
#else
    static let current = LiveSetup()
#endif
}

/// Where Volaire's own panel is, readable from the thread that hears the user's input.
final class PanelPlace: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (frame: CGRect.null, key: false, clear: false))

    /// `frame` uses the top-left origin that events use.
    func update(frame: CGRect, key: Bool) { state.withLock { $0.frame = frame; $0.key = key } }
    /// Clicks go through the panel for a moment, so one from the user misses it too.
    var clear: Bool {
        get { state.withLock { $0.clear } }
        set { state.withLock { $0.clear = newValue } }
    }
    func covers(_ point: CGPoint) -> Bool { state.withLock { $0.frame.contains(point) } }
    var hasKeys: Bool { state.withLock { $0.key } }
}

/// The real Mac, except that clicks meant for a window under the panel go through it.
final class PanelDesk: World {
    private let desk: Desk
    private let place: PanelPlace
    private let clear: @MainActor @Sendable (Bool) -> Void

    @MainActor init(place: PanelPlace, clear: @escaping @MainActor @Sendable (Bool) -> Void) {
        desk = Desk(patches: LiveSetup.current.patches)
        self.place = place
        self.clear = clear
    }

    func open() async throws { try await desk.open() }
    func close() { desk.close() }
    func scene() async throws -> VolaireLive.Scene { try await desk.scene() }
    var changes: Int { desk.changes }
    var news: Int { desk.news }
    var newsShown: TimeInterval { desk.newsShown }
    var stirred: TimeInterval { desk.stirred }
    func newest(in area: CGRect) -> TimeInterval { desk.newest(in: area) }
    func changed(within seconds: TimeInterval) async { await desk.changed(within: seconds) }
    func front() async -> (pid: pid_t, text: String) { await desk.front() }
    var frontPID: pid_t { desk.frontPID }
    func hasWindow(_ pid: pid_t) -> Bool { desk.hasWindow(pid) }
    var frontWindow: CGRect? { desk.frontWindow }
    func reading() async throws -> Reading? { try await desk.reading() }
    func target(at point: CGPoint) async -> Target { await desk.target(at: point) }
    func raise(at point: CGPoint) async -> Bool { await desk.raise(at: point) }
    func find(_ name: String, scrolling: Bool) async -> Found { await desk.find(name, scrolling: scrolling) }
    func command(_ path: [String]) async -> Command { await desk.command(path) }
    func focus(submitting: Bool) async -> Target { await desk.focus(submitting: submitting) }
    func release() { desk.release() }

    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        switch step {
        case .type, .press, .menu: if place.hasKeys || frontPID == getpid() { throw HandsIssue.ownPanel }
        default: break
        }
        guard points.contains(where: place.covers) else { return try await desk.perform(step, at: points) }
        await clear(true)
        place.clear = true
        let result: Result<pid_t?, any Error>
        do {
            // The window server needs a moment to stop sending clicks to the panel.
            try await Task.sleep(for: .milliseconds(25))
            result = .success(try await desk.perform(step, at: points))
        } catch { result = .failure(error) }
        try? await Task.sleep(for: .milliseconds(25))
        await clear(false)
        place.clear = false
        return try result.get()
    }
}

/// Connects one pilot to the panel. The model sees every display while a request runs.
@MainActor @Observable
final class LiveSession {
    enum Phase: Equatable { case idle, working, asking, confirming(String, id: Int), finished, stopped, failed }

    private(set) var phase = Phase.idle
    private(set) var request = ""
    private(set) var status = ""
    /// The newest message, question, answer or problem.
    private(set) var message = ""
    private(set) var meter = PilotMeter()
    /// How long the last request took, without the time its questions waited for the user.
    private(set) var time: TimeInterval?
    private(set) var notice: String?
    private(set) var modelName = ""

    var running: Bool {
        switch phase {
        case .working, .confirming: true
        case .idle, .asking, .finished, .stopped, .failed: false
        }
    }

    @ObservationIgnored private let studio: Studio
    @ObservationIgnored let world: any World
    @ObservationIgnored private let mind: Mind
    @ObservationIgnored private var pilot: (model: String, value: Pilot)?
    @ObservationIgnored private let place: PanelPlace?
    @ObservationIgnored private var watch: UserWatch?
    @ObservationIgnored private var escaped = Date.distantPast
    @ObservationIgnored private var events: AsyncStream<News>.Continuation?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var orders: Task<Void, Never>?
    @ObservationIgnored private var answering: Task<Void, Never>?
    @ObservationIgnored private var lastUsed = Date.distantPast
    /// When the current question appeared.
    @ObservationIgnored private var shown = Date.distantPast
    /// When the request was sent, moved later by every wait for the user.
    @ObservationIgnored private var began = Date.distantPast
    /// Since when it waits for the user.
    @ObservationIgnored private var paused: Date?
    /// A yes this soon after a question appeared was meant for something else.
    @ObservationIgnored private let reading: TimeInterval
    /// The user is writing in the panel.
    @ObservationIgnored private var writing = false
    /// Counts requests. Events still on their way from before the newest one are dropped, so an old
    /// answer cannot end the work that new words have just asked for.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var heardRun = 0
    /// Called when a step starts or stops waiting for the user's yes.
    @ObservationIgnored var confirming: ((Bool) -> Void)?
    /// Called when work starts and ends.
    @ObservationIgnored var changed: ((Bool) -> Void)?
    /// Waits until another app has the keyboard, before the first look at the screen.
    @ObservationIgnored var stepAside: (() async -> Void)?
    /// The user clicked the panel while it let clicks through, so the panel never saw it.
    @ObservationIgnored var missed: (() -> Void)?
    /// Gives back a request that could not run without a sign-in.
    @ObservationIgnored var returned: ((String) -> Void)?
    @ObservationIgnored var trace: (@Sendable (String, String) -> Void)?

    private enum News: Sendable { case event(PilotEvent), run(Int) }

    /// `place` is the panel whose own input is not a takeover. Without it, input is not watched.
    init(studio: Studio, world: any World, place: PanelPlace? = nil, mind: Mind? = nil, reading: TimeInterval = 0.5) {
        self.studio = studio
        self.world = world
        self.place = place
        self.reading = reading
        self.mind = mind ?? Self.plan(studio.connection)
    }

    /// Asks the plan connection for each reply, so renewed access is picked up between two replies.
    static func plan(_ connection: any PlanConnecting) -> Mind {
        { request in
            AsyncThrowingStream { sink in
                let work = Task {
                    do {
                        let client = try await connection.live(after: nil)
                        var spoke = false
                        do {
                            for try await event in client.respond(request) {
                                spoke = true
                                sink.yield(event)
                            }
                        } catch PlanError.rejected(let rejection) where rejection.status == 401 && !spoke {
                            let next = try await connection.live(after: client)
                            for try await event in next.respond(request) { sink.yield(event) }
                        }
                        sink.finish()
                    } catch { sink.finish(throwing: error) }
                }
                sink.onTermination = { _ in work.cancel() }
            }
        }
    }

    // MARK: Requests

    /// Opens the picture and the connection ahead of the first words, so neither delays them.
    /// Nothing from the screen is sent until a request.
    func prepare() {
        guard studio.signedIn else { return }
        resting?.cancel()
        let (world, connection) = (world, studio.connection)
        opening?.cancel()
        opening = Task {
            async let picture: Void? = try? world.open()
            async let client = try? connection.live(after: nil)
            await client?.warm()
            _ = await picture
        }
        rest(after: 60)
    }

    func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if ["stop", "cancel", "never mind", "nevermind", "dur", "iptal", "vazgeç"].contains(text.lowercased()) { return stop() }
        resting?.cancel()
        if running { request += "\n" + text } else { request = text }
        message = ""
        if !running {
            meter = PilotMeter()
            time = nil
            (began, paused) = (Date(), nil)
        }
        if case .confirming = phase { confirming?(false) }
        let was = running
        phase = .working
        // The panel of a new request still has the keyboard for a moment. That is no wait for the user.
        if was { keepTime() }
        status = studio.signedIn ? "Looking…" : "Connecting to ChatGPT…"
        run += 1
        if !was {
            watchUser(true)
            changed?(true)
        }
        let mine = run
        let previous = starting
        starting = Task {
            await previous?.value
            await studio.resumed()
            await stepAside?()
            guard !Task.isCancelled, running else { return }
            let wanted = LiveSetup.current.model
            guard studio.signedIn, let model = studio.models.first(where: { $0.id == wanted }) ?? LiveModel.pick(from: studio.models) else {
                let words = request
                end(.failed, studio.signInIssue ?? "Connect ChatGPT to start.")
                if studio.error == nil { studio.error = message }
                returned?(words)
                return
            }
            choose(model)
            let stale = Date().timeIntervalSince(lastUsed) > 600
            lastUsed = Date()
            let (events, writing) = (events, writing)
            order { pilot in
                if stale, await !pilot.working { await pilot.forget() }
                // Sent from inside, so the end of the last answer cannot arrive behind it.
                await pilot.request(text) { events?.yield(.run(mine)) }
                if writing { await pilot.hold(true) }
            }
        }
    }

    func stop() {
        starting?.cancel()
        starting = nil
        answering?.cancel()
        // Always sent, so nothing can go on after the panel has said that it stopped.
        order { await $0.stop() }
        guard running else { return }
        if case .confirming = phase { confirming?(false) }
        // The pilot drops everything at once. The panel need not wait for its last word.
        end(.stopped, "Stopped. An action already sent may still take effect.")
    }

    /// Answers the question with this number. Without one, whichever is on screen.
    /// The second click of a double click must not answer a question nobody has read.
    func decide(_ yes: Bool, id: Int? = nil) {
        guard case .confirming(_, let current) = phase, id == nil || id == current,
              !yes || Date().timeIntervalSince(shown) >= reading else { return }
        phase = .working
        keepTime()
        status = yes ? "Going ahead…" : "Skipping that…"
        confirming?(false)
        guard yes else { return order { await $0.decide(false, id: current) } }
        answering = Task {
            // The step may type, and that must reach the app it was meant for.
            await stepAside?()
            guard !Task.isCancelled else { return }
            let writing = writing
            order {
                await $0.decide(true, id: current)
                if writing { await $0.hold(true) }
            }
        }
    }

    /// The user is writing in the panel, or has stopped.
    func hold(_ on: Bool) {
        writing = on
        keepTime()
        guard running || !on else { return }
        order { await $0.hold(on) }
    }

    /// The user's own input outside the panel.
    func took(_ act: UserWatch.Act) {
        guard running else { return }
        if act == .escape {
            if Date().timeIntervalSince(escaped) < 0.6 { return stop() }
            escaped = Date()
        }
        order { await $0.took(act) }
    }

    private func watchUser(_ on: Bool) {
        guard let place else { return }
        guard on else {
            watch?.stop()
            watch = nil
            return
        }
        guard watch == nil else { return }
        let watch = UserWatch { [weak self] act, point in
            let keys = act == .key || act == .escape
            guard keys ? !place.hasKeys : !place.covers(point) || place.clear else { return }
            let missed = !keys && act == .click && place.covers(point)
            Task { @MainActor in
                self?.took(act)
                if missed { self?.missed?() }
            }
        }
        if watch.start() { self.watch = watch }
    }

    /// The panel was closed.
    func leave() {
        stop()
        // The last reply may still be ending, and it could open the picture again.
        rest(after: 1)
        if phase != .idle {
            phase = .idle
            request = ""
            message = ""
            status = ""
        }
    }

    /// Drops the conversation, so the next request knows nothing of the last one.
    func startFresh() async {
        order { await $0.forget() }
        await orders?.value
    }

    /// Another account may come next, and it must not see this conversation.
    func signedOut() {
        let words = running ? request : ""
        leave()
        pilot = nil
        if !words.isEmpty { returned?(words) }
    }

    // MARK: The pilot

    /// Keeps the user's orders in the order they were given.
    private func order(_ work: @escaping @Sendable (Pilot) async -> Void) {
        guard let pilot = pilot?.value else { return }
        let previous = orders
        orders = Task(priority: .userInitiated) {
            await previous?.value
            await work(pilot)
        }
    }

    private func choose(_ model: PlanModel) {
        if let pilot, pilot.model == model.id { return }
        order { await $0.stop() }
        let (stream, sink) = AsyncStream<News>.makeStream()
        events?.finish()
        listener?.cancel()
        events = sink
        listener = Task { [weak self] in
            for await news in stream {
                guard let self else { return }
                switch news {
                case .run(let number): heardRun = number
                case .event(let event): if heardRun == run { hear(event) }
                }
            }
        }
        let setup = LiveSetup.current
        let value = Pilot(model: model.id, effort: setup.effort, fast: setup.fast, world: world, mind: mind, trace: trace) { sink.yield(.event($0)) }
        pilot = (model.id, value)
        modelName = model.name
        notice = model.id.hasSuffix("-terra") ? nil : "Your plan does not offer GPT Terra, the fastest model for this. Volaire uses \(model.name) instead."
    }

    private func hear(_ event: PilotEvent) {
        if case .meter(let value) = event {
            meter = value
            return
        }
        guard running else { return }
        switch event {
        case .status(let text):
            if phase == .working { status = text }
        case .said(let text): message = text
        case .asked(let text): end(.asking, text)
        case .confirm(let question, let id):
            phase = .confirming(question, id: id)
            keepTime()
            shown = Date()
            confirming?(true)
        case .finished(let text): end(.finished, text.isEmpty ? "Done." : text)
        case .failed(let text):
            let words = request
            end(.failed, text)
            // Nothing happened yet, so the same words can simply be sent again.
            if meter.actions == 0 { returned?(words) }
        case .stopped, .meter: break
        }
    }

    /// While a question is on screen or the user writes a correction, Volaire holds still. That time is the user's.
    private func keepTime() {
        let waits = if case .confirming = phase { true } else { running && writing }
        if waits { paused = paused ?? Date() } else if let since = paused {
            began += Date().timeIntervalSince(since)
            paused = nil
        }
    }

    private func end(_ result: Phase, _ text: String) {
        lastUsed = Date()
        time = (paused ?? lastUsed).timeIntervalSince(began)
        paused = nil
        phase = result
        status = ""
        message = text
        confirming?(false)
        watchUser(false)
        changed?(false)
        rest(after: 20)
    }

    /// Stops watching the screen soon after the work, and never while it runs.
    private func rest(after seconds: Double) {
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !running else { return }
            // Without this, a picture that is still opening would stay on after it was closed.
            opening?.cancel()
            world.close()
        }
    }
}
