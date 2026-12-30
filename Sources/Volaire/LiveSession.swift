import AppKit
import Observation
import VolaireLive
import VolaireTransport
import VolaireVoice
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

/// Where Volaire's own panel and bubble are, readable from the thread that hears the user's input.
final class PanelPlace: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (frame: CGRect.null, bubble: CGRect.null, key: false, clear: false))

    /// `frame` uses the top-left origin that events use.
    func update(frame: CGRect, key: Bool) { state.withLock { $0.frame = frame; $0.key = key } }
    /// The bubble never has the keyboard.
    func update(bubble: CGRect) { state.withLock { $0.bubble = bubble } }
    /// Clicks go through the panel for a moment, so one from the user misses it too.
    var clear: Bool {
        get { state.withLock { $0.clear } }
        set { state.withLock { $0.clear = newValue } }
    }
    func covers(_ point: CGPoint) -> Bool { state.withLock { $0.frame.contains(point) || $0.bubble.contains(point) } }
    var hasKeys: Bool { state.withLock { $0.key } }
}

/// The real Mac, except that clicks meant for a window under the panel go through it, and that Volaire draws on a glass above everything.
final class PanelDesk: World {
    private let desk: Desk
    private let place: PanelPlace
    private let stage: Stage?
    private let letThrough: @MainActor @Sendable (Bool) -> Void

    @MainActor init(place: PanelPlace, stage: Stage? = nil, clear: @escaping @MainActor @Sendable (Bool) -> Void) {
        desk = Desk(patches: LiveSetup.current.patches)
        self.place = place
        self.stage = stage
        letThrough = clear
    }

    func draw(_ sketch: Sketch) async { await stage?.draw(sketch) }
    func clear() async { await stage?.clear() }
    var drawings: Int { get async { await stage?.count ?? 0 } }
    func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect? {
        await desk.room(for: size, near: anchor, in: bounds, avoiding: avoiding)
    }
    func brightness(in area: CGRect) async -> Double? { await desk.brightness(in: area) }

    func open() async throws { try await desk.open() }
    func close() { desk.close() }
    func giveBack() { desk.giveBack() }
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
    func selection(at point: CGPoint) async -> Target? { await desk.selection(at: point) }
    func application(_ name: String) async -> URL? { await desk.application(name) }
    var openable: [String: String]? { desk.openable }
    func release() { desk.release() }

    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        switch step {
        case .type, .press, .menu: if place.hasKeys || frontPID == getpid() { throw HandsIssue.ownPanel }
        default: break
        }
        // The step does not wait until that is drawn.
        if let stage { Task { @MainActor in stage.act(step, at: points) } }
        guard points.contains(where: place.covers) else { return try await desk.perform(step, at: points) }
        await letThrough(true)
        place.clear = true
        let result: Result<pid_t?, any Error>
        do {
            // The window server needs a moment to stop sending clicks to the panel.
            try await Task.sleep(for: .milliseconds(25))
            result = .success(try await desk.perform(step, at: points))
        } catch { result = .failure(error) }
        try? await Task.sleep(for: .milliseconds(25))
        await letThrough(false)
        place.clear = false
        return try result.get()
    }
}

/// Connects one pilot to the panel. The model sees every display while a request runs.
@MainActor @Observable
final class LiveSession {
    enum Phase: Equatable { case idle, working, asking, confirming(String, id: Int, Matter), finished, stopped, failed }

    private(set) var phase = Phase.idle
    private(set) var request = ""
    private(set) var status = ""
    /// The newest message, question, answer or problem.
    private(set) var message = ""
    /// Shown with the question that is on screen.
    private(set) var hint = ""
    private(set) var meter = PilotMeter()
    /// How long the last request took, without the time its questions waited for the user.
    private(set) var time: TimeInterval?
    private(set) var notice: String?
    private(set) var modelName = ""
    /// The end of the message is still to come.
    private(set) var isWriting = false
    /// Counts the requests that have ended, so the same answer to two of them counts as two.
    private(set) var ends = 0

