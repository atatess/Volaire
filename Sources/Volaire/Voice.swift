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
    /// The user switched voice on, so it starts with the panel.
    private(set) var wanted: Bool
    /// The languages of this user that the Mac can recognise, and whether they are loaded.
    private(set) var languages: [(locale: Locale, ready: Bool)] = []
    private(set) var language: Locale?

    @ObservationIgnored var heard: ((Heard) -> Void)?
    /// Words that were cut off when the microphone went off.
    @ObservationIgnored var left: ((String) -> Void)?
    @ObservationIgnored var trace: ((String, String) -> Void)?
    @ObservationIgnored private let makeEar: @MainActor () throws -> any Ear
    @ObservationIgnored private let othersSound: @Sendable () -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listener: (any Listening)?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// Counts openings, so nothing comes in from a microphone that is already closed.
    @ObservationIgnored private var number = 0
    /// The user pressed the shortcut, so what is said until then is for Volaire.
    @ObservationIgnored var addressed = Date.distantPast
    /// The newest words came after the shortcut, and not by themselves.
    @ObservationIgnored private(set) var isInvited = false
    /// Other sound is playing, and nobody has asked Volaire to listen to what comes now.
    private(set) var hearsOthers = false
    /// The words being said have been dealt with.
    @ObservationIgnored private var isDone = false
    var ignores: Bool { hearsOthers || isDone }
    /// What has been passed on of the words being said. Nil between two requests.
    @ObservationIgnored private var newest: Heard?
    /// How many words there were at each pause of them.
    @ObservationIgnored private var breaks: [Int] = []

    init(defaults: UserDefaults = .standard, othersSound: @escaping @Sendable () -> Bool = OtherSound.isOn, ear: @escaping @MainActor () throws -> any Ear = { Microphone() }) {
        self.defaults = defaults
        self.othersSound = othersSound
        makeEar = ear
        wanted = defaults.bool(forKey: "voice")
    }

    /// Other apps make sound, so not every word is certain to be the user's.
    var hasCompany: Bool { othersSound() }
    static var isPossible: Bool { if #available(macOS 26, *) { true } else { false } }
    var isOpen: Bool { state == .on || state == .opening }

    /// Loads the recogniser ahead of the first words. Does not touch the microphone.
    func warm() {
        guard #available(macOS 26, *), Self.isPossible else { return }
        Task {
            await findLanguages()
            guard wanted, let language else { return }
            await (try? Scribe(language))?.end()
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

    private func open() {
        // The recogniser would bring what was said before the shortcut along with the next words. That was not for Volaire.
        if isOpen, ignores { close() }
        addressed = Date() + 10
        (hearsOthers, isDone) = (false, false)
        rest(after: 45)
        if isOpen { return }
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
                guard let language else { throw VoiceIssue.language("your language") }
                let (events, sink) = AsyncStream<Heard>.makeStream()
                let listener = Listener(language, names: Self.names(), ear: try makeEar()) { sink.yield($0) }
                self.listener = listener
                let reader = Task { for await event in events where mine == number { hear(event) } }
                defer { sink.finish(); reader.cancel() }
                try await listener.run()
                if mine == number { close() }
            } catch {
                guard mine == number else { return }
                close()
                state = .failed(error as? VoiceIssue ?? .microphone)
            }
        }
    }

    /// Nobody can tell whether a sentence was over that is cut off here. So it does not run, and is given back.
    func close() {
        let last = newest
        newest = nil
        number += 1
        closing?.cancel()
        let listener = listener
        self.listener = nil
        Task { await listener?.close() }
        state = .off
        words = ""
        guard let last else { return }
        heard?(.nothing)
        switch last {
        case .words(let text): left?(text)
        case .paused(let words): left?(words.text)
        default: break
        }
    }

    /// Switches the microphone off when nobody has said anything for this long.
    func rest(after seconds: Double) {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            if newest == nil { close() } else { rest(after: 5) }
        }
    }

    /// Volaire works, so corrections can come at any time.
    func stay() { closing?.cancel() }

    /// The work has ended. A follow-up needs no shortcut, unless other sound would be taken for it.
    /// `led` means that something came of it. Talk in the room would otherwise keep the microphone on for ever.
    func workEnded(asking: Bool, led: Bool) {
        guard isOpen else { return }
        if newest == nil, othersSound() || !(asking || led || isInvited) { close() } else { rest(after: asking ? 30 : 8) }
    }

    /// The rest of what is being said has no meaning any more.
    func drop() {
        isDone = true
        newest = nil
        words = ""
    }

    // MARK: Words

    /// Music, a video or a call is not talking to Volaire. Only a clear "stop" gets through.
    func hear(_ event: Heard) {
        var isStop = false
        switch event {
        case .ready: state = .on
        case .began:
            isInvited = Date() < addressed
            (hearsOthers, isDone) = (!isInvited && othersSound(), false)
            breaks = []
        case .words(let text): if !ignores { words = text }
        case .paused(let said):
            isStop = ignores && LiveSession.isStop(said, after: breaks)
            breaks.append(said.text.split(whereSeparator: \.isWhitespace).count)
        case .ended, .nothing: words = ""
        }
        trace?("voice", "\(event)")
        if isStop { heard?(.paused(Words("Stop"))) }
        var isOver = false
        switch event {
        case .ended:
            // The shortcut covers one request.
            addressed = .distantPast
            isOver = true
        case .nothing: isOver = true
        default: break
        }
        guard !ignores else { return }
        newest = isOver || event == .ready ? nil : event
        heard?(event)
    }

    /// Apps are often called something that sounds like another word.
    private static func names() -> [String] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        let installed = ["/Applications", "/System/Applications"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }
        var seen = Set<String>()
        return Array((running + installed).filter { seen.insert($0).inserted }.prefix(100))
    }

    // MARK: Languages

    /// The first of the user's languages that the Mac has loaded, unless they chose another one.
    private func findLanguages() async {
        guard #available(macOS 26, *) else { return }
        let known = await Scribe.languages(like: Locale.preferredLanguages + ["en-US"])
        var found: [(locale: Locale, ready: Bool)] = []
        for locale in known { found.append((locale, await Scribe.isReady(locale))) }
        languages = found
        let chosen = defaults.string(forKey: "voiceLanguage")
        language = found.first { $0.locale.identifier == chosen }?.locale ?? found.first(where: \.ready)?.locale ?? found.first?.locale
    }

    /// `load` lets macOS fetch a language from Apple. The user asks for that by choosing it.
    func choose(_ locale: Locale) {
        defaults.set(locale.identifier, forKey: "voiceLanguage")
        let wasOpen = isOpen
        close()
        language = locale
        guard #available(macOS 26, *), languages.first(where: { $0.locale == locale })?.ready == false else {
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
