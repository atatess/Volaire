import Foundation

/// Where sound comes from: 16 kHz, one channel, in pieces of a tenth of a second at most.
public protocol Ear: Sendable {
    func open() async throws -> AsyncThrowingStream<[Int16], any Error>
    func close()
}

/// Something that listens until it is closed.
public protocol Listening: Sendable {
    /// Returns when the sound ends or `close` is called.
    func run() async throws
    /// Nothing is reported after this.
    func close() async
}

/// Says when someone speaks, pauses and has finished.
@available(macOS 26, *)
public actor Listener: Listening {
    private let ear: any Ear
    private let languages: [Locale]
    private let names: [String]
    private var turns: Turns
    private var scribe: Scribe?
    private var closed = false
    /// Why listening has to end by itself.
    private var issue: VoiceIssue?
    /// Stands still while the Mac sleeps.
    private var newest = SuspendingClock.now
    private let report: @Sendable (Heard) -> Void

    /// Listens for all of these languages at once. The first one is expected.
    public init(_ languages: [Locale], names: [String] = [], ear: any Ear, limits: Turns.Limits = .init(), report: @escaping @Sendable (Heard) -> Void) {
        self.languages = languages
        self.names = names
        self.ear = ear
        self.report = report
        turns = Turns(limits, tongues: languages.count)
    }

    public func run() async throws {
        defer { ear.close() }
        // People speak right after the shortcut. What they say waits while the recogniser gets ready.
        async let open = ear.open()
        let scribe = try await Scribe(languages, names: names)
        self.scribe = scribe
        let reader = Task {
            for await written in scribe.written { self.wrote(written) }
            // It never ends by itself while someone listens.
            self.fail(.stopped)
        }
        defer {
            reader.cancel()
            Task { await scribe.end() }
        }
        let sound = try await open
        try await scribe.start()
        guard !closed else { return }
        report(.ready)
        // A microphone that goes away can take its sound with it without a word.
        newest = .now
        let watch = Task {
            while (try? await Task.sleep(for: .seconds(1))) != nil { if self.newest.duration(to: .now) > .seconds(4) { self.fail(.microphone) } }
        }
        defer { watch.cancel() }
        var silent = 0
        for try await samples in sound {
            guard !closed, issue == nil else { break }
            newest = .now
            // A microphone that is switched off gives nothing at all, not even noise.
            if silent >= 0 {
                silent = samples.contains { $0 != 0 } ? -1 : silent + samples.count
                if silent > Int(4 * Scribe.rate) { throw VoiceIssue.microphone }
            }
            await scribe.hear(samples)
            // Short looks at the loudness, or a click of a key would count as much as a word.
            for start in stride(from: 0, to: samples.count, by: 320) {
                let part = samples[start..<min(start + 320, samples.count)]
                tell(turns.sound(Loudness.of(part), lasting: Double(part.count) / Scribe.rate))
            }
        }
        if let issue, !closed { throw issue }
        if !closed { tell(turns.finish()) }
    }

    private func fail(_ why: VoiceIssue) {
        guard issue == nil else { return }
        issue = why
        ear.close()
    }

    public func close() {
        closed = true
        ear.close()
    }

    private func wrote(_ written: Written) { tell(turns.wrote(written)) }

    private func tell(_ heard: [Heard]) {
        guard !closed else { return }
        heard.forEach(report)
        if let time = turns.settle {
            turns.settle = nil
            scribe?.settle(until: time)
        }
    }
}

/// Plays recordings to the listener as if someone spoke. For tests, so no microphone is needed.
public final class FileEar: Ear, @unchecked Sendable {
    /// What to play and how long to be silent before it.
    public struct Line: Sendable {
        public var file: URL
        public var after: Double
        public init(_ file: URL, after: Double) { (self.file, self.after) = (file, after) }
    }

    /// When the last word of each line ends, in seconds after the start.
    public let ends: [Double]
    /// Called when the sound starts.
    public let opened: (@Sendable () -> Void)?
    private let samples: [Int16]
    private let piece: Int
    private let speed: Double
    private let lock = NSLock()
    private var isClosed = false

    /// `noise` is the loudness of the room, as the largest sample.
    public init(_ lines: [Line], silence: Double = 3, noise: Int16 = 20, piece: Double = 0.05, speed: Double = 1, opened: (@Sendable () -> Void)? = nil) throws {
        var samples: [Int16] = [], ends: [Double] = []
        for line in lines {
            samples += [Int16](repeating: 0, count: Int(line.after * 16_000)) + (try Self.read(line.file))
            ends.append(Double(samples.lastIndex { abs(Int($0)) > 300 } ?? 0) / 16_000)
        }
        samples += [Int16](repeating: 0, count: Int(silence * 16_000))
        if noise > 0 { for index in samples.indices { samples[index] = samples[index].addingReportingOverflow(.random(in: -noise...noise)).partialValue } }
        self.samples = samples
        self.ends = ends
        self.opened = opened
        self.piece = Int(piece * 16_000)
        self.speed = speed
    }

    public func open() async throws -> AsyncThrowingStream<[Int16], any Error> {
        AsyncThrowingStream { sink in
            let work = Task(priority: .userInitiated) { [self] in
                let start = ContinuousClock.now
                opened?()
                for from in stride(from: 0, to: samples.count, by: piece) {
                    let to = min(from + piece, samples.count)
                    // A microphone hands over a piece only once it has been spoken.
                    try? await Task.sleep(until: start + .seconds(Double(to) / 16_000 / speed), clock: .continuous)
                    if Task.isCancelled || lock.withLock({ isClosed }) { break }
                    sink.yield(Array(samples[from..<to]))
                }
                sink.finish()
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    public func close() { lock.withLock { isClosed = true } }
}
