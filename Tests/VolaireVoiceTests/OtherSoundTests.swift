import AVFoundation
import CoreAudio
import Testing
@testable import VolaireVoice

/// Volaire has to know at once when another program makes sound, and when that is over.
@Suite(.serialized) struct OtherSoundTests {
    /// Plays silence, as a program without a bundle. So its name is empty.
    private final class Player {
        var id: pid_t { process.processIdentifier }
        private let file = FileManager.default.temporaryDirectory.appending(path: "volaire-\(UUID().uuidString).wav"), process = Process()

        init() throws {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)), silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000 * 12))
            silence.frameLength = silence.frameCapacity
            try AVAudioFile(forWriting: file, settings: format.settings).write(from: silence)
            process.executableURL = URL(filePath: "/usr/bin/afplay")
            process.arguments = ["-v", "0", file.path]
            try process.run()
        }

        /// Does not wait for the end: `waitUntilExit` can miss it and then never returns.
        func stop() {
            process.terminate()
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func knows(_ programs: OtherSound.Programs, _ player: Player) -> Bool { programs.busy.values.contains { $0.id == player.id } }

    private func wait(_ seconds: Double = 3, until isSo: () -> Bool) async throws -> Bool {
        for _ in 0..<Int(seconds * 100) where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        return isSo()
    }

    @Test func itKnowsWhenOthersPlaySomething() async throws {
        let player = try Player()
        #expect(try await wait { knows(.shared, player) && OtherSound.now().playing.contains("") })
        var times: [Double] = []
        for _ in 0..<50 {
            let start = ContinuousClock.now
            _ = OtherSound.now()
            times.append(start.duration(to: .now) / .milliseconds(1))
        }
        print("asking about \(OtherSound.Programs.shared.busy.count) others took \(times.sorted()[25]) ms")
        player.stop()
        #expect(try await wait { !knows(.shared, player) })
    }

    /// When the sound system of macOS starts anew, it forgets whom to tell. Then all of it has to be set up again.
    @Test func itKnowsThatAlsoAfterTheSoundSystemStartedAnew() async throws {
        // For good, because macOS keeps a pointer to it.
        let programs = Unmanaged.passRetained(OtherSound.Programs()).takeUnretainedValue()
        programs.forget()
        let first = try Player()
        #expect(try await !wait(1) { knows(programs, first) }, "nobody tells it")
        programs.told(AudioObjectID(kAudioObjectSystemObject), [kAudioHardwarePropertyServiceRestarted])
        #expect(try await wait { knows(programs, first) })
        let second = try Player()
        #expect(try await wait { knows(programs, second) })
        second.stop()
        first.stop()
        #expect(try await wait { !knows(programs, first) && !knows(programs, second) })
        programs.forget()
    }

    /// Nobody may tell about that either. Then it finds out by itself, with the first words after ten seconds.
    @Test func lostNewsAreNoticed() async throws {
        let programs = Unmanaged.passRetained(OtherSound.Programs()).takeUnretainedValue()
        programs.forget()
        let first = try Player()
        #expect(try await wait(12) { knows(programs, first) })
        // From then on it is told again.
        first.stop()
        #expect(try await wait(2) { !knows(programs, first) })
        programs.forget()
    }

    /// The same when nothing has changed until then, so there is nothing to find out.
    @Test func itIsToldAgainAlsoWhenNothingHasChanged() async throws {
        let programs = Unmanaged.passRetained(OtherSound.Programs()).takeUnretainedValue()
        programs.forget()
        try await Task.sleep(for: .seconds(10.2))
        _ = programs.sound
        try await Task.sleep(for: .seconds(1))
        let player = try Player()
        #expect(try await wait(2) { knows(programs, player) })
        player.stop()
        programs.forget()
    }
}
