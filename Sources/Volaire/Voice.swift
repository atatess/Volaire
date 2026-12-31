import AppKit
import Observation
import VolaireVoice

/// Listens when the user wants that, and passes on what it hears. Recognising happens on this Mac,
/// and the microphone is on only between `open` and `close`.
@MainActor @Observable
final class Voice {
    enum State: Equatable {
        case off, opening, on, loading(String)
        /// `language` is one macOS could load.
        case failed(VoiceIssue)
    }

    private(set) var state = State.off
    /// What is being said right now.
    private(set) var words = ""
    /// How loud it is at the microphone, from 0 to 1. So everyone can see that it works.
    private(set) var level = 0.0
    /// The user switched voice on, so it starts with the panel.
    private(set) var wanted: Bool
    struct Language: Equatable {
        var locale: Locale
        /// macOS has loaded it.
        var ready: Bool
        /// Volaire listens for it.
        var used: Bool
    }
    /// The languages of this user that the Mac can recognise.
    private(set) var languages: [Language] = []
    /// The one they spoke last. The next words are expected in it, and count in another one when that makes more sense of them.
    private(set) var language: Locale?

    @ObservationIgnored var heard: ((Heard) -> Void)?
    /// The words that are being passed on turn out to be for Volaire.
    @ObservationIgnored var meant: (() -> Void)?
    /// Whether that is certain of the newest ones.
    @ObservationIgnored private(set) var isMeant = false
    /// Only their wording speaks for it so far. In a room with other people that is not enough to say no to something, or to take the keyboard.
    @ObservationIgnored private(set) var isGuess = false
    /// Someone who got an answer often has the next question after a while of reading.
    static let conversation = 90.0
    /// Words that were cut off when the microphone went off.
    @ObservationIgnored var left: ((String) -> Void)?
    @ObservationIgnored var trace: ((String, String) -> Void)?
    /// Called with a sentence about how listening went, once it is over. It holds numbers, no words.
    @ObservationIgnored var wentOff: ((String) -> Void)?
    /// English is read, and not only taken down by dictation.
    @ObservationIgnored private var isRead = false
    /// Since the microphone is on: how many sentences there were, how many of them were for Volaire, and how loud it got.
    @ObservationIgnored private var tally: (since: Date, name: String, heard: Int, meant: Int, loudest: Double)?
    /// The microphone that is on, when it has not brought a single word yet and never has before. It may be the wrong one.
    private(set) var doubt: String?
    @ObservationIgnored private var doubting: Task<Void, Never>?
    /// Microphones that have brought words at some time, and those the user was already told about.
    @ObservationIgnored private var proven: Set<String>
    @ObservationIgnored private var doubted: Set<String> = []
    /// How long someone may think before they speak.
    @ObservationIgnored var patience = 8.0
    /// How long talk with somebody else matters for what is said after it.
    @ObservationIgnored var aftermath = 60.0
    /// So long after the first time, the same words count as said again.
    @ObservationIgnored var memory = 30.0
    @ObservationIgnored private let makeEar: @MainActor () throws -> any Ear
    @ObservationIgnored private let othersSound: @Sendable () -> OtherSound
    /// Who reads English. Nil when this Mac does not have it, or not yet.
    @ObservationIgnored private let reader: @MainActor () -> (any Reads)?
    /// Finds out whether words were meant for Volaire. Nil means that nobody can tell.
    @ObservationIgnored var judge: ((Words, OtherSound, [Addressee.Line]) -> Task<Bool?, Never>)?
    /// Tells on this Mac whom words are for, as far as it can, and whether they are all that was said. Nil when it can tell nothing here.
    @ObservationIgnored var look: ((Words, OtherSound, [Addressee.Line], _ isWhole: Bool) -> Task<Addressee.Look?, Never>)?
    /// Somebody speaks, and it will have to be judged.
    @ObservationIgnored var expect: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listener: (any Listening)?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// Tells macOS that somebody relies on it while it listens. An app without a window is slowed down to a tenth otherwise. The Mac may still go to sleep.
    @ObservationIgnored private var activity: (any NSObjectProtocol)? { didSet { oldValue.map(ProcessInfo.processInfo.endActivity) } }
    /// Counts openings, so nothing comes in from a microphone that is already closed.
    @ObservationIgnored private var number = 0
    /// The user pressed the shortcut, so what is said until then is for Volaire.
    @ObservationIgnored var addressed = Date.distantPast
    /// Until then, words in a quiet room are most likely for Volaire. After that they have to be judged before anything comes of them.
    @ObservationIgnored private var attentive = Date.distantPast
    /// The newest words came after the shortcut, and not by themselves.
    @ObservationIgnored private(set) var isInvited = false
    /// What is being said, after sentences whose verdict is still on its way.
    @ObservationIgnored private var sentences: [Sentence] = [] {
        // Nobody waits for the answer about one that is gone, so nothing is sent for it any more.
        didSet { for old in oldValue where !sentences.contains(where: { $0 === old }) { old.isDone = true } }
    }
    /// What was heard lately, for Volaire or not. Gone with the microphone.
    @ObservationIgnored private var lately: [Addressee.Line] = []
    /// When somebody last said something that was not for Volaire.
    @ObservationIgnored private var talked = Date.distantPast
    /// There was a stop in what is being said, and it has had its effect.
    @ObservationIgnored private var stopped: Stopped?
    /// Tells the listener that all up to this time is over.
    @ObservationIgnored var cut: ((Double) -> Void)?
    /// When the microphone goes off. Nil while Volaire works.
    @ObservationIgnored private var closes: Date?
    /// The task that runs: after which sentence it began, and the one it began with. Nil when it was typed.
    @ObservationIgnored private var task: (after: Int, cause: Sentence?)?
    /// The one that is being passed on right now.
    @ObservationIgnored private var current: Sentence?
    /// How many sentences there have been.
    @ObservationIgnored private var sentenceCount = 0
    /// Words are being taken back, and whether that has ended what they had started.
    @ObservationIgnored private var takingBack: (Bool, hasEnded: Bool) = (false, false)
    /// The user is in a call, and this Mac cannot tell by itself what is for Volaire. So it has to be called.
    private(set) var hearsCall = false
    /// Nothing comes of the words being said, or not yet.
    var ignores: Bool { sentences.last.map { $0.isDone || $0.failed != nil || trust($0) == .none } ?? false }
    /// What has been passed on of the words being said. Nil between two requests.
    @ObservationIgnored private var newest: Heard?
    /// When the sentence started that is being passed on.
    @ObservationIgnored private(set) var began = Date.distantPast
    /// Listens until the user switches it off, not just for a while after a request.
    private(set) var staysOn: Bool
    /// The Mac is locked or its screen sleeps, so nobody can be there to ask for anything.
    @ObservationIgnored private var isAway = false
    /// Listening ended by itself, and how often it has been tried again since. Only the first time looks as if nothing had happened.
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var tries = 0
    /// Seconds until it is tried again.
    @ObservationIgnored var pauses: [Double] = [1, 5, 20, 60, 300]

    /// How certain it is that words are for Volaire.
    private enum Trust {
        /// The user asked for the microphone just now.
        case full
        /// Volaire works, or has just finished and this Mac does not rule the words out, or they sound like it, and the room is quiet.
        /// It starts at once, but does not end before the verdict. So nothing that counts can happen, and a no takes it back.
        case likely
        /// Nothing comes of it without a yes.
        case none
    }

