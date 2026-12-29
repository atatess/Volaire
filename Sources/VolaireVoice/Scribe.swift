import AVFoundation
import Speech

public enum VoiceIssue: Error, Equatable, LocalizedError {
    case unsupported, language(String), missing(String), microphone, denied, stopped

    public var errorDescription: String? {
        switch self {
        case .unsupported: "Voice needs macOS 26 or later. You can still type."
        case .language(let name): "This Mac cannot recognise \(name) by itself."
        case .missing(let name): "This Mac has not loaded speech recognition for \(name) yet."
        case .microphone: "The microphone gives no sound. Check which one is chosen in System Settings > Sound."
        case .stopped: "Speech recognition stopped. Click the microphone to try again."
        case .denied: "Volaire may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone."
        }
    }
}

/// Turns 16 kHz sound into words, all on this Mac. macOS does the work and keeps nothing.
///
/// Two recognisers listen to the same sound. Dictation is first: it writes word by word, knows the names it is given
/// and speaks many languages. The other one is slower and better at grammar, and only a few languages have it. In English, `Reader` is better than both.
/// Somebody who speaks two languages is listened to in both, because the sound itself does not say which one it is.
@available(macOS 26, *)
public actor Scribe {
    public static let rate = 16_000.0

    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let source: AsyncStream<AnalyzerInput>
    private let format: AVAudioFormat
    private let dictations: [DictationTranscriber]
    private let speeches: [(tongue: Int, reader: SpeechTranscriber)]
    private var readers: [Task<Void, Never>] = []
    public nonisolated let written: AsyncStream<Written>
    private let sink: AsyncStream<Written>.Continuation

    /// `names` are words that sound like others, such as the names of apps. `reader` is the language that somebody else reads as well, so it needs no second recogniser.
    public init(_ languages: [Locale], names: [String] = [], reader: Int? = nil) async throws {
        var dictations: [DictationTranscriber] = [], speeches: [(tongue: Int, reader: SpeechTranscriber)] = []
        for (index, language) in languages.enumerated() {
            guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: language) else { throw VoiceIssue.language(Self.name(language)) }
            guard await Self.isReady(locale) else { throw VoiceIssue.missing(Self.name(locale)) }
            dictations.append(Self.dictation(locale))
            if index != reader, let same = await SpeechTranscriber.supportedLocale(equivalentTo: language), same.language.languageCode == locale.language.languageCode,
               await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == same.identifier(.bcp47) }) {
                speeches.append((index, SpeechTranscriber(locale: same, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])))
            }
        }
        guard !dictations.isEmpty else { throw VoiceIssue.language("your language") }
        (self.dictations, self.speeches) = (dictations, speeches)
        let modules: [any SpeechModule] = dictations + speeches.map { $0.reader as any SpeechModule }
        analyzer = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules),
              format.sampleRate == Self.rate, format.channelCount == 1, format.commonFormat == .pcmFormatInt16 else { throw VoiceIssue.unsupported }
        self.format = format
        if !names.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = names
            try await analyzer.setContext(context)
        }
        (source, input) = AsyncStream<AnalyzerInput>.makeStream()
        (written, sink) = AsyncStream<Written>.makeStream()
        try await analyzer.prepareToAnalyze(in: format)
    }

    public func start() async throws {
        let sink = sink
        for (tongue, dictation) in dictations.enumerated() {
            readers.append(Task {
                do {
                    for try await result in dictation.results {
                        sink.yield(Written(.first, String(result.text.characters), from: result.range.start.seconds, to: result.range.end.seconds, settled: result.isFinal,
                                           settledUntil: result.resultsFinalizationTime.seconds, tongue: tongue, sure: result.isFinal ? Self.sureness(of: result.text) : nil))
                    }
                } catch {}
                // Without the first one there is nothing left to go by.
                if tongue == 0 { sink.finish() }
            })
        }
        for (tongue, speech) in speeches {
            readers.append(Task {
                do {
                    for try await result in speech.results {
                        sink.yield(Written(.second, String(result.text.characters), from: result.range.start.seconds, to: result.range.end.seconds,
                                           settled: result.isFinal, settledUntil: result.resultsFinalizationTime.seconds, tongue: tongue))
                    }
                } catch {}
            })
        }
        try await analyzer.start(inputSequence: source)
    }

    /// `from` is where the sound begins, in samples, when some has been left out before it.
    public func hear(_ samples: [Int16], from: Int? = nil) {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let to = buffer.int16ChannelData else { return }
        samples.withUnsafeBufferPointer { source in if let base = source.baseAddress { to[0].update(from: base, count: samples.count) } }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        input.yield(AnalyzerInput(buffer: buffer, bufferStartTime: from.map { CMTime(value: CMTimeValue($0), timescale: CMTimeScale(Self.rate)) }))
    }

    /// Asks for the final words up to this time. Without it they come more than a second later.
    public nonisolated func settle(until time: Double) {
        Task(priority: .userInitiated) {
            guard (try? await analyzer.finalize(through: CMTime(value: CMTimeValue(time * Self.rate), timescale: CMTimeScale(Self.rate)))) != nil else { return }
            // When only silence was left, nothing is written. The words before it have had time to arrive by now.
            try? await Task.sleep(for: .milliseconds(30))
            sink.yield(Written(.both, "", from: time, to: time, settled: true, settledUntil: time))
        }
    }

    public func end() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
        for reader in readers { reader.cancel() }
        sink.finish()
    }

    // MARK: Languages

    private static func dictation(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [.transcriptionConfidence])
    }

    /// The mean over all letters. Nil when it does not say.
    private static func sureness(of text: AttributedString) -> Double? {
        var letters = 0.0, sum = 0.0
        for run in text.runs {
            guard let sure = run.transcriptionConfidence, sure.isFinite else { continue }
            let count = Double(text.characters[run.range].count)
            (letters, sum) = (letters + count, sum + sure * count)
        }
        return letters > 0 ? sum / letters : nil
    }

    /// Whether macOS has the language already. Loading one takes a download from Apple.
    public static func isReady(_ language: Locale) async -> Bool {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: language) else { return false }
        // The inventory answers only for languages an app has reserved. This list has everything that is there.
        return await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    /// Lets macOS load a language from Apple. Only ever after the user chose it.
    public static func load(_ language: Locale) async throws {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: language) else { throw VoiceIssue.language(name(language)) }
        try await AssetInventory.assetInstallationRequest(supporting: [dictation(locale)])?.downloadAndInstall()
    }

    /// The ones of these languages that dictation knows, each once.
    public static func languages(like identifiers: [String]) async -> [Locale] {
        var found: [Locale] = []
        for identifier in identifiers {
            guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) else { continue }
            if !found.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) { found.append(locale) }
        }
        return found
    }

    static func name(_ locale: Locale) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }
}
