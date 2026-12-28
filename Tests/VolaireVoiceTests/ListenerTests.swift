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

struct SpokenFile {
    static let isPossible = FileManager.default.isExecutableFile(atPath: "/usr/bin/say")
    let url: URL

    /// The names of the voices that this Mac has.
    static let voices: Set<String> = Set(AVSpeechSynthesisVoice.speechVoices().map(\.name))

    init(_ text: String, voice: String = "Samantha") throws {
        url = FileManager.default.temporaryDirectory.appending(path: "volaire-\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
    }
}
