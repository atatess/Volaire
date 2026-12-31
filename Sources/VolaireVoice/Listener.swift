import Foundation
import os

/// Where sound comes from: 16 kHz, one channel, in pieces of a tenth of a second at most.
public protocol Ear: Sendable {
    func open() async throws -> AsyncThrowingStream<[Int16], any Error>
    func close()
}

/// Something that listens until it is closed.
public protocol Listening: Sendable {
    /// Returns when the sound ends or `close` is called.
    func run() async throws
    /// What was said up to this time is over, and what has been said since begins anew. It is one of the `cuts` of the words that were reported last.
    func end(at time: Double) async
    /// Nothing is reported after this.
    func close() async
}

/// Says when someone speaks, pauses and has finished.
@available(macOS 26, *)
public actor Listener: Listening {
    private let ear: any Ear
    private let languages: [Locale]
    private let names: [String]
    /// Reads English, if it is there.
    private var reader: (any Reads)?
    private let english: Int?
    /// The sound that may have to be read again, and how much there was before it, in samples.
    private var kept: [Int16] = [], dropped = 0
    /// Since when it reads, on the clock of the sound.
    private var reading: Double?, failures = 0
    private var turns: Turns
    private var scribe: Scribe?
    private var closed = false
    /// One that was slow waits here for another chance, until this time.
    private var spare: (reader: any Reads, until: Double)?
    private var nap = Nap()
    var rests: Bool { nap.isOn }
    /// Seconds of silence before it rests.
    static let rest = 6.0
    /// Seconds until a reader that was given up is tried again.
    static let chance = 60.0
    /// Seconds that Apple's recogniser has to get ready. Longer than it takes when macOS sees it for the first time.
    private let patience: Double
    /// Why listening has to end by itself.
    private var issue: VoiceIssue?
    /// Stands still while the Mac sleeps.
    private var newest = SuspendingClock.now
    private let report: @Sendable (Heard) -> Void
    /// Told about ten times a second how loud it is, from 0 to 1.
    private let loudness: (@Sendable (Double) -> Void)?

    /// Listens for all of these languages at once. The first one is expected.
    public init(_ languages: [Locale], names: [String] = [], ear: any Ear, reader: (any Reads)? = nil, limits: Turns.Limits = .init(), patience: Double = 45,
                loudness: (@Sendable (Double) -> Void)? = nil, report: @escaping @Sendable (Heard) -> Void) {
        self.languages = languages
        self.names = names
        self.ear = ear
        self.report = report
        self.loudness = loudness
        self.reader = reader
        self.patience = patience
        english = languages.firstIndex { $0.language.languageCode?.identifier == "en" }
        turns = Turns(limits, tongues: languages.count, reader: reader == nil ? nil : english, names: names)
    }

    /// The reader was not ready when this began. macOS prepares it for a while the first time.
    public func use(_ reader: any Reads) {
        guard self.reader == nil, let english else { return }
        (self.reader, spare, failures) = (reader, nil, 0)
        turns.startReading(english)
    }

    public func run() async throws {
        defer { ear.close() }
        // People speak right after the shortcut. What they say waits while the recogniser gets ready.
        async let open = ear.open()
        let scribe = try await within(patience) { [languages, names, english = reader == nil ? nil : english] in try await Scribe(languages, names: names, reader: english) } late: { await $0.end() }
        self.scribe = scribe
        let taking = Task {
            for await written in scribe.written { self.wrote(written) }
            // It never ends by itself while someone listens.
            self.fail(.stopped)
        }
        defer {
            taking.cancel()
            Task { await scribe.end() }
        }
        let sound = try await open
        try await within(patience) { try await scribe.start() }
        guard !closed else { return }
        report(.ready)
        // A microphone that goes away can take its sound with it without a word.
        newest = .now
        let watch = Task {
            while (try? await Task.sleep(for: .seconds(1))) != nil { if self.newest.duration(to: .now) > .seconds(4) { self.fail(.microphone) } }
        }
        defer { watch.cancel() }
        var silent = 0, loudest = -90.0, heard = 0
        for try await samples in sound {
            guard !closed, issue == nil else { break }
            newest = .now
            // A microphone that is switched off gives nothing at all, not even noise.
            if silent >= 0 {
                silent = samples.contains { $0 != 0 } ? -1 : silent + samples.count
                if silent > Int(4 * Scribe.rate) { throw VoiceIssue.microphone }
            }
            if let sound = nap.take(samples) { await scribe.hear(sound) }
            if reader != nil { kept += samples } else { dropped += samples.count }
            // Short looks at the loudness, or a click of a key would count as much as a word.
            for start in stride(from: 0, to: samples.count, by: 320) {
                let part = samples[start..<min(start + 320, samples.count)]
                let level = Loudness.of(part)
                loudest = max(loudest, level)
                tell(turns.sound(level, lasting: Double(part.count) / Scribe.rate))
            }
            if turns.isStill(for: Self.rest) { nap.begin() } else if !turns.isStill(for: 0.1), let missed = nap.end() { await scribe.hear(missed.sound, from: missed.from) }
            readOn()
            heard += samples.count
            if let loudness, heard > Int(Scribe.rate / 10) {
                // A quiet room is about 60 decibels below the loudest sound, and a voice close by about 25.
                loudness(max(0, min(1, (loudest + 58) / 38)))
                (loudest, heard) = (-90, 0)
            }
        }
        if let issue, !closed { throw issue }
        if !closed { tell(turns.finish()) }
    }

    /// Reads what has come since the last time, together with what was before it. One reading at a time.
    private func readOn() {
        // It has been given up, and what was slow may have passed. But it still gets one reading at a time.
        if reader == nil, reading == nil, let spare, turns.time > spare.until { use(spare.reader) }
        guard let reader, english != nil else { return }
        if let reading {
            // It takes less than a tenth of a second. Something is wrong with it, and nobody waits for that.
            if turns.time - reading > 3 { giveUp() }
            return
        }
        let old = Int(turns.needs * Scribe.rate) - dropped
        if old > Int(Scribe.rate) { (kept, dropped) = (Array(kept.dropFirst(old)), dropped + old) }
        guard let part = turns.unread else { return }
        let from = max(0, Int(part.lowerBound * Scribe.rate) - dropped), to = min(kept.count, Int(part.upperBound * Scribe.rate) - dropped)
        guard from < to else { return }
        reading = turns.time
        let sound = Array(kept[from..<to])
        Task(priority: .userInitiated) {
            let start = SuspendingClock.now, words = try? await reader.read(sound), took = start.duration(to: .now)
            self.reading = nil
            self.turns.effort = took / .seconds(1)
            guard self.reader != nil else { return }
            guard let words else {
                self.failures += 1
                if self.failures > 2 { self.giveUp() }
                return
            }
            self.failures = 0
            let from = part.lowerBound
            self.tell(self.turns.read(words.map { ReadWord($0.text, from: from + $0.from, to: from + $0.to, sure: $0.sure) }, in: part))
        }
    }

    /// Dictation goes on alone, for a while.
    private func giveUp() {
        spare = reader.map { ($0, turns.time + Self.chance) }
        dropped += kept.count
        (reader, kept) = (nil, [])
        turns.stopReading()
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

    public func end(at time: Double) { tell(turns.end(at: time)) }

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

/// Nobody waits for ever for something of the system that may never answer. What still comes after that goes to `late`.
func within<Value: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> Value, late: @escaping @Sendable (Value) async -> Void = { _ in }) async throws -> Value {
    let isOver = OSAllocatedUnfairLock(initialState: false)
    @Sendable func isFirst() -> Bool { isOver.withLock { over in defer { over = true }; return !over } }
    return try await withCheckedThrowingContinuation { next in
        let work = Task(priority: .userInitiated) {
            do {
                let value = try await work()
                if isFirst() { next.resume(returning: value) } else { await late(value) }
            } catch { if isFirst() { next.resume(throwing: error) } }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard isFirst() else { return }
            work.cancel()
            next.resume(throwing: VoiceIssue.stopped)
        }
    }
}

/// Dictation costs most of what listening costs, and it costs as much in silence. So it rests while nobody speaks,
/// and then gets the last second as well, because words begin softly.
@available(macOS 26, *)
struct Nap: Sendable {
    private(set) var isOn = false
    private var latest: [Int16] = [], total = 0

    /// What dictation gets of the newest sound.
    mutating func take(_ samples: [Int16]) -> [Int16]? {
        total += samples.count
        guard isOn else { return samples }
        latest = (latest + samples).suffix(Int(Scribe.rate))
        return nil
    }
    mutating func begin() { isOn = true }
    /// What it has to be given now, and where that begins, in samples. Nil when it was awake.
    mutating func end() -> (sound: [Int16], from: Int)? {
        guard isOn else { return nil }
        defer { (isOn, latest) = (false, []) }
        return (latest, total - latest.count)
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
    private let noise: Int16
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
        self.samples = samples
        self.noise = max(0, noise)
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
                    sink.yield(samples[from..<to].map { $0.addingReportingOverflow(.random(in: -noise...noise)).partialValue })
                }
                sink.finish()
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    public func close() { lock.withLock { isClosed = true } }
}