    var running: Bool {
        switch phase {
        case .working, .confirming: true
        case .idle, .asking, .finished, .stopped, .failed: false
        }
    }

    @ObservationIgnored private let studio: Studio
    @ObservationIgnored let world: any World
    @ObservationIgnored private let mind: Mind
    @ObservationIgnored private let aside: Mind?
    /// So many seconds the question whom words are for waits for a sign-in that is on its way back.
    @ObservationIgnored var patience = 10.0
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
    /// Words that wait for the app underneath to get the keyboard, and the number of the newest sound.
    @ObservationIgnored private var sending = 0
    @ObservationIgnored private var sounds = 0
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
    /// The words being said right now. The pilot has them, but may not do much before they end.
    private var saying: Saying?
    /// Somebody is still saying the request.
    var isHearing: Bool { saying != nil }
    private struct Saying {
        /// What had been asked for before them.
        let earlier: String
        /// They started this work, so without them there is none.
        let isFirst: Bool
        var text = ""
        var stage = SpeechStage.speaking
        /// Somebody can tell that they are for Volaire.
        var isMeant = false
        /// They have paused, so it is certain enough that they ask for something.
        var hasPaused = false
        /// What the panel showed before them.
        let before: Shown
        /// The number of the first request they brought.
        let run: Int
    }
    /// Something was done or answered, so it was meant for Volaire, and more of it can follow.
    var cameToSomething: Bool { !cameToNothing && (meter.actions > 0 || phase == .finished) }
    /// The words were nothing, and what is on the screen again is from before them.
    @ObservationIgnored private var cameToNothing = false
    private struct Shown { var phase: Phase, request: String, message: String, hint: String, meter: PilotMeter, time: TimeInterval?, told: Date }
    /// Words that have had their effect already, such as a no. The same ones settle again a moment later.
    @ObservationIgnored private var spent = ""
    /// How many words there were at each pause of what is being said.
    @ObservationIgnored private var breaks: [Int] = []
    /// The last answer that was given with a click or a key, and to what.
    @ObservationIgnored private var answered = (yes: false, at: Date.distantPast, question: "", matter: Matter.marked)
    /// Counts stops. What was sent before one never arrives after it.
    @ObservationIgnored private var stops = 0
    /// Requests whose words were taken back. Those that have not reached the pilot by then never do.
    @ObservationIgnored private var dropped: Set<Int> = []
    /// The question that was on screen before such words, or that came while they were on their way.
    /// If none of them reached the pilot, it still waits for the answer.
    @ObservationIgnored private var waiting: (question: String, id: Int, matter: Matter)?
    /// How the last work ended, if newer words came at that very moment, and the number of the newest request then.
    @ObservationIgnored private var late: (event: PilotEvent, run: Int)?
    /// The first request of the words that were taken back last.
    @ObservationIgnored private var withdrawn = 0
    /// Counts requests. Events still on their way from before the newest one are dropped, so an old
    /// answer cannot end the work that new words have just asked for.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var heardRun = 0
    /// Called when a step starts or stops waiting for the user's yes.
    @ObservationIgnored var confirming: ((Bool) -> Void)?
    /// Called when work starts and ends.
    @ObservationIgnored var changed: ((Bool) -> Void)?
    /// Tells macOS that somebody waits for it while it works, so it is not slowed down behind another app.
    @ObservationIgnored private var activity: (any NSObjectProtocol)? { didSet { oldValue.map(ProcessInfo.processInfo.endActivity) } }
    /// Waits until another app has the keyboard, before the first look at the screen.
    @ObservationIgnored var stepAside: (() async -> Void)?
    /// Who else can be heard. A yes need not be the user's then.
    @ObservationIgnored var room: (() -> Answer.Room)?
    /// The microphone is on, so an answer can be spoken.
    @ObservationIgnored var hears: (() -> Bool)?
    /// When the words being said began.
    @ObservationIgnored private var spoke = Date.distantPast
    /// When the user last did something themselves while Volaire worked.
    @ObservationIgnored private var touched = Date.distantPast
    /// When the user was certainly there.
    var lastSeen: Date { max(began, spoke, touched) }
    /// When the panel last showed something new.
    @ObservationIgnored private var told = Date.distantPast
    /// Takes away what was drawn, once the work is over. False when there is nothing.
    @ObservationIgnored var wipe: (() -> Bool)?
    /// Volaire is about to use that place of the screen.
    @ObservationIgnored var aimed: ((CGPoint) -> Void)?
    /// How the user can say yes to a step.
    @ObservationIgnored var yesKey: (() -> String?)?
    /// The user clicked the panel while it let clicks through, so the panel never saw it.
    @ObservationIgnored var missed: (() -> Void)?
    /// The user has said enough to start, so the panel can let go of the keyboard. Called again, with true, at their first pause.
    @ObservationIgnored var spoken: ((Bool) -> Void)?
    /// Gives back a request that could not run without a sign-in.
    @ObservationIgnored var returned: ((String) -> Void)?
    @ObservationIgnored var trace: (@Sendable (String, String) -> Void)?
    /// Keeps what was asked and what came of it for a few days.
    @ObservationIgnored var diary: Diary?

