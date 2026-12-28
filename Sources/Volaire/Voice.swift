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
    @ObservationIgnored private let makeEar: @MainActor () throws -> any Ear
    @ObservationIgnored private let othersSound: @Sendable () -> OtherSound
    /// Who reads English. Nil when this Mac does not have it, or not yet.
    @ObservationIgnored private let reader: @MainActor () -> (any Reads)?
    /// Finds out whether words were meant for Volaire. Nil means that nobody can tell.
    @ObservationIgnored var judge: ((Words, OtherSound, [Addressee.Line]) -> Task<Bool?, Never>)?
    /// Somebody speaks, and it will have to be judged.
    @ObservationIgnored var expect: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listener: (any Listening)?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// Counts openings, so nothing comes in from a microphone that is already closed.
    @ObservationIgnored private var number = 0
    /// The user pressed the shortcut, so what is said until then is for Volaire.
    @ObservationIgnored var addressed = Date.distantPast
    /// Until then, words in a quiet room are most likely for Volaire. After that they have to be judged before anything comes of them.
    @ObservationIgnored private var attentive = Date.distantPast
    /// The newest words came after the shortcut, and not by themselves.
    @ObservationIgnored private(set) var isInvited = false
    /// What is being said, after sentences whose verdict is still on its way.
    @ObservationIgnored private var sentences: [Sentence] = []
    /// What was heard lately, for Volaire or not. Nothing of a call, and gone with the microphone.
    @ObservationIgnored private var lately: [Addressee.Line] = []
    /// When somebody last said something that was not for Volaire.
    @ObservationIgnored private var talked = Date.distantPast
    /// When the microphone goes off. Nil while Volaire works.
    @ObservationIgnored private var closes: Date?
    /// Words are being taken back, and whether that has ended what they had started.
    @ObservationIgnored private var takingBack: (Bool, hasEnded: Bool) = (false, false)
    /// The user is in a call, and nobody has asked Volaire to listen to what comes now.
    private(set) var hearsCall = false
    /// Nothing comes of the words being said, or not yet.
    var ignores: Bool { sentences.last.map { $0.isDone || $0.trust == .none } ?? false }
    /// What has been passed on of the words being said. Nil between two requests.
    @ObservationIgnored private var newest: Heard?
    /// When the sentence started that is being passed on.
    @ObservationIgnored private(set) var began = Date.distantPast
    /// Listens as long as the panel is open, not just for a while after a request.
    private(set) var staysOn: Bool

    /// Something somebody says, from the first sound to the silence after it.
    private final class Sentence {
        /// How certain it is that it is for Volaire.
        enum Trust {
            /// The user asked for the microphone just now.
            case full
            /// Volaire works or has just finished, and the room is quiet. It starts at once, but does not end before the verdict.
            /// So nothing that counts can happen, and a no takes it back.
            case likely
            /// Nothing comes of it without a yes.
            case none
        }
        /// `unsure` is a no about the first few words of a sentence that is likely to be for Volaire. People think while they speak.
        enum Verdict { case open, yes, no, unsure }
        var trust: Trust
        /// The room was quiet when it began.
        let isLikely: Bool
        /// A call can begin later.
        var sound: OtherSound
        let began = Date()
        /// How the microphone was before it: until when words most likely are for Volaire, and when it goes off.
        let attentive: Date, closes: Date?
        /// By the letters of the words that were judged, in the order of asking. The words grow while someone speaks.
        var verdicts: [(words: String, answer: Verdict)] = []
        /// The words at each pause. A no about them is one, whenever it was asked for.
        var settled: Set<String> = []
        var words = Words("")
        /// About all of the words so far.
        var verdict: Verdict? { verdicts.last { $0.words == Voice.plain(words.text) }?.answer }
        /// The newest one there is, which can be about fewer words.
        var latest: Verdict? { verdicts.last { $0.answer != .open && $0.answer != .unsure }?.answer }
        /// Volaire knows that someone speaks, and that it is for it.
        var hasBegun = false, isKnown = false
        /// The newest words that have not been passed on, and how it ended.
        var waiting: Heard?, end: Heard?
        /// Nothing more comes of it.
        var isDone = false
        /// How many words there were at each pause.
        var breaks: [Int] = []
        /// In a call: nothing of it has left this Mac, and at which word somebody called Volaire.
        var isPrivate = false, called: Int?
        var asked = Date.distantPast

        init(_ trust: Trust, _ sound: OtherSound, attentive: Date, closes: Date?) {
            (self.trust, isLikely, self.sound, self.attentive, self.closes) = (trust, trust == .likely, sound, attentive, closes)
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
        staysOn = defaults.bool(forKey: "voiceStaysOn")
    }

    /// Other apps make sound, or people talk to each other. So not every word is the user's.
    var hasCompany: Bool { isTalkedOver || !othersSound().isQuiet }
    /// Something was said a moment ago that was not for Volaire.
    private var isTalkedOver: Bool { talked.timeIntervalSinceNow > -60 }
    static var isPossible: Bool { if #available(macOS 26, *) { true } else { false } }
    var isOpen: Bool { state == .on || state == .opening }

    /// Loads the recogniser ahead of the first words. Does not touch the microphone.
    func warm() {
        guard #available(macOS 26, *), Self.isPossible else { return }
        Task {
            await findLanguages()
            guard wanted, language != nil else { return }
            _ = reader()
            await (try? Scribe(tongues))?.end()
        }
    }

    // MARK: On and off

    /// The microphone button.
    func toggle() {
        if isOpen {
            wanted = false
            close()
        } else {
            wanted = true
            open()
        }
        defaults.set(wanted, forKey: "voice")
    }

    /// The panel was called up, so the next words are for Volaire.
    func summon() { if wanted { open() } }

    /// Whether the microphone stays on as long as the panel is open.
    func stayOn(_ on: Bool) {
        staysOn = on
        defaults.set(on, forKey: "voiceStaysOn")
        guard isOpen else { return }
        // While Volaire works, it stays on anyway.
        if on { closing?.cancel() } else if attentive != .distantFuture { rest(after: 8) }
    }

    private func open() {
        // The recogniser would bring what was said before the shortcut along with the next words. That was not for Volaire.
        if isOpen, ignores { close() }
        addressed = Date() + 10
        hearsCall = false
        rest(after: 45)
        if isOpen { return wonder() }
        doubt = nil
        if case .loading = state { return }
        guard #available(macOS 26, *) else { return state = .failed(.unsupported) }
        number += 1
        let mine = number
        state = .opening
        Task {
            // Known since the start of the app, unless that was a moment ago.
            if language == nil { await findLanguages() }
            guard mine == number, state == .opening else { return }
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
                if english == nil { Task { await self.read(with: listener, mine) } }
                let reader = Task { for await event in events where mine == number { hear(event) } }
                defer { sink.finish(); reader.cancel() }
                try await listener.run()
                if mine == number { close() }
            } catch {
                guard mine == number else { return }
                close()
                state = .failed(error as? VoiceIssue ?? .microphone)
                wentOff?("Listening failed: \((error as? VoiceIssue ?? .microphone).localizedDescription)")
            }
        }
    }

    /// macOS prepares the reader when it sees it for the first time, and nobody waits for that. It joins in when it is ready.
    @available(macOS 26, *)
    private func read(with listener: Listener, _ mine: Int) async {
        for _ in 0..<60 {
            guard (try? await Task.sleep(for: .seconds(1))) != nil, mine == number else { return }
            guard let english = reader() else { continue }
            isRead = true
            return await listener.use(english)
        }
    }

    /// Nobody can tell whether a sentence was over that is cut off here. So it does not run, and is given back.
    func close() {
        let last = newest
        newest = nil
        (sentences, lately, talked, closes) = ([], [], .distantPast, nil)
        number += 1
        closing?.cancel()
        let listener = listener
        self.listener = nil
        Task { await listener?.close() }
        state = .off
        (words, level) = ("", 0)
        doubting?.cancel()
        // Long enough to read it.
        if doubt != nil { doubting = Task { [weak self] in if (try? await Task.sleep(for: .seconds(12))) != nil { self?.doubt = nil } } }
        if let tally { wentOff?(Self.sum(tally.name, Date().timeIntervalSince(tally.since), tally.heard, tally.meant, tally.loudest) + (isRead || tally.heard == 0 ? "" : ", with dictation alone")) }
        tally = nil
        guard let last else { return }
        heard?(.nothing)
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

    /// Someone is saying something to Volaire, or may have done so.
    private var isAwaited: Bool { newest != nil || sentences.contains { !$0.isDone && $0.verdict == .open } }
    /// Or may be about to.
    private var isBusy: Bool { isAwaited || sentences.contains { !$0.isDone && $0.end == nil } }

    /// Volaire works, so corrections can come at any time.
    func stay() {
        attentive = .distantFuture
        close(at: nil)
    }

    /// The work has ended. A follow-up needs no shortcut.
    /// `led` means that something came of it. Talk in the room would otherwise keep the microphone on for ever.
    func workEnded(asking: Bool, led: Bool) {
        // Words that were taken back are no work that ended, and the rest of the sentence can still be for Volaire.
        guard !takingBack.0 else { return takingBack.hasEnded = true }
        guard isOpen else { return }
        let isUseless = judge == nil ? !othersSound().isQuiet || !(asking || led || isInvited) : !(asking || led || isInvited || staysOn)
        // What is still being said, or judged, may be the next request.
        if isUseless, !isBusy { close() } else { rest(after: asking ? 30 : 8, briefly: isUseless, upTo: Self.conversation) }
    }

    /// The rest of what is being said has no meaning any more.
    func drop() {
        guard !takingBack.0 else { return }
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
        switch event {
        case .ready:
            state = .on
            tally = (Date(), Microphone.name ?? "?", 0, 0, 0)
            wonder()
            heard?(event)
            return
        case .began: begin()
        case .words(let text): take(event, Words(text))
        case .paused(let said):
            let sentence = sentences.last
            if let sentence, ignores || sentences.count > 1 { stop(said, sentence) }
            sentence?.breaks.append(Self.count(said.text))
            take(event, said)
        case .ended(let said):
            // The shortcut covers one request.
            addressed = .distantPast
            // It starts at once in a quiet room, but its end waits for the verdict. A stop at its end does not.
            if let sentence = sentences.last, sentence.trust == .likely, sentence.end == nil, !sentence.isDone { stop(said, sentence) }
            take(event, said)
        case .nothing: take(event, Words(""))
        }
        pass()
    }

    /// Writes the name as it should be, and tells whether it was all that was said.
    private static func called(_ event: Heard) -> (Heard, Bool) {
        func named(_ words: Words) -> (Words, Bool) {
            guard let call = Addressee.call(words.text, breaks: words.breaks) else { return (words, false) }
            return (Words(call.text, other: words.other.map { Addressee.call($0)?.text ?? $0 }, tongue: words.tongue, breaks: call.breaks, mayBeNo: words.mayBeNo), call.isAlone)
        }
        switch event {
        case .words(let text): return Addressee.call(text).map { (.words($0.text), $0.isAlone) } ?? (event, false)
        case .paused(let words): let (words, isAlone) = named(words); return (.paused(words), isAlone)
        case .ended(let words): let (words, isAlone) = named(words); return (.ended(words), isAlone)
        default: return (event, false)
        }
    }

    /// Only the name was said. That is like the shortcut: what comes next is for Volaire, in a call too.
    private func called(_ event: Heard) {
        guard case .ended = event else { return }
        // Nothing has come of it, so there is nothing to end but the sound.
        take(.nothing, Words(""))
        pass()
        (addressed, hearsCall) = (Date() + 10, false)
        // While Volaire works, it listens anyway.
        if attentive != .distantFuture { rest(after: 45) }
    }

    /// A stop must not wait for a verdict about what was said before it.
    private func stop(_ said: Words, _ sentence: Sentence) {
        guard LiveSession.isStop(said, after: said.breaks ?? sentence.breaks) else { return }
        drop()
        heard?(.paused(Words("Stop")))
    }

    private static func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    private func begin() {
        isInvited = Date() < addressed
        let sound = othersSound()
        hearsCall = !isInvited && !sound.recording.isEmpty
        // Without anyone who can tell, a quiet room is the only sign.
        let isLikely = sound.isQuiet && (judge == nil || !isTalkedOver && Date() < attentive)
        let sentence = Sentence(isInvited || isLikely && judge == nil ? .full : isLikely ? .likely : .none, sound, attentive: attentive, closes: closes)
        // One that never ended has nothing to say any more.
        sentences.removeAll { $0.end == nil }
        sentences.append(sentence)
        if sentence.trust != .full { expect?() }
    }

    private func take(_ event: Heard, _ words: Words) {
        // Words can also come without a sound before them, when the listener had given up on it.
        if sentences.last.map({ $0.end != nil }) ?? true { begin() }
        guard let sentence = sentences.last else { return }
        var (event, words) = (event, words)
        if sentence.trust != .full, let (own, isAlone) = own(words, sentence) {
            if isAlone { return called(event) }
            words = own
            switch event {
            case .words: event = .words(own.text)
            case .paused: event = .paused(own)
            case .ended: event = .ended(own)
            default: break
            }
        }
        var isWhole = true
        switch event {
        case .ended, .nothing: sentence.end = event
        case .words: (sentence.waiting, isWhole) = (event, false)
        default: sentence.waiting = event
        }
        guard !words.text.isEmpty else { return }
        if sentence.words.text.isEmpty, let tally {
            self.tally?.heard += 1
            doubting?.cancel()
            doubt = nil
            if proven.insert(tally.name).inserted { defaults.set(Array(proven), forKey: "voiceMicrophones") }
        }
        sentence.words = words
        guard !sentence.isDone, sentence.trust != .full else { return }
        // The first words of a long sentence can already tell, and then more of it starts before its end.
        if isWhole {
            let key = Self.plain(words.text)
            sentence.settled.insert(key)
            for index in sentence.verdicts.indices where sentence.verdicts[index].words == key && sentence.verdicts[index].answer == .unsure { sentence.verdicts[index].answer = .no }
        }
        if isWhole || sentence.verdicts.isEmpty && Self.count(words.text) > 4 { ask(sentence) }
    }

    /// In a call, only what follows the name is for Volaire. What was said in the same breath before it stays on this Mac.
    /// Nil when nothing has to be left out. It also tells whether nothing has followed the name yet.
    private func own(_ words: Words, _ sentence: Sentence) -> (Words, isAlone: Bool)? {
        guard !sentence.sound.recording.isEmpty else { return nil }
        func rest(_ text: String, _ from: Int) -> String {
            let all = text.split(whereSeparator: \.isWhitespace)
            return all.dropFirst(from).joined(separator: " ")
        }
        let breaks = words.breaks ?? sentence.breaks
        // Who begins with the name means all of it. “We could meet in the … valley” is a hesitation, so words that only sound like the name need a new sentence.
        if sentence.called == nil, Addressee.call(words.text) == nil {
            let all = words.text.split(whereSeparator: \.isWhitespace), isClear = Addressee.isNamed(Words(words.text))
            sentence.called = breaks.last { $0 > 0 && $0 < all.count && (isClear || ".?!".contains(all[$0 - 1].last!)) && Addressee.isNamed(Words(rest(words.text, $0))) }
        }
        guard let from = sentence.called, from < Self.count(words.text) else { return nil }
        // The other hearing may have cut the words elsewhere, so it is left out as well.
        let mine = rest(words.text, from), left = breaks.map { $0 - from }.filter { $0 > 0 }, call = Addressee.call(mine, breaks: left)
        return (Words(call?.text ?? mine, tongue: words.tongue, breaks: call?.breaks ?? left, mayBeNo: words.mayBeNo), call?.isAlone == true)
    }

    /// In a call, other people hear and say much that is nobody's business. So nothing of it is sent, unless Volaire is called by its name.
    private func ask(_ sentence: Sentence) {
        let words = sentence.words, key = Self.plain(words.text)
        guard sentence.verdict == nil else { return }
        // Someone may talk for minutes. The end is always judged, and until then now and then is enough.
        if sentence.end == nil, sentence.verdicts.count(where: { $0.answer == .open }) > 1 || sentence.verdicts.count > 3 && sentence.asked.timeIntervalSinceNow > -5 { return }
        let sound = othersSound()
        if sentence.sound.recording.isEmpty, !sound.recording.isEmpty { (sentence.sound, hearsCall) = (sound, true) }
        guard let judge, sentence.sound.recording.isEmpty || Addressee.isNamed(words) else {
            sentence.isPrivate = true
            return sentence.verdicts.append((key, .no))
        }
        sentence.isPrivate = false
        let index = sentence.verdicts.count
        sentence.verdicts.append((key, .open))
        sentence.asked = Date()
        let asked = Date(), answer = judge(words, sentence.sound, Array(lately.filter { $0.at.timeIntervalSinceNow > -90 }.suffix(4)))
        Task { [weak self] in
            let isAimed = await answer.value
            guard let self else { return }
            trace?("aimed", "\(isAimed.map { $0 ? "yes" : "no" } ?? "no answer") after \(String(format: "%.2f", Date().timeIntervalSince(asked))) s: \(words.text)")
            // Without an answer it is as before: in a quiet room it is the user.
            sentence.verdicts[index].answer = isAimed ?? sentence.isLikely ? .yes : sentence.settled.contains(key) || !sentence.isLikely ? .no : .unsure
            pass()
        }
    }

    private nonisolated static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Passes on what is certain enough, in the order in which it was said.
    private func pass() {
        while let sentence = sentences.first {
            // A no about fewer words counts until somebody knows better.
            let verdict = sentence.verdict, isNo = verdict == .no || verdict != .yes && sentence.latest == .no
            // A yes about fewer words lets it in. All of them are judged once more before it ends.
            if sentence.trust == .none, (verdict == .no ? .no : sentence.latest) == .yes { sentence.trust = .likely }
            if !sentence.isDone, sentence.trust != .none {
                isMeant = sentence.trust == .full || !isNo && (verdict == .yes || sentence.latest == .yes)
                if !sentence.hasBegun {
                    (sentence.hasBegun, began) = (true, sentence.began)
                    give(.began)
                }
                if sentence.trust == .likely, isNo { takeBack(sentence) } else if let waiting = sentence.waiting {
                    sentence.waiting = nil
                    give(waiting)
                }
                if isMeant, sentence.trust != .none, !sentence.isKnown, !sentence.isDone {
                    sentence.isKnown = true
                    meant?()
                }
            }
            guard let end = sentence.end else { return }
            if case .ended(let said) = end {
                guard sentence.isDone || sentence.trust == .full || verdict == .yes || verdict == .no else { return }
                if !sentence.isDone {
                    if verdict == .no { talked = Date() }
                    if !sentence.isPrivate { lately = lately.suffix(5) + [Addressee.Line(text: said.text, isAimed: verdict != .no)] }
                }
                if !sentence.isDone, sentence.trust != .none {
                    spoke(said.tongue)
                    give(end)
                }
            } else if sentence.hasBegun, !sentence.isDone { give(end) }
            sentences.removeAll { $0 === sentence }
        }
    }

    /// It was for someone else, so whatever it has started is taken back. The rest of it can still be for Volaire.
    private func takeBack(_ sentence: Sentence) {
        (sentence.trust, sentence.hasBegun, sentence.isKnown, sentence.waiting) = (.none, false, false, nil)
        takingBack = (true, false)
        give(.nothing)
        let hasEnded = takingBack.hasEnded
        takingBack = (false, false)
        // The microphone goes off when it would have without these words.
        guard hasEnded, isOpen else { return }
        attentive = sentence.attentive
        close(at: sentence.closes.map { max($0, Date() + 2) })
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
        let wasOpen = isOpen, isNew = !languages[index].ready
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
