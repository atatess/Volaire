#if TRIAL
import AVFoundation
import os

/// Plays a hiss that is far too quiet to hear and looks at the copy macOS hands back: how much later or earlier its time says it was,
/// and how much of it is left in a made-up microphone that hears it when the loudspeaker should give it out. Uses no real microphone.
public enum EchoCheck {
    private static let rate = 16_000.0
    /// About 66 dB below the loudest sound.
    private static let level: Float = 0.0005

    public static func run() async -> [String: Double]? {
        guard OtherSound.now().isQuiet else { return nil }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), seconds = 6.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        let hiss = (0..<Int(buffer.frameLength)).map { _ in Float.random(in: -1...1) }
        for (index, value) in hiss.enumerated() { buffer.floatChannelData![0][index] = value * level }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)

        // The copy is made as loud as a song before it is used.
        let copies = OSAllocatedUnfairLock(initialState: [(at: Double, samples: [Int16])]()), clean = OSAllocatedUnfairLock(initialState: [Int16]())
        let cleaner = Cleaner { new in clean.withLock { $0 += new } }
        let playback = Playback(Cleaner { _ in }, includesOwn: true)
        playback.witness = { samples, time in
            let loud = samples.map { Int16(clamping: Int($0) * 300) }
            copies.withLock { $0.append((time, loud)) }
            cleaner.played(loud, at: time)
        }
        playback.open()
        defer { playback.close(); player.stop(); engine.stop() }
        guard (try? engine.start()) != nil else { return nil }
        player.play()
        try? await Task.sleep(for: .seconds(2))
        let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds + 0.3, late = Playback.latency(), device = engine.outputNode.presentationLatency
        cleaner.plays(true, late: late)
        // Without a completion handler of its own, waiting for the end would hold everything up here.
        player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start)), options: [], completionHandler: nil)

        /// What a microphone a metre away hears.
        func room(_ index: Int) -> Int16 {
            let at = Double(index) / rate - start - device - 0.003, sample = Int((at * rate).rounded())
            return Int16((hiss.indices.contains(sample) ? hiss[sample] * 1500 : 0) + .random(in: -3...3))
        }
        var next = Int(start * rate), heard: [Int16] = []
        while Double(next) / rate < start + seconds {
            try? await Task.sleep(for: .milliseconds(20))
            let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds, piece = (next..<max(next, Int((now - 0.01) * rate))).map(room)
            guard !piece.isEmpty else { continue }
            cleaner.heard(piece, at: Double(next) / rate, now: now)
            heard += piece
            next += piece.count
        }
        try? await Task.sleep(for: .milliseconds(400))

        // One line of the copy by its own times, and the shift at which it fits best.
        var line = [Float](repeating: 0, count: Int((seconds + 2) * rate))
        let from = start - 1
        for (at, samples) in copies.withLock({ $0 }) {
            for (offset, value) in samples.enumerated() { let place = Int((at - from) * rate) + offset; if line.indices.contains(place) { line[place] = Float(value) } }
        }
        var best = (shift: 0, sum: Float(0)), total: Float = 0
        for shift in -8000..<8000 {
            var sum: Float = 0
            for index in stride(from: 16_000, to: 32_000, by: 1) { sum += hiss[index] * line[index + Int(rate) + shift] }
            total += abs(sum)
            if abs(sum) > abs(best.sum) { best = (shift, sum) }
        }
        let left = clean.withLock { $0 }, half = Int(3 * rate)
        func loudness(_ samples: ArraySlice<Int16>) -> Double { Loudness.of(samples) }
        return ["copy is late by ms": Double(best.shift) / rate * 1000, "times the average fit": Double(abs(best.sum) / max(total / 16_000, 0.001)),
                "device says ms": device * 1000, "we say ms": late * 1000,
                "before dB": loudness(heard.suffix(half)), "after dB": left.count > half ? loudness(left.suffix(half)) : 0, "pieces": Double(copies.withLock { $0.count })]
    }
}
#endif