    /// A stop, and what it leaves behind.
    private struct Stopped {
        /// “Cancel … my meeting” is one request, so the stop goes along with what follows it at once.
        let text: String
        var until = Date.distantFuture
        /// The shortcut was pressed for it. That is also for what follows.
        let isInvited: Bool
        /// When it was over, on the clock of the sound.
        let at: Double?
        /// What comes now was said after it. Until then the listener has not known of it.
        var isOver = false
    }

    /// Something somebody says, from the first sound to the silence after it.
    ///
    /// It only holds what has happened. What follows from that is worked out each time (`trust`), because calls, tasks and talk begin and end at any moment.
    private final class Sentence {
        /// `missing` means that the model has not answered in time, `unsure` that it is too early to say, and `void` that it does not count any more.
        enum Verdict { case open, yes, no, missing, unsure, void }
        let number: Int
        /// It came after the shortcut, or nobody can tell whom words are for and the room was quiet.
        let isInvited: Bool
        /// The press of the shortcut that it uses up.
        var invitation: Date?
        /// Volaire works, or has finished or asked something a moment before, and the room was quiet.
        let isExpected: Bool
        /// Volaire was called by its name.
        var isNamed = false
        /// This Mac takes it for a request by its words, or at least does not rule it out.
        var isLikely = false, isPossible = false
        /// A call can begin later.
        var sound: OtherSound
        let began = Date()
        /// How the microphone was before it: until when words most likely are for Volaire, and when it goes off.
        var attentive: Date, closes: Date?
        /// By the letters of the words that were judged, in the order of asking. The words grow while someone speaks.
        var verdicts: [(words: String, answer: Verdict)] = []
        /// The words at each pause. A no about them is one, whenever it was asked for.
        var settled: Set<String> = []
        var words = Words("")
        /// The model was asked about these words, or this Mac has ruled them out.
        func isJudged(_ key: String) -> Bool { verdicts.contains { $0.words == key && $0.answer != .void } }
        /// The words the model was asked about. Everything else stays on this Mac.
        var told: Set<String> = []
        /// The newest answer of the model itself is a yes. A missing one can let words through as well, but only those it was about.
        var hasYes: Bool { verdicts.last { told.contains($0.words) && ($0.answer == .yes || $0.answer == .no) }?.answer == .yes }
        /// Volaire knows that someone speaks, and that it is for it.
        var hasBegun = false, isKnown = false
        /// The words that have been passed on, and those of them that Volaire has tried to do something with, and could not.
        var given = "", failed: String?
        /// The newest words that have not been passed on, and how it ended.
        var waiting: Heard?, end: Heard?
        /// Nothing more comes of it.
        var isDone = false { didSet { if isDone { questions.forEach { $0.cancel() } } } }
        /// What the model was asked about it.
        var questions: [Task<Bool?, Never>] = []
        /// How many words there were at each pause.
        var breaks: [Int] = []
        /// In a call: at which word somebody called Volaire, what was said before it, and what has followed so far.
        var called: (at: Int, before: [String], words: Words)?
        /// How many words were heard last, with those that stay here.
        var length = 0
        /// The words that have already stopped everything.
        var stop: String?
        /// The stop before it, which goes along with it.
        var follows: String?
        var asked = Date.distantPast
        /// How many words there were when this Mac looked at them last, how many looks have not ended yet, and which whole sentences it has looked at.
        var looked = 0, looks = 0, seen: Set<String> = []
        /// Whole sentences that this Mac has ruled out.
        var kept: Set<String> = []
        /// Words, as they stood, that this Mac does not rule out.
        var cleared: Set<String> = []

        init(_ number: Int, _ sound: OtherSound, isInvited: Bool, attentive: Date, closes: Date?) {
            (self.number, self.isInvited, self.sound, self.attentive, self.closes) = (number, isInvited, sound, attentive, closes)
            isExpected = sound.isQuiet && Date() < attentive
        }
    }

    init(defaults: UserDefaults = .standard, othersSound: @escaping @Sendable () -> OtherSound = OtherSound.now, reader: @escaping @MainActor () -> (any Reads)? = { Reader.warm(); return Reader.ready },
         ear: @escaping @MainActor () throws -> any Ear = { Microphone() }) {
        self.defaults = defaults
        self.reader = reader
        self.othersSound = othersSound
        makeEar = ear
        proven = Set(defaults.stringArray(forKey: "voiceMicrophones") ?? [])
        wanted = defaults.bool(forKey: "voice")
        staysOn = defaults.object(forKey: "voiceStaysOn") as? Bool ?? true
    }