    /// `unsaid` stands for a request whose words were taken back on the way.
    private enum News: Sendable { case event(PilotEvent), run(Int), unsaid(Int) }

    /// `place` is the panel whose own input is not a takeover. Without it, input is not watched.
    init(studio: Studio, world: any World, place: PanelPlace? = nil, mind: Mind? = nil, aside: Mind? = nil, reading: TimeInterval = 0.5) {
        self.studio = studio
        self.world = world
        self.place = place
        self.reading = reading
        self.mind = mind ?? Self.plan(studio.connection)
        self.aside = aside ?? (mind == nil ? self.mind : nil)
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
        if Self.isStop(text) { return stop() }
        if !running, Self.isClear(text), wipe?() == true { return }
        let wasSaying = saying
        saying = nil
        (spent, breaks) = ("", [])
        if running, wasSaying?.isFirst != true { request += "\n" + text } else { request = text }
        begin()
        send { pilot, first in await pilot.request(text, first: first) }
    }

    nonisolated private static let before: Set<String> = ["volaire", "no", "ok", "okay", "wait", "please", "just", "oh", "hey", "whoa", "uh", "um", "hayır", "tamam", "bekle", "lütfen", "ya", "bir"]
    /// Words that mean only one thing, however they are written.
    nonisolated static func isStop(_ text: String) -> Bool {
        // A Turkish capital İ keeps its dot apart when it becomes small.
        var words = String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter { $0 != "\u{307}" })).split { !$0.isLetter }.map(String.init)
        // “No no, wait, stop it please”
        while words.count > 1, before.contains(words[0]) { words.removeFirst() }
        while words.count > 1, let last = words.last, ["please", "now", "lütfen", "artık", "volaire"].contains(last) { words.removeLast() }
        if words.count > 1, Set(words).count == 1 { words = [words[0]] }
        if words.count == 2, words[0] == "stop", ["it", "that", "this", "there", "everything", "working"].contains(words[1]) { return true }
        return ["stop", "cancel", "cancel that", "never mind", "nevermind", "dur", "durdur", "iptal", "iptal et", "vazgeç"].contains(words.joined(separator: " "))
    }

    /// Asks for nothing but an empty screen. Nobody has to be asked how that is done.
    nonisolated static func isClear(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.joined(separator: " ")
        return ["clear", "clear it", "clear that", "clear this", "clear all", "clear the screen", "clear the drawing", "clear the drawings", "erase", "erase it", "erase that", "erase the drawing",
                "remove that", "remove the drawing", "remove the drawings", "take it away", "temizle", "sil", "onu sil", "çizimi sil", "ekranı temizle"].contains(words)
    }

    /// Where a stop is among other words.
    struct Stop: Equatable { var text: String, place: Range<Int> }
    /// The newest stop in these words that was said by itself, between two pauses. One of the two hearings is enough.
    /// `breaks` are the numbers of words at the pauses before.
    nonisolated static func stop(in words: Words, after breaks: [Int]) -> Stop? {
        func pieces(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
        let all = pieces(words.text), both = [words.text, words.other].compactMap { $0 }
        if let text = both.first(where: isStop) { return Stop(text: text, place: 0..<all.count) }
        let breaks = [0] + breaks.filter { $0 > 0 && $0 < all.count }, new = all.count - breaks.last!
        if breaks.count > 1, let text = both.map({ pieces($0).suffix(new).joined(separator: " ") }).first(where: isStop) { return Stop(text: text, place: all.count - new..<all.count) }
        // More may have been said before anybody could answer. That can only be told apart where the sound can be cut.
        // The second hearing does not say when anything was said, so it is only of use with as many words.
        let same = both.map(pieces).filter { $0.count == all.count }
        for (from, to) in zip(breaks, breaks.dropFirst()).reversed() where words.cuts.contains(where: { $0.words == to }) {
            for place in [from..<to, 0..<to] {
                if let text = same.map({ $0[place].joined(separator: " ") }).first(where: isStop) { return Stop(text: text, place: place) }
            }
        }
        return nil
    }
    /// Whether these words are a stop, or end in one.
    nonisolated static func isStop(_ words: Words, after breaks: [Int]) -> Bool { stop(in: words, after: breaks).map { $0.place.upperBound == words.text.split(whereSeparator: \.isWhitespace).count } ?? false }

    /// The panel's side of a new request, or of more words for the one that is running.
    private func begin() {
        resting?.cancel()
        let question = phase == .asking ? message : ""
        (message, isWriting) = ("", false)
        if !running {
            meter = PilotMeter()
            time = nil
            late = nil
            (began, paused) = (Date(), nil)
        }
        if case .confirming = phase { confirming?(false) }
        let was = running
        phase = .working
        // The panel of a new request still has the keyboard for a moment. That is no wait for the user.
        if was { keepTime() }
        status = studio.signedIn ? "Looking…" : "Connecting to ChatGPT…"
        if !was {
            diary?.begin(typed: saying == nil, answering: question)
            watchUser(true)
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Working")
            changed?(true)
        }
    }

    /// Brings words to the pilot, once there is one and the app underneath has the keyboard.
    private func send(_ words: @escaping @Sendable (Pilot, @escaping @Sendable () -> Void) async -> Void) {
        run += 1
        let mine = run, stops = stops
        let previous = starting
        sending += 1
        starting = Task {
            defer { sending -= 1 }
            await previous?.value
            await studio.resumed()
            await stepAside?()
            guard !Task.isCancelled, running, stops == self.stops else { return }
            guard dropped.remove(mine) == nil else {
                let events = events
                return order { _ in events?.yield(.unsaid(mine)) }
            }
            let wanted = LiveSetup.current.model
            guard studio.signedIn, let model = studio.models.first(where: { $0.id == wanted }) ?? LiveModel.pick(from: studio.models) else {
                let words = request
                saying = nil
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
                await words(pilot) { events?.yield(.run(mine)) }
                if writing { await pilot.hold(true) }
            }
        }
    }

    // MARK: Speech

    /// What the microphone brings. The first words of a request already start the work, and the pilot sees to it
    /// that nothing but what is harmless happens before they end. `began` is when somebody started to say them.
    /// `isMeant` says that they are certainly for Volaire, and `isGuess` that only their wording speaks for it.
    func hear(_ heard: Heard, began: Date = Date(), isMeant: Bool = false, isGuess: Bool = false) {
        switch heard {
        case .ready, .missed, .over: break
        // Whoever speaks up may want to change something. The work goes on, and turns where they want it to.
        case .began:
            (spent, breaks, spoke) = ("", [], began)
            if running { listen(true) }
        case .nothing: unhear()
        case .words(let text):
            guard !isSpent(text) else { return }
            // Also after a no that has had its effect, somebody may be saying what they want instead.
            if running, saying == nil { listen(true, to: text) }
            say(Spoken(text, isMeant: isMeant), .speaking)
        case .paused(let words):
            guard !isSpent(words.text) else { return }
            defer { breaks.append(words.text.split(whereSeparator: \.isWhitespace).count) }
            if Self.isStop(words, after: []) {
                spent = words.text
                return stop()
            }
            if !running, Self.isClear(words.text), wipe?() == true { return spent = words.text }
            if case .confirming(let question, let id, let matter) = phase, Answer.read(words, to: question, matter) == .no {
                // People also say no to each other. The question can wait until that is clear.
                guard !isGuess else { return }
                spent = words.text
                decide(false, id: id)
                return goOn()
            }
            say(Spoken(words.text, other: words.other, isMeant: isMeant), .paused)
        case .ended(let words):
            defer { (spent, breaks) = ("", []) }
            guard !isSpent(words.text) else { return goOn() }
            if case .confirming(let question, let id, let matter) = phase, let answer = Answer.read(words, to: question, matter) {
                spent = words.text
                if case .yes(let yes) = answer, let reason = whyNotSpoken(yes, words, to: question, matter) { hint = reason } else { decide(answer != .no, id: id) }
                return goOn()
            }
            // “Open Spotify. Stop.” In the middle of a sentence, a pause after the word stop proves nothing yet.
            if Self.isStop(words, after: words.breaks ?? breaks) { return stop() }
            say(Spoken(words.text, other: words.other, isMeant: true), .ended)
        }
    }

    /// Somebody can tell by now that the words being said are for Volaire. So more of them may happen before they end.
    func meant() {
        guard let now = saying, !now.isMeant else { return }
        saying?.isMeant = true
        spoken?(now.hasPaused)
        send { pilot, first in await pilot.hear(Spoken(now.text, isMeant: true), now.stage, first: first) }
    }

    /// Opens a second connection, so the question whether words are for Volaire is on its way at once.
    func expectWords() {
        guard studio.signedIn else { return }
        let connection = studio.connection
        Task { await (try? await connection.live(after: nil))?.warm() }
    }

    /// Tells on this Mac whom words are for, as far as that goes.
    func look(at words: Words, sound: OtherSound, before: [Addressee.Line], isWhole: Bool) -> Task<Addressee.Look?, Never> {
        let said = Addressee.utterance(words, in: moment, sound: sound, before: before)
        return Task.detached(priority: .userInitiated) { Doorkeeper.look(at: said, isWhole: isWhole) }
    }

    /// Asks the model whether words were meant for Volaire. Nil when it does not answer in time.
    func isAimed(_ words: Words, sound: OtherSound, before: [Addressee.Line]) -> Task<Bool?, Never> {
        let question = Addressee.question(words, in: moment, sound: sound, before: before)
        // Right after the start, the sign-in is still coming back.
        guard studio.signedIn || !studio.resuming else {
            return Task {
                // Nobody expects a request to begin longer after it than that.
                guard await studio.isBack(within: patience) else { return nil }
                let answer = isAimed(question)
                return await withTaskCancellationHandler { await answer.value } onCancel: { answer.cancel() }
            }
        }
        return isAimed(question)
    }

    private func isAimed(_ question: String) -> Task<Bool?, Never> {
        guard let aside, studio.signedIn, let model = pilot?.model ?? LiveModel.pick(from: studio.models)?.id else { return Task { nil } }
        let request = LiveRequest(model: model, instructions: Addressee.instructions, fast: LiveSetup.current.fast, fresh: [.user([.text(question)])])
        @Sendable func ask() async -> Bool? {
            var reply = ""
            do { for try await event in aside(request) { if case .words(let piece, _) = event { reply += piece } } } catch { return nil }
            return Addressee.answer(reply)
        }
        return Task {
            await withTaskGroup(of: (Bool?, isOver: Bool).self) { group in
                group.addTask { (await ask(), false) }
                // One in twelve takes longer than this, and now and then none comes at all. Whichever answers first counts.
                group.addTask {
                    guard (try? await Task.sleep(for: .seconds(1.6))) != nil else { return (nil, false) }
                    return (await ask(), false)
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(4))
                    return (nil, true)
                }
                defer { group.cancelAll() }
                var left = 2
                for await (answer, isOver) in group {
                    left -= 1
                    if answer != nil || isOver || left == 0 { return answer }
                }
                return nil
            }
        }
    }

    /// What Volaire was doing before the words that are being said.
    private var moment: Addressee.Moment {
        let before = saying?.isFirst == true ? saying?.before : nil, phase = before?.phase ?? phase
        var moment = Addressee.Moment(request: before?.request ?? saying.map { String($0.earlier.dropLast()) } ?? request, shown: before?.message ?? message,
                                      ago: max(0, Int(-(before?.told ?? told).timeIntervalSinceNow)), front: NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
        switch phase {
        case .idle: (moment.request, moment.shown) = ("", "")
        case .working: (moment.state, moment.shown) = (.working, status)
        case .asking: moment.state = .asking
        case .confirming(let question, _, _): (moment.state, moment.shown) = (.asking, question)
        case .finished, .stopped, .failed: moment.state = .finished
        }
        return moment
    }

    private func isSpent(_ text: String) -> Bool {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return !spent.isEmpty && plain(text) == plain(spent)
    }

    /// What was said is dealt with, so the work need not wait for it any longer.
    private func goOn() { if running { listen(false) } }

    /// Reaches the pilot at once, and again behind the words that are still on their way there, because those end what it does.
    private func listen(_ on: Bool, to words: String = "") {
        order { await $0.listen(on, to: words) }
        sounds += 1
        guard sending > 0, let starting else { return }
        let mine = sounds
        Task {
            await starting.value
            if mine == sounds { order { await $0.listen(on, to: words) } }
        }
    }

    /// Anyone nearby can say yes, and so can a film. So it has to be there after the question, and to say as much as that room and that step call for.
    /// Nil when it counts.
    private func whyNotSpoken(_ yes: Answer.Yes, _ words: Words, to question: String, _ matter: Matter) -> String? {
        var yes = yes
        let how = "press \(yesKey?() ?? "the button")."
        func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
        let other = words.other.map { Answer.read($0, to: question, matter) }
        // “Go ahead” and “don't go ahead” sound much alike.
        // For what is hard to take back, both have to be nearly the same: “buy it” and “by it”.
        if words.mayBeNo || other == .some(.no) || !isYes(other) && (words.other.map { count($0) > count(words.text) || matter.isGrave && !Answer.isNear(words) || Answer.objects($0, but: words.text) } == true) {
            return "That was not clear. Say it again, or \(how)"
        }
        // Either recogniser can miss the name.
        if case .yes(let other)?? = other, other.isNamed { yes.isNamed = true }
        let room = room?() ?? .quiet
        if let more = Answer.missing(yes, to: question, matter, in: room) {
            let why = switch room { case .quiet: ""; case .unsure: "It was not clear whom that was for. "; case .sound: "Other sound is on. "; case .people: "Others are talking. " }
            return why + (more.isEmpty ? "A spoken yes does not count for this now. Click, or " : more + ", or ") + how
        }
        return spoke.timeIntervalSince(shown) < 0.3 ? "That came too early to be the answer. Say it again, or \(how)" : nil
    }
    private func isYes(_ answer: Answer??) -> Bool { if case .yes?? = answer { true } else { false } }

    /// Politeness after the work is done, not a request.
    /// `soFar`: it can still become that.
    nonisolated static func isThanks(_ text: String, soFar: Bool = false) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.joined(separator: " ")
        let all = ["thanks", "thank you", "thanks a lot", "thank you very much", "great", "great thanks", "perfect", "teşekkürler", "teşekkür ederim", "sağ ol", "sağol", "süper"]
        return soFar ? all.contains { $0.hasPrefix(words) } : all.contains(words)
    }

    private func say(_ words: Spoken, _ stage: SpeechStage) {
        guard !words.text.isEmpty else { return }
        if saying == nil {
            if stage == .speaking {
                // A correction is worth something once it is whole, and a request once it has a few words.
                guard !running, words.text.split(separator: " ").count > 2, !Self.isThanks(words.text, soFar: true), !Self.isClear(words.text) else { return }
            }
            // It counts once it is certain that nothing follows, such as “yes, but not to Bob”.
            if case .confirming(let question, _, let matter) = phase, case .yes = Answer.read(Words(words.text, other: words.other), to: question, matter) { return }
            // People also say what they click.
            if running, answered.yes, spoke.timeIntervalSince(answered.at) < 3, case .yes = Answer.read(words.text, to: answered.question, answered.matter) {
                spent = words.text
                return goOn()
            }
            if !running, phase != .asking, Self.isThanks(words.text) { return spent = words.text }
            let before = Shown(phase: phase, request: request, message: message, hint: hint, meter: meter, time: time, told: told)
            saying = Saying(earlier: running ? request + "\n" : "", isFirst: !running, before: before, run: run + 1)
            spoken?(false)
            begin()
        } else if saying?.text == words.text, saying?.stage == stage { return }
        guard let now = saying else { return }
        if stage != .speaking, !now.hasPaused {
            saying?.hasPaused = true
            spoken?(true)
        }
        // The clock of a request starts when the user has said it.
        if now.isFirst, stage != .speaking, now.stage == .speaking { began = Date() }
        request = now.earlier + words.text
        // While it works, that is what the user wants to see.
        if stage == .speaking, now.isFirst, status == "Looking…" { status = "Listening…" } else if stage != .speaking, status == "Listening…" { status = "Looking…" }
        saying?.text = words.text
        saying?.stage = stage
        saying?.isMeant = words.isMeant || now.isMeant
        if stage == .ended { saying = nil }
        send { pilot, first in await pilot.hear(words, stage, first: first) }
    }

    /// The words were nothing, or the user starts to type instead. Nothing has been asked for yet.
    func unhear() {
        guard let now = saying else { return goOn() }
        saying = nil
        // Only their own requests. A whole one from before them may still be waiting for the sign-in.
        dropped = dropped.filter { $0 > heardRun }.union(now.run..<max(run + 1, now.run))
        withdrawn = now.run
        if heardRun < now.run, case .confirming(let question, let id, let matter) = now.before.phase { waiting = (question, id, matter) }
        order { await $0.unhear() }
        guard now.isFirst else {
            request = String(now.earlier.dropLast())
            return
        }
        starting?.cancel()
        stops += 1
        diary?.drop()
        // An answer or a question stays until something really follows it.
        (phase, request, status, message, hint) = (now.before.phase, now.before.request, "", now.before.message, now.before.hint)
        meter = PilotMeter()
        watchUser(false)
        activity = nil
        // Nothing has been done, so this keeps the microphone on only for a question.
        cameToNothing = true
        changed?(false)
        cameToNothing = false
        (meter, time, told) = (now.before.meter, now.before.time, now.before.told)
        rest(after: 60)
    }

    func stop() {
        // Nobody knows yet whether these words were meant for Volaire.
        if let saying {
            if saying.isFirst { diary?.drop() } else { request = String(saying.earlier.dropLast()) }
        }
        saying = nil
        stops += 1
        starting?.cancel()
        starting = nil
        answering?.cancel()
        // Always sent, so nothing can go on after the panel has said that it stopped.
        order { await $0.stop() }
        // A question that is left open is dropped as well.
        guard running else { return phase == .asking ? end(.stopped, "Stopped.") : () }
        if case .confirming = phase { confirming?(false) }
        // The pilot drops everything at once. The panel need not wait for its last word.
        end(.stopped, "Stopped. An action already sent may still take effect.")
    }

    /// Answers the question with this number. Without one, whichever is on screen.
    /// The second click of a double click must not answer a question nobody has read.
    func decide(_ yes: Bool, id: Int? = nil) {
        guard case .confirming(let question, let current, let matter) = phase, id == nil || id == current,
              !yes || Date().timeIntervalSince(shown) >= reading else { return }
        phase = .working
        answered = (yes, Date(), question, matter)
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
        touched = Date()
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

    /// Keeps the user's orders in the order they were given. A busy interface does not hold them up, because one of them can be a stop.
    private func order(_ work: @escaping @Sendable (Pilot) async -> Void) {
        guard let pilot = pilot?.value else { return }
        let previous = orders
        orders = Task.detached(priority: .userInitiated) {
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
                case .run(let number): (heardRun, waiting) = (number, nil)
                case .unsaid(let number):
                    heardRun = number
                    guard heardRun == run else { break }
                    if let last { hear(last) } else if let waiting {
                        self.waiting = nil
                        hear(.confirm(waiting.question, id: waiting.id, waiting.matter))
                    }
                case .event(let event):
                    if heardRun == run { hear(event) } else {
                        switch event {
                        case .finished, .asked, .failed: late = (event, run)
                        case .confirm(let question, let id, let matter): waiting = (question, id, matter)
                        default: break
                        }
                    }
                }
            }
        }
        let setup = LiveSetup.current
        let value = Pilot(model: model.id, effort: setup.effort, fast: setup.fast, world: world, mind: mind, aside: aside, trace: { [trace, diary] in
            trace?($0, $1)
            diary?.note($0, $1)
        }) { sink.yield(.event($0)) }
        pilot = (model.id, value)
        modelName = model.name
        notice = model.id.hasSuffix("-terra") ? nil : "Your plan does not offer GPT Terra, the fastest model for this. Volaire uses \(model.name) instead."
    }

    /// An end that went unheard because of words that were taken back. It counts after all.
    private var last: PilotEvent? { late.flatMap { $0.run >= withdrawn ? $0.event : nil } }

    private func hear(_ event: PilotEvent) {
        if case .meter(let value) = event {
            meter = value
            return
        }
        guard running else { return }
        told = Date()
        switch event {
        case .status(let text):
            if phase == .working { status = text }
        case .said(let text): (message, isWriting) = (text, false)
        case .writing(let text): (message, isWriting) = (text, true)
        case .aims(let point): aimed?(point)
        case .asked(let text): end(.asking, text)
        case .confirm(let question, let id, let matter):
            phase = .confirming(question, id: id, matter)
            let aloud = hears?() == true ? Answer.hint(question, matter, in: room?() ?? .quiet) : ""
            hint = aloud.isEmpty ? "" : aloud + " or “no”."
            keepTime()
            shown = Date()
            confirming?(true)
        case .finished(let text): end(.finished, text.isEmpty ? "Done." : text)
        case .failed(let text):
            let words = request
            end(.failed, text)
            // Nothing happened yet, so the same words can simply be sent again.
            if meter.actions == 0 { returned?(words) }
        case .withdrawn:
            // What was said as the work ended was nothing, so that end counts after all.
            guard saying == nil else { break }
            if let last { hear(last) } else { end(.finished, "Done.") }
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
        told = lastUsed
        time = (paused ?? lastUsed).timeIntervalSince(began)
        (paused, saying, waiting) = (nil, nil, nil)
        (phase, status, message, isWriting) = (result, "", text, false)
        let how = switch result { case .asking: "asked the user"; case .stopped: "stopped"; case .failed: "failed"; default: "finished" }
        diary?.end(how, asked: request, answer: result == .stopped ? "" : text, usage: LivePanel.usage(meter, time: time), model: modelName)
        ends += 1
        confirming?(false)
        watchUser(false)
        activity = nil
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
