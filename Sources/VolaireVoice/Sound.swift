import AVFoundation

enum Loudness {
    /// Decibels below the loudest possible sound.
    static func of(_ samples: ArraySlice<Int16>) -> Double {
        guard !samples.isEmpty else { return -90 }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count) / (32768 * 32768)
        return 10 * log10(power + 1e-9)
    }
}

/// Brings sound of any format to 16 kHz and one channel.
final class Resampler {
    private let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var mono: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard buffer.frameLength > 0, let single = Self.single(buffer) else { return [] }
        if mono != single.format {
            mono = single.format
            converter = AVAudioConverter(from: single.format, to: to)
            converter?.primeMethod = .none
        }
        let room = AVAudioFrameCount(Double(single.frameLength) * 16_000 / single.format.sampleRate) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return [] }
        // The converter asks from this thread, before `convert` returns.
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = single
        var issue: NSError?
        converter.convert(to: out, error: &issue) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard issue == nil, let samples = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: samples[0], count: Int(out.frameLength)))
    }

    /// An interface with many inputs has the microphone on one of them, so the loudest channel is taken.
    private static func single(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let from = buffer.floatChannelData, let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength), let to = out.floatChannelData else { return nil }
        let count = Int(buffer.frameLength), channels = Int(buffer.format.channelCount), step = buffer.stride
        func power(_ channel: Int) -> Float { stride(from: 0, to: count, by: 4).reduce(0) { let sample = at(channel, $1); return $0 + sample * sample } }
        func at(_ channel: Int, _ index: Int) -> Float { from[buffer.format.isInterleaved ? 0 : channel][index * step + (buffer.format.isInterleaved ? channel : 0)] }
        let best = channels == 1 ? 0 : (0..<channels).max { power($0) < power($1) } ?? 0
        for index in 0..<count { to[0][index] = at(best, index) }
        out.frameLength = buffer.frameLength
        return out
    }
}

extension FileEar {
    static func read(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        return Resampler().convert(buffer)
    }
}