    /// Other apps make sound, or people talk to each other. So not every word is the user's. It also counts how it was when they were said.
    var hasCompany: Bool { isTalkedOver || !othersSound().isQuiet || current.map { followsTalk($0) || !$0.sound.isQuiet } == true }
    /// Whom a “yes” can come from, now and when the words were said.
    var room: Answer.Room {
        if isTalkedOver || isCall || current.map({ followsTalk($0) || !$0.sound.recording.isEmpty }) == true { return .people }
        if hasCompany { return .sound }
        // The model has not said whom it was for. That is good enough for most things.
        return current.map { !$0.isInvited && !$0.isNamed && !$0.hasYes } == true ? .unsure : .quiet
    }
    /// Something was said a moment ago that was not for Volaire.
    var isTalkedOver: Bool { talked.timeIntervalSinceNow > -aftermath }
    /// Another app has the microphone too.
    var isCall: Bool { !othersSound().recording.isEmpty }
    static var isPossible: Bool { if #available(macOS 26, *) { true } else { false } }
    var isOpen: Bool { state == .on || state == .opening }
    /// On, or about to be tried again after a fault.
    var isInUse: Bool { isOpen || retry != nil || listener != nil }

    /// Loads the recogniser ahead of the first words. Does not touch the microphone.
    func warm() {
        guard #available(macOS 26, *), Self.isPossible else { return }
        // The first time, this takes a tenth of a second.
        Task.detached { [othersSound] in _ = othersSound() }
        Task {
            await findLanguages()
            guard wanted, language != nil else { return }
            _ = reader()
            await (try? Scribe(tongues))?.end()
        }
    }

    // MARK: On and off

    func toggle() { turn(on: !isOpen) }

    /// What the user wants from now on.
    func turn(on: Bool) {
        wanted = on
        defaults.set(on, forKey: "voice")
        // The microphone never opens while there is nothing on the screen that says so.
        if !on { close() } else if !isAway { open() }
    }

    /// The panel was called up, so the next words are for Volaire.
    func summon() { if wanted { open() } }

    /// Listens again, or from the start of the app on. Nobody has called it up, so the words have to show whom they are for.
    func resume() { if wanted, staysOn, !isOpen, !isAway { open(isCalled: false) } }

    /// Nobody is there, or somebody is again.
    func away(_ isAway: Bool) {
        let wasAway = self.isAway
        self.isAway = isAway
        if !isAway { if wasAway { resume() } } else if !wasAway || isInUse { close() }
    }

    /// Whether the microphone stays on until the user switches it off.
    func stayOn(_ on: Bool) {
        staysOn = on
        defaults.set(on, forKey: "voiceStaysOn")
        guard isOpen else { return resume() }
        // While Volaire works, it stays on anyway.
        if on { close(at: nil) } else if attentive != .distantFuture { rest(after: 8) }
    }

    /// `isRetry` keeps what the user sees as it is until it works. A Mac without a microphone would otherwise look busy every few minutes.
    private func open(isCalled: Bool = true, isRetry: Bool = false) {
        // The recogniser would bring what was said before the shortcut along with the next words. That was not for Volaire.
        // And between two tries, there is no microphone that is on.
        if isOpen, ignores || retry != nil { close(keepsRequests: true) }
        retry?.cancel()
        retry = nil
        if isCalled {
            addressed = Date() + 10
            hearsCall = false
        }
        // When it comes back while Volaire works, corrections go on as before.
        if attentive == .distantFuture { close(at: nil) } else { rest(after: isCalled ? 45 : 0) }
        if isOpen { return wonder() }
        doubt = nil
        if case .loading = state { return }
        guard #available(macOS 26, *) else { return state = .failed(.unsupported) }
        number += 1
        let mine = number
        // One that is still being tried makes room for this one.
        if let old = listener {
            listener = nil
            Task { await old.close() }
        }
        if !isRetry { state = .opening }
        Task {
            // Known since the start of the app, unless that was a moment ago.
            if language == nil { await findLanguages() }
            guard mine == number, state == .opening || isRetry else { return }
            do {
                let tongues = tongues
                guard !tongues.isEmpty else { throw VoiceIssue.language("your language") }
                (order, spokenLast) = (tongues, 0)
                let (events, sink) = AsyncStream<Heard>.makeStream()
                let english = self.reader()
                isRead = english != nil
                let listener = Listener(tongues, names: Self.names(), ear: try makeEar(), reader: english, loudness: { level in
                    Task { @MainActor in
                        guard mine == self.number else { return }
                        self.level = level
                        if level > self.tally?.loudest ?? 1 { self.tally?.loudest = level }
                    }
                }) { sink.yield($0) }
                self.listener = listener
                cut = { time in Task { await listener.end(at: time) } }
                if english == nil { Task { await self.read(with: listener, mine) } }
                let reader = Task { for await event in events where mine == number { hear(event) } }
                defer { sink.finish(); reader.cancel() }
                try await listener.run()
                if mine == number { close() }
            } catch {
                guard mine == number else { return }
                // It went well for a while, so this is a new fault.
                if let tally, tally.since.timeIntervalSinceNow < -60 { tries = 0 }
                let issue = error as? VoiceIssue ?? .microphone, isAgain = tries > 0
                close()
                if !isAgain { wentOff?("Listening failed: \(issue.localizedDescription)") }
                state = tryAgain(after: issue) && !isAgain ? .opening : .failed(issue)
            }
        }
    }

    /// Headphones come and go, and a recogniser that runs for days can stop. Whoever left the microphone on expects it to go on.
    private func tryAgain(after issue: VoiceIssue) -> Bool {
        guard staysOn, wanted, !isAway, issue == .microphone || issue == .stopped else { return false }
        let pause = pauses[min(tries, pauses.count - 1)], isFirst = tries == 0
        tries += 1
        retry = Task { [weak self] in
            // It can be called off when the pause is over already.
            guard (try? await Task.sleep(for: .seconds(pause))) != nil, !Task.isCancelled, let self else { return }
            retry = nil
            if isFirst { state = .off }
            // It may no longer be meant to stay on.
            if staysOn { open(isCalled: false, isRetry: !isFirst) }
        }
        return true
    }

    /// macOS prepares the reader when it sees it for the first time, and nobody waits for that. It joins in when it is ready.
    @available(macOS 26, *)
    private func read(with listener: Listener, _ mine: Int) async {
        var wait = 1.0
        while (try? await Task.sleep(for: .seconds(wait))) != nil, mine == number {
            wait = min(wait * 1.05, 60)
            guard let english = reader() else { continue }
            isRead = true
            return await listener.use(english)
        }
    }

    /// Nobody can tell whether a sentence was over that is cut off here. So it does not run, and is given back.
    /// `keepsRequests` is for a new start: what was over before it only waits for its answer, and that still counts.
    func close(keepsRequests: Bool = false) {
        let kept = keepsRequests ? sentences.filter { $0.end != nil && !$0.isDone } : [], last = kept.isEmpty ? newest : nil
        if kept.isEmpty { newest = nil }
        // The listener still has the last sound, and must be gone with it.
        (sentences, lately, stopped, cut, closes) = (kept, [], nil, nil, nil)
        number += 1
        closing?.cancel()
        retry?.cancel()
        retry = nil
        let listener = listener
        self.listener = nil
        Task { await listener?.close() }
        activity = nil
        state = .off
        (words, level) = ("", 0)
        doubting?.cancel()
        // Long enough to read it.
        if doubt != nil { doubting = Task { [weak self] in if (try? await Task.sleep(for: .seconds(12))) != nil { self?.doubt = nil } } }
        if let tally { wentOff?(Self.sum(tally.name, Date().timeIntervalSince(tally.since), tally.heard, tally.meant, tally.loudest) + (isRead || tally.heard == 0 ? "" : ", with dictation alone")) }
        tally = nil
        guard let last else { return }
        heard?(.nothing)
        // Somebody else's words are no draft.
        if isGuess { return }
        switch last {
        case .words(let text): left?(text)
        case .paused(let words): left?(words.text)
        default: break
        }
    }

    nonisolated static func sum(_ name: String, _ seconds: Double, _ heard: Int, _ meant: Int, _ loudest: Double) -> String {
        "Listened to “\(name)” for \(Int(seconds.rounded())) s: "
            + (heard > 0 ? "\(heard) \(heard == 1 ? "sentence" : "sentences"), \(meant) for Volaire" : loudest < 0.05 ? "only silence" : "sound, but no words")
    }

    /// Switches the microphone off when nobody has said anything to Volaire for this long. A little later,
    /// if somebody can tell what is meant for it: then words may still come, but they are judged first.
    func rest(after seconds: Double, briefly: Bool = false, upTo longest: Double = 45) {
        attentive = Date() + seconds
        close(at: staysOn && judge != nil ? nil : Date() + (judge == nil || briefly ? seconds : max(seconds, longest)))
    }

    /// The user called it up to speak. With the wrong microphone that would be for nothing again and again, and nothing would say why.
    private func wonder() {
        doubting?.cancel()
        guard let tally, tally.heard == 0, !proven.contains(tally.name), !doubted.contains(tally.name) else { return }
        doubting = Task { [weak self] in
            guard let self, (try? await Task.sleep(for: .seconds(patience))) != nil, isOpen, self.tally?.heard == 0 else { return }
            doubted.insert(tally.name)
            doubt = tally.name
        }
    }

    private func close(at time: Date?) {
        closing?.cancel()
        closes = time
        guard let time else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, time.timeIntervalSinceNow)))
            while !Task.isCancelled, let self {
                // Music and a talkative room have no end, so nobody is waited for much longer.
                if !(time.timeIntervalSinceNow > -20 ? isBusy : isAwaited) {
                    return close()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Nobody is saying anything, to whomever.
    var isSilent: Bool { sentences.isEmpty }

    /// Someone is saying something to Volaire, or may have done so.
    private var isAwaited: Bool { newest != nil || sentences.contains { !$0.isDone && (verdict($0) == .open || $0.looks > 0) } }
    /// Or may be about to.
    private var isBusy: Bool { isAwaited || sentences.contains { !$0.isDone && $0.end == nil } }

    /// Volaire works, so corrections can come at any time.
    func stay() {
        // It can wait for a yes in between and go on. That is still the same task.
        if task == nil { task = (current?.number ?? sentenceCount, current) }
        attentive = .distantFuture
        close(at: nil)
    }

    /// The rest of a sentence must not start again what has just ended. Words said into a question may be its answer.
    func workEnded(_ phase: LiveSession.Phase, led: Bool) {
        switch phase {
        case .finished, .asking: break
        case .failed: giveUp()
        default: drop()
        }
        workEnded(asking: phase == .asking, led: led)
    }

    /// The work has ended. A follow-up needs no shortcut.
    /// `led` means that something came of it. Talk in the room would otherwise keep the microphone on for ever.
    func workEnded(asking: Bool, led: Bool) {
        // Words that were taken back are no work that ended, and the rest of the sentence can still be for Volaire.
        guard !takingBack.0 else { return takingBack.hasEnded = true }
        (attentive, task) = (.distantPast, nil)
        guard isOpen else { return }
        let isUseless = judge == nil ? !othersSound().isQuiet || !(asking || led || isInvited) : !(asking || led || isInvited || staysOn)
        // What is still being said, or judged, may be the next request.
        if isUseless, !isBusy { return close() }
        rest(after: asking ? 30 : 8, briefly: isUseless, upTo: Self.conversation)
        // Nothing is left to correct, so the rest of it is looked at like any other words.
        for sentence in sentences where sentence.attentive == .distantFuture { (sentence.attentive, sentence.closes) = (attentive, closes) }
    }

    /// The user writes now. It goes on listening, but words have to show again whom they are for.
    func unattend() {
        guard attentive != .distantFuture else { return }
        (addressed, attentive) = (.distantPast, .distantPast)
    }

    /// The rest of what is being said has no meaning any more.
    func drop() {
        guard !takingBack.0 else { return }
        // Nor does the stop before it.
        stopped?.until = .distantPast
        forget()
    }

    /// The work has failed, and the rest of the sentence must not begin it again. But words that only sounded like a request can still
    /// become one: “I'll be there in a minute, just save the file.” The same goes for those that nobody has judged yet.
    private func giveUp() {
        guard !takingBack.0 else { return }
        for sentence in sentences where sentence.hasBegun {
            if sentence.isKnown { sentence.isDone = true } else { sentence.failed = sentence.given }
        }
        sentences.removeAll { $0.isDone && $0.end != nil }
        (words, newest) = ("", nil)
    }

    private func forget() {
        let last = sentences.last
        last?.isDone = true
        // What is over has nothing left to drop.
        sentences = last.map { $0.end == nil ? [$0] : [] } ?? []
        newest = nil
        words = ""
    }

    // MARK: Words

    /// Music, a video or somebody else in the room is not talking to Volaire. Only a clear "stop" always gets through.
    func hear(_ event: Heard) {
        trace?("voice", "\(event)")
        let (event, isCall) = Self.called(event)
        if isCall { return called(event) }
        guard let event = afterStop(event) else { return }
        // A call can begin at any word, and from then on other rules hold.
        if let sentence = sentences.last, sentence.end == nil, !sentence.isInvited { noticeCall(sentence) }
        switch event {
        case .ready:
            state = .on
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Listening")
            tally = (Date(), Microphone.name ?? "?", 0, 0, 0)
            wonder()
            heard?(event)
            return
        case .began: begin()
        case .words(let text): take(event, Words(text))
        case .paused(let said):
            let sentence = ongoing(), stop = LiveSession.stop(in: said, after: said.breaks ?? sentence.breaks)
            if let stop, ignores || sentences.count > 1 || !sentence.sound.recording.isEmpty { return self.stop(stop, said, sentence) }
            sentence.breaks = (said.breaks ?? sentence.breaks) + [Self.count(said.text)]
            take(event, said)
            pass()
            // The words themselves have stopped everything.
            if let stop, sentence.stop == Self.plain(said.text) { end(stop, said, sentence) }
            return
        case .missed(let said):
            let sentence = ongoing()
            if ignores || sentences.count > 1 || !sentence.sound.recording.isEmpty, let stop = LiveSession.stop(in: said, after: said.breaks ?? []) { self.stop(stop, said, sentence) }
            return
        case .ended(let said):
            let sentence = ongoing()
            // The end can have to wait for a verdict or for a sentence before it. A stop does not, also one that only the second hearing has brought.
            if let stop = LiveSession.stop(in: said, after: said.breaks ?? sentence.breaks), stop.place.upperBound == Self.count(said.text) || ignores,
               trust(sentence) != .full || sentences.count > 1 {
                self.stop(stop, said, sentence)
                // The microphone can be off by now, and then nothing follows any more.
                return stopped == nil ? () : hear(event)
            }
            take(event, said)
            // The shortcut covers one request. Pressed again meanwhile, it is for the next one.
            if sentence.invitation == addressed { addressed = .distantPast }
            stopped = nil
        case .nothing: take(event, Words(""))
        case .over: return
        }
        pass()
    }

    /// A stop must not wait for a verdict about what was said before it.
    private func stop(_ stop: LiveSession.Stop, _ said: Words, _ sentence: Sentence) {
        // What was said before it to somebody else is talk like any other. “Okay, so” is none.
        if !sentence.isDone, trust(sentence) == .none, Self.pieces(said.text).prefix(stop.place.lowerBound).contains(where: { !Self.polite.contains($0) }) { talked = Date() }
        forget()
        heard?(.paused(Words("Stop")))
        end(stop, said, sentence)
    }

    /// The stop has had its effect, so nothing more comes of what was said until then. The recogniser may still write that anew, with other words or in another language.
    /// So the sound is cut there, and whatever comes before the listener has begun anew counts for nothing.
    private func end(_ stop: LiveSession.Stop, _ said: Words, _ sentence: Sentence) {
        // More can have been said since the first silence after it, and not be written yet.
        let at = said.cuts.first { $0.words == stop.place.upperBound }?.at, isInvited = sentence.invitation.map { $0 == addressed && $0 != .distantPast } ?? false
        // The shortcut covers one request, and that was the stop.
        if isInvited { addressed = .distantPast }
        // In a call, only the stop was for Volaire. With its name in front, whatever is said to the others next would be for it too.
        let text = sentence.sound.recording.isEmpty && !isCall ? stop.text : stop.text.split(whereSeparator: \.isWhitespace).filter { Self.plain(String($0)) != "volaire" }.joined(separator: " ")
        // The microphone can go off with the work. What is said once it is on again has nothing to do with this.
        stopped = isOpen ? Stopped(text: text, isInvited: isInvited, at: at) : nil
        forget()
        sentences.removeAll { $0 === sentence }
        if let at { cut?(at) }
    }

    /// “Never mind … open the budget” in one breath. Nil for everything that may have been said before the stop.
    private func afterStop(_ event: Heard) -> Heard? {
        guard let last = stopped else { return event }
        func after(_ words: Words) -> Words {
            let count = Self.count(last.text)
            // Of “open the budget now”, the second hearing may only have “now”. “Stop now” is no second stop.
            let other = words.other.flatMap { LiveSession.isStop(last.text + " " + $0) && !LiveSession.isStop($0) ? nil : last.text + " " + $0 }
            return Words(last.text + " " + words.text, other: other, tongue: words.tongue, breaks: [count] + (words.breaks ?? []).map { $0 + count }, mayBeNo: words.mayBeNo,
                         cuts: words.cuts.filter { $0.words > 0 }.map { .init($0.words + count, at: $0.at) })
        }
        switch event {
        case .ready: return event
        case .over(let time):
            guard time == last.at else { return nil }
            stopped?.isOver = true
            stopped?.until = min(last.until, Date() + 1)
            return nil
        case .began:
            guard last.isOver else { return nil }
            if last.until < Date() { stopped = nil }
            return event
        case .words(let text): return last.isOver ? .words(last.text + " " + text) : nil
        case .paused(let words): return last.isOver ? .paused(after(words)) : nil
        case .missed(let words): return last.isOver ? .missed(after(words)) : nil
        case .ended(let words):
            if last.isOver { return .ended(after(words)) }
            // All of it was over before the listener knew of the stop. However it is written by now, what came after that time is new.
            let all = words.text.split(whereSeparator: \.isWhitespace)
            guard let at = last.at, let from = words.cuts.first(where: { $0.at >= at })?.words, from < all.count else {
                stopped = nil
                return nil
            }
            stopped?.isOver = true
            return .ended(after(Words(all[from...].joined(separator: " "), tongue: words.tongue, breaks: words.breaks?.map { $0 - from }.filter { $0 > 0 }, mayBeNo: words.mayBeNo)))
        case .nothing: return last.isOver ? event : nil
        }
    }

    /// Writes the name as it should be, and tells whether it was all that was said.
    private static func called(_ event: Heard) -> (Heard, Bool) {
        func named(_ words: Words) -> (Words, Bool) {
            guard let call = Addressee.call(words.text, breaks: words.breaks) else { return (words, false) }
            // The name can be two words, and is one now.
            let less = count(words.text) - count(call.text)
            return (Words(call.text, other: words.other.map { Addressee.call($0)?.text ?? $0 }, tongue: words.tongue, breaks: call.breaks, mayBeNo: words.mayBeNo,
                          cuts: words.cuts.map { .init($0.words > 0 ? max(1, $0.words - less) : 0, at: $0.at) }), call.isAlone)
        }
        switch event {
        case .words(let text): return Addressee.call(text).map { (.words($0.text), $0.isAlone) } ?? (event, false)
        case .paused(let words): let (words, isAlone) = named(words); return (.paused(words), isAlone)
        case .missed(let words): return (.missed(named(words).0), false)
        case .ended(let words): let (words, isAlone) = named(words); return (.ended(words), isAlone)
        default: return (event, false)
        }
    }

    /// Only the name was said. That is like the shortcut: what comes next is for Volaire, in a call too.
    private func called(_ event: Heard) {
        guard case .ended = event else { return }
        // Nothing has come of it, so there is nothing to end but the sound.
        stopped = nil
        take(.nothing, Words(""))
        pass()
        (addressed, hearsCall) = (Date() + 10, false)
        // While Volaire works, it listens anyway.
        if attentive != .distantFuture { rest(after: 45) }
    }

    private static func text(of event: Heard) -> String {
        switch event {
        case .words(let text): text
        case .paused(let words), .ended(let words): words.text
        default: ""
        }
    }

    private static func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
    /// Its words by their letters.
    private static func pieces(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map { plain(String($0)) } }

    /// What is being said. Words can also come without a sound before them, when the listener had given up on it.
    private func ongoing() -> Sentence {
        if let last = sentences.last, last.end == nil { return last }
        return begin()
    }

    @discardableResult private func begin() -> Sentence {
        // The press for a stop is also for what follows it.
        isInvited = Date() < addressed || stopped?.isInvited == true
        let sound = othersSound()
        hearsCall = !isInvited && !sound.recording.isEmpty && look == nil
        // Volaire can also work because of words that turn out to be for somebody else. Then all is as it was before them.
        let cause = isWanted ? nil : task?.cause
        sentenceCount += 1
        // Without anyone who can tell, a quiet room is the only sign.
        let sentence = Sentence(sentenceCount, sound, isInvited: isInvited || judge == nil && sound.isQuiet, attentive: cause?.attentive ?? attentive, closes: cause.map(\.closes) ?? closes)
        if isInvited { sentence.invitation = addressed }
        sentence.follows = stopped?.text
        // One that never ended has nothing to say any more.
        sentences.removeAll { $0.end == nil }
        sentences.append(sentence)
        // A noise is no reason to open a connection. When this Mac looks at the words first, there is time for it once they come.
        let trust = trust(sentence)
        if trust == .likely || trust == .none && look == nil { expect?() }
        return sentence
    }

    private func take(_ event: Heard, _ words: Words) {
        let sentence = ongoing()
        var (event, words) = (event, words), isWhole = true
        if case .words = event {
            isWhole = false
            // Whoever goes on speaking after the shortcut has pressed it for this.
            if Date() < addressed, Self.count(words.text) > sentence.length { sentence.invitation = addressed }
        }
        if !words.text.isEmpty { sentence.length = Self.count(words.text) }
        if !sentence.isInvited, !words.text.isEmpty {
            guard let (own, isAlone) = own(words, sentence, isWhole: isWhole) else { return }
            if isAlone { return called(event) }
            words = own
            switch event {
            case .words: event = .words(own.text)
            case .paused: event = .paused(own)
            case .ended: event = .ended(own)
            default: break
            }
        }
        switch event {
        case .ended, .nothing:
            sentence.end = event
            // What the recogniser has taken back since goes nowhere, whatever is said to the rest.
            if let waiting = sentence.waiting, Self.plain(Self.text(of: waiting)) != Self.plain(words.text) { sentence.waiting = nil }
        default: sentence.waiting = event
        }
        guard !words.text.isEmpty else { return }
        if sentence.words.text.isEmpty, let tally {
            self.tally?.heard += 1
            // It works. That it was opened proves nothing yet.
            tries = 0
            doubting?.cancel()
            doubt = nil
            if proven.insert(tally.name).inserted { defaults.set(Array(proven), forKey: "voiceMicrophones") }
        }
        if sentence.words.text.isEmpty, trust(sentence) == .none, look != nil { expect?() }
        sentence.words = words
        guard !sentence.isDone, !sentence.isInvited else { return }
        if isWhole { sentence.settled.insert(Self.plain(words.text)) }
        // The first words of a long sentence can already tell, and then more of it starts before its end.
        let count = Self.count(words.text)
        if look != nil, !sentence.hasYes {
            if !Addressee.isNamed(words) {
                // From the third word on, and then with every other one, so it can begin while someone still speaks.
                // While Volaire works it has begun already, and what is clearly for others is taken back all the same.
                // Once it has begun, no word goes on without a look.
                let hasBegun = trust(sentence) == .likely && !isCorrection(sentence)
                if isWhole || count > (hasBegun ? sentence.looked : max(2, sentence.looked + 1)) { look(at: words, of: sentence, isWhole: isWhole) }
                return
            }
            // Whoever is called by name need not wait.
            sentence.isNamed = true
            sentence.cleared.insert(Self.plain(words.text))
        }
        // Once the model has let it in, the rest may be judged as well, in a call too.
        if isWhole || sentence.verdicts.isEmpty && count > 4 { ask(sentence, words, isCleared: sentence.hasYes) }
    }

    /// Looks at the words on this Mac first. Most of what is said in a room is for somebody else, and much of that never leaves it.
    private func look(at words: Words, of sentence: Sentence, isWhole: Bool) {
        let key = Self.plain(words.text), count = Self.count(words.text), started = Date()
        // The end often brings nothing new after the last pause.
        guard let look, !sentence.isJudged(key), !isWhole || sentence.seen.insert(key).inserted else { return }
        let isCall = noticeCall(sentence)
        (sentence.looked, sentence.looks) = (count, sentence.looks + 1)
        // The first words are ruled out more easily, because more are to come. Of one that has begun, that would only hold up the rest.
        let answer = look(isCall ? withoutStop(words, sentence) : words, sentence.sound, lately.filter { $0.at.timeIntervalSinceNow > -90 }, isWhole || trust(sentence) == .likely)
        Task { [weak self] in
            let found = await answer.value
            guard let self else { return }
            sentence.looks -= 1
            trace?("look", "\(found.map { "\($0)" } ?? "nothing to go by") after \(String(format: "%.2f", Date().timeIntervalSince(started))) s: \(words.text)")
            // The microphone can be off by now.
            guard !sentence.isDone, sentences.contains(where: { $0 === sentence }) else { return pass() }
            // Or a look at more of the words has come first.
            let isNewest = isWhole || count == sentence.looked
            if !isCall, noticeCall(sentence) {
                // A call has begun meanwhile, and there more is for others.
                sentence.seen.remove(key)
                return isNewest ? self.look(at: words, of: sentence, isWhole: isWhole) : pass()
            }
            if found != .other { sentence.cleared.insert(key) }
            guard isNewest else { return pass() }
            if found == .likely { sentence.isLikely = true }
            if found != .other { sentence.isPossible = true }
            switch found {
            case .likely:
                // Once about the first words, so the question about all of them need not wait.
                if isWhole || !sentence.verdicts.contains(where: { $0.answer == .open || $0.answer == .yes }) { ask(sentence, words, isCleared: true) }
            case .open: if isWhole || count > 4 && sentence.verdicts.isEmpty { ask(sentence, words, isCleared: true) }
            // The first words rule nothing out. The rest is still to come.
            case .other:
                guard isWhole, !sentence.isJudged(key) else { break }
                // This Mac would say the same each time. Whoever says it twice, with nobody else to be heard, gets an answer from the model.
                if isSaidAgain(words, sentence) {
                    ask(sentence, words, isCleared: true)
                    break
                }
                sentence.kept.insert(key)
                sentence.verdicts.append((key, .no))
            case nil:
                if !sentence.sound.recording.isEmpty { hearsCall = !isInvited }
                if isWhole || count > 4 && sentence.verdicts.isEmpty { ask(sentence, words, hasLooked: true) }
            }
            pass()
        }
    }

    /// Whoever says “stop” in a call often goes on talking to the others. With the stop in front, talk looks like a request.
    private func withoutStop(_ words: Words, _ sentence: Sentence) -> Words {
        guard let stop = sentence.follows.map(Self.pieces), Self.pieces(words.text).starts(with: stop), Self.count(words.text) > stop.count else { return words }
        func rest(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).dropFirst(stop.count).joined(separator: " ") }
        return Words(rest(words.text), other: words.other.map(rest), tongue: words.tongue, breaks: words.breaks?.map { $0 - stop.count }.filter { $0 > 0 }, mayBeNo: words.mayBeNo)
    }

    /// It was said a moment ago too, and nothing came of it. In a song or a call that means nothing.
    private func isSaidAgain(_ words: Words, _ sentence: Sentence) -> Bool {
        guard sentence.sound.isQuiet, othersSound().isQuiet, let last = lately.last, !last.isAimed, !last.isFromCall, last.at.timeIntervalSinceNow > -memory else { return false }
        return Self.isSame(Self.pieces(words.text), Self.pieces(last.text))
    }

    /// Whoever has to say it again often adds one of these. They tell nothing.
    private nonisolated static let polite: Set<String> = ["volaire", "hey", "ok", "okay", "so", "please", "can", "could", "you", "just", "now", "lütfen", "hadi", "şimdi"]

    /// Whether they are nearly the same: one of them has all the words of the other, and at most two more. “Open the window” and “open the budget” are not.
    /// Talk can begin with the same two words, as in “it is … it is cancer”. So with fewer than three in common, there are none on top.
    nonisolated static func isSame(_ words: [String], _ before: [String]) -> Bool {
        let one = words.filter { !$0.isEmpty && !polite.contains($0) }, other = before.filter { !$0.isEmpty && !polite.contains($0) }, more = abs(one.count - other.count)
        let both = Set(one).intersection(other).count, all = Set(one).union(other).count
        return both == min(Set(one).count, Set(other).count) && more < 3 && all - both < 3 && both > (more > 0 || all > both ? 2 : 1)
    }

    /// A call can begin in the middle of a sentence.
    @discardableResult private func noticeCall(_ sentence: Sentence) -> Bool {
        guard sentence.sound.recording.isEmpty else { return true }
        let sound = othersSound()
        guard !sound.recording.isEmpty else { return false }
        (sentence.sound, hearsCall) = (sound, look == nil)
        return true
    }

    /// In a call, only what follows the name is for Volaire. What was said in the same breath before it stays on this Mac.
    /// Nil while nobody can tell where the name begins. It also tells whether nothing has followed the name yet.
    private func own(_ words: Words, _ sentence: Sentence, isWhole: Bool) -> (Words, isAlone: Bool)? {
        // Who begins with the name means all of it.
        guard !sentence.sound.recording.isEmpty, Addressee.call(words.text) == nil else { return (words, false) }
        let all = words.text.split(whereSeparator: \.isWhitespace), pieces = Self.pieces(words.text), name = Addressee.place(in: all)
        let breaks = (words.breaks ?? sentence.breaks).filter { $0 > 0 && $0 < all.count }
        func rest(_ from: Int, _ count: Int = .max) -> String { all.dropFirst(from).prefix(count).joined(separator: " ") }
        func isCall(_ at: Int) -> Bool { Addressee.call(rest(at, 8)) != nil }
        /// Remembers what is for Volaire, and what was said before it.
        func found(_ own: Words, at: Int = .max) -> (Words, isAlone: Bool) {
            sentence.called = (at, Array(pieces.prefix(at)), own)
            return (own, false)
        }
        // It is where it was, as long as nothing before it has changed. Otherwise the last pause before it counts.
        // “We could meet in the … valley” is a hesitation, so words that only sound like the name need a new sentence.
        let before = sentence.called.flatMap { $0.at < all.count && pieces.starts(with: $0.before) ? $0.at : nil }
        if let from = before.flatMap({ isCall($0) ? $0 : nil }) ?? breaks.last(where: { from in name.map { $0 >= from } == true || ".?!".contains(all[from - 1].last!) && isCall(from) }) {
            // The other hearing may have cut the words elsewhere, so it is left out as well.
            let left = breaks.map { $0 - from }.filter { $0 > 0 }, call = Addressee.call(rest(from), breaks: left)
            let own = Words(call?.text ?? rest(from), tongue: words.tongue, breaks: call?.breaks ?? left, mayBeNo: words.mayBeNo)
            // The recogniser can write anew what was said before a pause, and there can have been another one since. So half a sentence has to begin with the name.
            guard isWhole || call != nil else { return nil }
            return call?.isAlone == true ? (own, true) : found(own, at: from)
        }
        // The next pause tells where the breath with the name began.
        guard isWhole else { return name == nil && sentence.called == nil ? (words, false) : nil }
        // Only the second hearing has the name. It cuts the words elsewhere, so what followed the name is taken from there.
        if name == nil, let from = breaks.last, let other = words.other?.split(whereSeparator: \.isWhitespace), let name = Addressee.call(words.other ?? "") == nil ? Addressee.place(in: other) : 0 {
            let mine = other[name...].joined(separator: " "), call = Addressee.call(mine)
            return found(call?.isAlone == false ? Words(call?.text ?? mine, tongue: words.tongue, breaks: [], mayBeNo: words.mayBeNo) : Words(rest(from), other: mine, tongue: words.tongue, breaks: [], mayBeNo: words.mayBeNo))
        }
        if let called = sentence.called {
            // The name is gone. What had followed it tells where it was, or else the pause does. Talk can begin with the same words, so nothing before the old place counts.
            let known = Self.pieces(called.words.text), start = known.dropFirst((Addressee.place(in: called.words.text.split(whereSeparator: \.isWhitespace)) ?? known.count) + 1).prefix(3), earliest = before ?? breaks.last ?? 0
            if start.count > 1, let from = pieces.indices.last(where: { at in at >= earliest && pieces[at...].starts(with: start) && breaks.contains { (at - 2...at).contains($0) } }) {
                return found(Words("Volaire, " + rest(from), tongue: words.tongue, breaks: breaks.map { $0 - from + 1 }.filter { $0 > 1 }, mayBeNo: words.mayBeNo), at: from)
            }
            if let before, breaks.last == before { return found(Words(rest(before), tongue: words.tongue, breaks: breaks.map { $0 - before }.filter { $0 > 0 }, mayBeNo: words.mayBeNo), at: before) }
            // Nothing is where it was. What is known from before still counts, and nothing else.
            return (called.words, false)
        }
        return (words, false)
    }

    /// In a call, much is said that is nobody's business. So nothing of it is sent, unless Volaire is called by its name,
    /// or this Mac has looked at the words and cannot rule out that they are for Volaire.
    private func ask(_ sentence: Sentence, _ words: Words, isCleared: Bool = false, hasLooked: Bool = false) {
        let key = Self.plain(words.text)
        guard !sentence.isJudged(key) else { return }
        // Someone may talk for minutes. The end is always judged, and until then now and then is enough.
        if sentence.end == nil, sentence.verdicts.count(where: { $0.answer == .open }) > 1 || sentence.verdicts.count > 3 && sentence.asked.timeIntervalSinceNow > -5 {
            // So the end has to be looked at once more.
            sentence.seen.remove(key)
            return
        }
        noticeCall(sentence)
        guard let judge, sentence.sound.recording.isEmpty || isCleared || Addressee.isNamed(words) else {
            // The call has begun in the middle of the sentence.
            if judge != nil, look != nil, !hasLooked { return look(at: words, of: sentence, isWhole: sentence.settled.contains(key)) }
            return sentence.verdicts.append((key, .no))
        }
        let index = sentence.verdicts.count
        sentence.told.insert(key)
        sentence.verdicts.append((key, .open))
        sentence.asked = Date()
        let asked = Date(), answer = judge(words, sentence.sound, context)
        sentence.questions.append(answer)
        Task { [weak self] in
            let isAimed = await answer.value
            guard let self else { return }
            trace?("aimed", "\(isAimed.map { $0 ? "yes" : "no" } ?? "no answer") after \(String(format: "%.2f", Date().timeIntervalSince(asked))) s: \(words.text)")
            sentence.verdicts[index].answer = isAimed.map { $0 ? .yes : .no } ?? .missing
            pass()
        }
    }

    /// What the model gets to know of the time before. Of other people's talk that is one sentence at most, the last one, and nothing from a call.
    /// Of one that this Mac has ruled out it only learns that there was one.
    private var context: [Addressee.Line] {
        let lines = lately.filter { !$0.isFromCall && $0.at.timeIntervalSinceNow > -90 }.suffix(4)
        return lines.enumerated().filter { $0.element.isAimed || $0.offset == lines.count - 1 }.map { $0.element.isKept ? Addressee.Line(text: "", isAimed: false, isKept: true, at: $0.element.at) : $0.element }
    }

    private nonisolated static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    // MARK: Whom it is for

    /// The user wants the task that runs. They have typed it, or it is certain by now that the words were theirs.
    private var isWanted: Bool { task?.cause.map { $0.isKnown || $0.isInvited || $0.isDone } ?? true }

    /// It was said during a task that the user wants. A step of that can be waiting for a yes.
    private func isAboutTask(_ sentence: Sentence) -> Bool { isWanted && task.map { sentence.number > $0.after } == true }
    /// Volaire works on it, so this can be a correction and goes on at once.
    private func isCorrection(_ sentence: Sentence) -> Bool { attentive == .distantFuture && isAboutTask(sentence) }

    /// Why this Mac lets words through before the model has said anything: because of what is going on, or only because they sound like a request.
    private enum Reason { case moment, guess }

    /// Somebody else was talked to less than a minute before, or since. It counts when the words were said: that minute can run out while they wait for their answer.
    private func followsTalk(_ sentence: Sentence) -> Bool { talked.timeIntervalSince(sentence.began) > -aftermath }

    private func reason(_ sentence: Sentence) -> Reason? {
        // With music, a video or a call, only the model can tell.
        guard sentence.sound.isQuiet else { return nil }
        if sentence.isNamed { return .moment }
        if followsTalk(sentence) {
            // Then nothing goes into a running task by itself, also not while one of its steps waits for a yes.
            if task != nil, task?.cause !== sentence { return nil }
        } else if isCorrection(sentence) || sentence.isExpected && (look == nil || sentence.isPossible) { return .moment }
        return sentence.isLikely ? .guess : nil
    }

    /// Whether these words may go further without a yes about them: this Mac has not ruled them out, or need not look at them at all.
    private func isSeen(_ key: String, _ sentence: Sentence) -> Bool { look == nil || sentence.hasYes || isCorrection(sentence) || sentence.cleared.contains(key) }

    /// What an answer means now.
    private func answer(_ verdict: (words: String, answer: Sentence.Verdict), _ sentence: Sentence) -> Sentence.Verdict {
        guard verdict.answer == .missing || verdict.answer == .no else { return verdict.answer }
        let reason = reason(sentence)
        // “Look up blue” can mean anything. People think while they speak, so a no to that waits for the rest, if there is a reason to.
        func counts(_ words: String) -> Bool { reason == nil || sentence.settled.contains(words) || sentence.end != nil && words == Self.plain(sentence.words.text) }
        // When none came, the one before it counts. Without any, whoever has just asked for something in a quiet room is the user. A guess is no reason to think so.
        if verdict.answer == .missing, let reason, isSeen(verdict.words, sentence), sentence.verdicts.last(where: { $0.answer == .yes || $0.answer == .no && counts($0.words) }).map({ $0.answer == .yes }) ?? (reason == .moment) { return .yes }
        return counts(verdict.words) ? .no : .unsure
    }

    /// About all of the words so far.
    private func verdict(_ sentence: Sentence) -> Sentence.Verdict? {
        let key = Self.plain(sentence.words.text)
        return sentence.verdicts.last { $0.words == key }.map { answer($0, sentence) }
    }

    /// A yes about fewer words lets it in, and a no about them counts until somebody knows better. The answer to all of them comes first,
    /// also when one about other words came in after it.
    private func isAimed(_ sentence: Sentence) -> Bool? {
        for answer in [verdict(sentence)] + sentence.verdicts.reversed().lazy.map({ self.answer($0, sentence) }) where answer == .yes || answer == .no { return answer == .yes }
        return nil
    }

    private func trust(_ sentence: Sentence) -> Trust {
        if sentence.isInvited { return .full }
        return isAimed(sentence) ?? (reason(sentence) != nil) ? .likely : .none
    }

    /// Passes on what is certain enough, in the order in which it was said.
    private func pass() {
        defer { current = nil }
        while let sentence = sentences.first {
            current = sentence
            askAgain()
            if !sentence.isDone {
                let trust = trust(sentence), isAimed = isAimed(sentence)
                if trust != .none || sentence.hasBegun {
                    isMeant = trust == .full || isAimed == true
                    isGuess = !isMeant && reason(sentence) != .moment
                }
                // More words, and the model has said that all of them are for Volaire. So it begins anew. A yes about the first ones says nothing about “… stop”,
                // and no answer at all says nothing either.
                let words = Self.plain(sentence.words.text)
                if let failed = sentence.failed, isMeant, words != failed, sentence.verdicts.last(where: { $0.words == words })?.answer == .yes { (sentence.failed, sentence.hasBegun) = (nil, false) }
                if trust != .none, sentence.failed == nil {
                    if !sentence.hasBegun {
                        (sentence.hasBegun, began) = (true, sentence.began)
                        give(.began)
                    }
                    // Every word that goes any further passes here.
                    if trust == .full || verdict(sentence) == .yes || isSeen(Self.plain(sentence.words.text), sentence), let waiting = sentence.waiting {
                        sentence.waiting = nil
                        if case .paused(let said) = waiting, LiveSession.isStop(said, after: []) { sentence.stop = Self.plain(said.text) }
                        sentence.given = Self.plain(sentence.words.text)
                        give(waiting)
                    }
                    if isMeant, !sentence.isKnown, !sentence.isDone {
                        sentence.isKnown = true
                        // It may have been said before the task was typed that it goes into. What came after it can still be about it.
                        if let task { self.task?.after = min(task.after, sentence.number) }
                        meant?()
                        askAgain()
                    }
                } else if trust == .none, sentence.hasBegun, isAimed == false { takeBack(sentence) }
            }
            guard let end = sentence.end else { return }
            if case .ended(let said) = end {
                let verdict = verdict(sentence), isAimed = sentence.isInvited || verdict == .yes
                // Nothing comes after it before that is clear. But nobody waits when nothing is on its way.
                guard sentence.isDone || isAimed || verdict == .no || sentence.looks == 0 && verdict != .open else { return }
                if !sentence.isDone {
                    if !isAimed { talked = Date() }
                    lately = lately.suffix(5) + [Addressee.Line(text: said.text, isAimed: isAimed, isFromCall: !isAimed && !sentence.sound.recording.isEmpty,
                                                              isKept: !isAimed && !sentence.told.contains(Self.plain(said.text)))]
                }
                if sentence.failed != nil {
                    // Nothing has come of it, and nothing was added.
                } else if !sentence.isDone, isAimed {
                    spoke(said.tongue)
                    give(end)
                } else if !sentence.isDone, sentence.hasBegun { takeBack(sentence) }
            } else if sentence.hasBegun, sentence.failed == nil, !sentence.isDone { give(end) }
            sentences.removeAll { $0 === sentence }
        }
    }

    /// It was for someone else, so whatever it has started is taken back. The rest of it can still be for Volaire.
    private func takeBack(_ sentence: Sentence) {
        (sentence.hasBegun, sentence.isKnown, sentence.waiting) = (false, false, nil)
        takingBack = (true, false)
        give(.nothing)
        let hasEnded = takingBack.hasEnded
        takingBack = (false, false)
        guard hasEnded else {
            // Volaire still works, so that was not because of these words.
            if task?.cause === sentence { task?.cause = nil }
            return
        }
        // The work before it can have ended at the same moment. Volaire does nothing now, whatever was going on then.
        (attentive, task) = (min(sentence.attentive, Date() + 8), nil)
        for next in sentences where next !== sentence { (next.attentive, next.closes) = (attentive, sentence.closes) }
        guard isOpen else { return }
        // The microphone goes off when it would have without these words.
        close(at: staysOn && judge != nil ? nil : sentence.closes.map { max($0, Date() + 2) })
    }

    /// This Mac has ruled words out without knowing that they can be a correction. “No, the red ones” sounds like talk between people then.
    /// Or the yes to the beginning of them has come only now, while somebody still speaks. A question on the screen can wait for hours, and after a while words are looked at as usual.
    private func askAgain() {
        for sentence in sentences where !sentence.kept.isEmpty && !sentence.isDone && (sentence.hasYes || isAboutTask(sentence) && Date() < attentive && !noticeCall(sentence)) {
            for index in sentence.verdicts.indices where sentence.kept.contains(sentence.verdicts[index].words) { sentence.verdicts[index].answer = .void }
            // The recogniser can go back to them, and by then it can be different again.
            sentence.seen.subtract(sentence.kept)
            sentence.kept = []
            ask(sentence, sentence.words, isCleared: true)
        }
    }

    private func give(_ event: Heard) {
        switch event {
        case .words(let text): (words, newest) = (text, event)
        case .ended:
            (words, newest) = ("", nil)
            tally?.meant += 1
        case .nothing: (words, newest) = ("", nil)
        default: newest = event
        }
        heard?(event)
    }

    /// Apps are often called something that sounds like another word.
    private static func names() -> [String] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        let installed = ["/Applications", "/System/Applications"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }
        var seen = Set<String>()
        return Array((["Volaire"] + running + installed).filter { seen.insert($0).inserted }.prefix(100))
    }

    // MARK: Languages

    /// What the microphone listens for now, in this order, and which of them the last words were in.
    @ObservationIgnored private var order: [Locale] = []
    @ObservationIgnored private var spokenLast = 0

    /// The languages to listen for, the expected one first.
    private var tongues: [Locale] {
        let used = languages.filter { $0.used && $0.ready }.map(\.locale)
        guard let language else { return used }
        // One that is not loaded yet says so when the microphone opens.
        return used.isEmpty ? [language] : used.filter { $0 == language } + used.filter { $0 != language }
    }

    private func spoke(_ tongue: Int) {
        guard tongue != spokenLast, order.indices.contains(tongue) else { return }
        spokenLast = tongue
        language = order[tongue]
        defaults.set(order[tongue].identifier, forKey: "voiceLanguage")
    }

    /// All of the user's languages that the Mac has loaded, unless they left one out.
    private func findLanguages() async {
        guard #available(macOS 26, *) else { return }
        var found: [Language] = []
        for locale in await Scribe.languages(like: Locale.preferredLanguages + ["en-US"]) { found.append(Language(locale: locale, ready: await Scribe.isReady(locale), used: false)) }
        arrange(found)
    }

    /// English is there for those who have no language of their own that the Mac knows. More than three cost too much for what they bring.
    func arrange(_ found: [Language]) {
        let chosen = defaults.stringArray(forKey: "voiceLanguages"), last = defaults.string(forKey: "voiceLanguage")
        var count = 0
        languages = found.map { one in
            var one = one
            one.used = one.ready && count < 3 && (chosen?.contains(one.locale.identifier) ?? true)
            if one.used { count += 1 }
            return one
        }
        // Whatever was chosen can be gone since.
        if count == 0, let first = languages.firstIndex(where: \.ready) { languages[first].used = true }
        let used = languages.filter(\.used)
        language = (used.first { $0.locale.identifier == last } ?? used.first ?? languages.first)?.locale
    }

    /// Switches a language on or off. One that is missing is fetched from Apple, and the user asks for that by choosing it.
    func choose(_ locale: Locale) {
        guard let index = languages.firstIndex(where: { $0.locale == locale }) else { return }
        let wasOpen = isInUse, isNew = !languages[index].ready
        // The last one stays.
        if languages[index].used, languages.count(where: \.used) < 2 { return }
        close()
        languages[index].used.toggle()
        defaults.set(languages.filter { $0.used }.map(\.locale.identifier), forKey: "voiceLanguages")
        if languages[index].used {
            language = locale
            defaults.set(locale.identifier, forKey: "voiceLanguage")
        } else if language == locale { language = languages.first(where: \.used)?.locale }
        guard #available(macOS 26, *), isNew else {
            if wasOpen { open() }
            return
        }
        state = .loading(Self.name(locale))
        let mine = number
        Task {
            let loaded = (try? await Scribe.load(locale)) != nil
            await findLanguages()
            // The panel may be closed by now, or another language chosen.
            guard mine == number else { return }
            state = loaded ? .off : .failed(.missing(Self.name(locale)))
            if loaded, wasOpen { open() }
        }
    }

    static func name(_ locale: Locale) -> String {
        let code = locale.language.languageCode?.identifier ?? locale.identifier
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? locale.identifier
    }
}
