import AVFoundation
import Foundation
import os
import Testing
@testable import VolaireVoice

@Test func loudnessIsMeasuredAgainstFullScale() {
    #expect(Loudness.of([Int16](repeating: 0, count: 320)[...]) < -80)
    let half = (0..<320).map { Int16(16384 * sin(Double($0) / 5)) }
    #expect(abs(Loudness.of(half[...]) + 9) < 0.5)
}

@Test func soundOfAnyKindBecomesSixteenKilohertz() throws {
    for (rate, channels) in [(48_000.0, 1), (44_100, 2), (96_000, 4), (16_000, 1)] as [(Double, UInt32)] {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        let resampler = Resampler()
        var samples: [Int16] = []
        // The microphone is on the last channel, and hands over a tenth of a second at a time.
        for part in 0..<10 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<Int(channels) {
                for index in 0..<Int(buffer.frameLength) {
                    let time = Double(part) / 10 + Double(index) / rate
                    buffer.floatChannelData![channel][index] = channel == Int(channels) - 1 ? Float(0.5 * sin(2 * .pi * 440 * time)) : 0
                }
            }
            samples += resampler.convert(buffer)
        }
        // The converter keeps the last few until the next ones come.
        #expect(abs(samples.count - 16_000) < 400, "\(rate) \(channels): \(samples.count)")
        let crossings = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        #expect(abs(crossings - 440) < 8, "\(rate) \(channels): \(crossings)")
        #expect(abs(Loudness.of(samples[2000...]) + 9) < 1)
    }
}

/// The whole way from sound to words, with a voice of the Mac's own. Makes no sound and needs no microphone.
@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible)) func speechBecomesARequest() async throws {
    guard await Scribe.isReady(Locale(identifier: "en-US")) else { return }
    let file = try SpokenFile("Open the calculator and add two numbers")
    let heard = OSAllocatedUnfairLock(initialState: [Heard]())
    let listener = Listener([Locale(identifier: "en-TR")], names: ["Calculator"], ear: try FileEar([.init(file.url, after: 0.5)], silence: 2.5)) { new in
        heard.withLock { $0.append(new) }
    }
    try await listener.run()
    let all = heard.withLock { $0 }
    #expect(all.prefix(2) == [.ready, .began])
    guard case .ended(let words) = all.last else { Issue.record("\(all.suffix(3))"); return }
    #expect(words.text.lowercased().contains("calculator"))
    #expect(all.contains { if case .words(let text) = $0 { text.lowercased().hasPrefix("open") && !text.lowercased().contains("numbers") } else { false } })
}

/// Dictation costs as much in silence as in speech. So it rests, and must not miss the first word afterwards. After a long rest
/// it hears nothing any more when it is not told what time it is.
@available(macOS 26, *)
@Test(.enabled(if: SpokenFile.isPossible), .timeLimit(.minutes(1))) func dictationRestsWhileNobodySpeaks() async throws {
    guard await Scribe.isReady(Locale(identifier: "en-US")) else { return }
    let file = try SpokenFile("Open the calculator and add two numbers")
    defer { try? FileManager.default.removeItem(at: file.url) }
    let heard = OSAllocatedUnfairLock(initialState: [String]())
    let listener = Listener([Locale(identifier: "en-US")], ear: try FileEar([.init(file.url, after: 0.5), .init(file.url, after: 40)], silence: 8.5, speed: 3)) { new in
        if case .ended(let words) = new { heard.withLock { $0.append(words.text.lowercased()) } }
    }
    let watch = Task {
        var rests = 0, was = false
        while !Task.isCancelled {
            let rest = await listener.rests
            if rest, !was { rests += 1 }
            was = rest
            try? await Task.sleep(for: .milliseconds(50))
        }
        return rests
    }
    try await listener.run()
    watch.cancel()
    #expect(await watch.value == 2)
    let all = heard.withLock { $0 }
    #expect(all.count == 2 && all.allSatisfy { $0.hasPrefix("open") && $0.contains("calculator") }, "\(all)")
}

/// Every sample is its own place in the sound, so anything lost, doubled or misplaced shows.
@available(macOS 26, *)
@Test func afterARestDictationGetsTheLastSecondToo() {
    var nap = Nap(), time = 0, given: [(sound: [Int16], from: Int?)] = []
    func hear(_ pieces: Int) {
        for _ in 0..<pieces {
            if let sound = nap.take((time..<(time + 800)).map { Int16(truncatingIfNeeded: $0) }) { given.append((sound, nil)) }
            time += 800
        }
    }
    hear(3)
    #expect(given.flatMap(\.sound) == (0..<2400).map { Int16($0) } && nap.end() == nil)
    nap.begin()
    given = []
    hear(500)
    // It goes on resting, whoever says so again.
    nap.begin()
    #expect(given.isEmpty && nap.isOn)
    let missed = nap.end()
    #expect(missed?.from == time - 16_000 && missed?.sound == ((time - 16_000)..<time).map { Int16(truncatingIfNeeded: $0) } && !nap.isOn)
    hear(1)
    #expect(given.count == 1 && given[0].sound.first == Int16(truncatingIfNeeded: time - 800))
    // A short one gives everything since it began.
    nap.begin()
    hear(2)
    let short = nap.end()
    #expect(short?.from == time - 1600 && short?.sound.count == 1600)
}

@available(macOS 26, *)
@Test func aMicrophoneThatIsOffIsNoticed() async throws {
    guard await Scribe.isReady(Locale(identifier: "en-US")) else { return }
    let ear = try FileEar([], silence: 6, noise: 0, speed: 20)
    await #expect(throws: VoiceIssue.microphone) { try await Listener([Locale(identifier: "en-US")], ear: ear) { _ in }.run() }
}

@available(macOS 26, *)
@Test func aLanguageThatIsNotThereIsNamed() async {
    await #expect(throws: VoiceIssue.self) { try await Listener([Locale(identifier: "tlh")], ear: try FileEar([], silence: 1)) { _ in }.run() }
}

/// Something of the system may never answer. Nobody waits for that, and what it brings later is cleared away.
@Test func nobodyWaitsForEver() async throws {
    let late = OSAllocatedUnfairLock(initialState: 0), (answer, brings) = AsyncStream.makeStream(of: Int.self)
    await #expect(throws: VoiceIssue.stopped) {
        _ = try await within(0.05) {
            // Being called off does not impress it.
            await Task.detached { await answer.first { _ in true } }.value ?? 0
        } late: { value in late.withLock { $0 = value } }
    }
    #expect(late.withLock { $0 } == 0)
    brings.yield(7)
    for _ in 0..<1000 where late.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(late.withLock { $0 } == 7)
    #expect(try await within(30) { 3 } == 3)
    await #expect(throws: VoiceIssue.microphone) { try await within(30) { throw VoiceIssue.microphone } }
}

/// `stopped` is what makes it try again.
@available(macOS 26, *)
@Test func aRecogniserThatDoesNotGetReadyIsGivenUp() async throws {
    guard await Scribe.isReady(Locale(identifier: "en-US")) else { return }
    let heard = OSAllocatedUnfairLock(initialState: 0)
    await #expect(throws: VoiceIssue.stopped) { try await Listener([Locale(identifier: "en-US")], ear: try FileEar([], silence: 1), patience: 0) { _ in heard.withLock { $0 += 1 } }.run() }
    #expect(heard.withLock { $0 } == 0)
}

struct SpokenFile {
    static let isPossible = FileManager.default.isExecutableFile(atPath: "/usr/bin/say")
    let url: URL

    /// The names of the voices that this Mac has.
    static let voices: Set<String> = Set(AVSpeechSynthesisVoice.speechVoices().map(\.name))

    /// Gone with the tests.
    private static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "volaire-speech-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: SpokenFile.folder) }
        return folder
    }()

    init(_ text: String, voice: String = "Samantha") throws {
        url = Self.folder.appending(path: "\(UUID().uuidString).wav")
        // Now and then it hangs for ever. Then it is ended and asked again.
        for _ in 0..<3 {
            let say = Process(), start = Date()
            say.executableURL = URL(filePath: "/usr/bin/say")
            say.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@16000", text]
            try say.run()
            while say.isRunning, start.timeIntervalSinceNow > -20 { Thread.sleep(forTimeInterval: 0.01) }
            guard say.isRunning else { return }
            say.terminate()
            say.waitUntilExit()
        }
        throw CocoaError(.executableRuntimeMismatch)
    }
}
