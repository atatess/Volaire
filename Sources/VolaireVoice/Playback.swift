import AVFoundation
import CoreAudio
import ScreenCaptureKit
import os

/// Samples in a second, everywhere in here.
private let rate = 16_000.0

/// Lines up the microphone with a copy of what the Mac plays and takes that out of it, so songs, films and the other side of a call
/// are not taken for the user. The two arrive in pieces, on threads of their own and at different times.
final class Cleaner: @unchecked Sendable {
    /// Samples since the Mac started, at 16 kHz.
    private struct Line {
        var from = 0, samples: [Int16] = []
        /// How far the times of its pieces are ahead of its own count, on average. Two clocks never run alike.
        var ahead = 0.0
        private var isNew = true
        var end: Int { from + samples.count }

        /// A little earlier or later is only a clock that is not exact. More than that is a piece that was lost, or a time that was wrong.
        static let slack = 0.01 * rate

        /// Returns by how much the count was wrong, if it was wrong all at once.
        mutating func add(_ new: [Int16], at start: Double) -> Int {
            let off = start - Double(end) - ahead
            guard !isNew, abs(off) < 5 * rate else {
                // Another microphone, or the Mac slept.
                (from, samples, ahead, isNew) = (Int(start), new, 0, false)
                return 0
            }
            defer { samples += new }
            if off > Self.slack { samples += [Int16](repeating: 0, count: Int(off.rounded())) } else if off >= -Self.slack { ahead += 0.02 * off } else {
                // What is there cannot be taken back, so the count goes on and only means another time.
                ahead += off.rounded()
                return Int(off.rounded())
            }
            return 0
        }

        /// What was played then, and silence where nothing is known.
        func piece(_ range: Range<Int>) -> [Int16] {
            let known = range.clamped(to: from..<end)
            guard !known.isEmpty else { return [Int16](repeating: 0, count: range.count) }
            return [Int16](repeating: 0, count: known.lowerBound - range.lowerBound) + samples[known.lowerBound - from..<known.upperBound - from]
                + [Int16](repeating: 0, count: range.upperBound - known.upperBound)
        }

        /// Where it ends stays known, because the next piece belongs there.
        mutating func forget(before index: Int) {
            let count = max(0, min(index - from, samples.count))
            samples.removeFirst(count)
            from += count
        }
    }

    private struct State {
        var filter: EchoFilter
        var microphone = Line(), copy = Line()
        /// The Mac plays something and its copy is on the way.
        var isPlaying = false
        /// How much later than its copy a sound leaves the loudspeaker.
        var late = 0
        /// How much further the count of the copy is than that of the microphone, and whether that is being put right.
        var shift = 0, isShifting = false

        /// The count that would be right now.
        var right: Double { microphone.ahead - copy.ahead }

        /// Clocks drift apart by a sample or two in a second. The filter follows that, but only within its reach, so the copy is moved
        /// now and then: one sample at a time, and the filter is told, so it need not learn anything again.
        mutating func keepUp() {
            let off = right - Double(shift)
            isShifting = abs(off) > (isShifting ? 2 : 16)
            guard isShifting else { return }
            let step = off > 0 ? 1 : -1
            shift += step
            filter.expect(later: Float(step))
        }
    }

    /// How long the microphone waits for the copy. Without it, the sound would be heard as a voice.
    static let patience = 0.12
    private let state: OSAllocatedUnfairLock<State>
    private let give: @Sendable ([Int16]) -> Void

    init(_ filter: EchoFilter = EchoFilter(), give: @escaping @Sendable ([Int16]) -> Void) {
        state = OSAllocatedUnfairLock(initialState: State(filter: filter))
        self.give = give
    }

    /// What was learned about the room, for the next microphone. Without any sound in it.
    var learned: EchoFilter { state.withLock { $0.filter.rested(later: Float($0.right - Double($0.shift))) } }

    /// `late` is what the output device says about itself, in seconds. Anything up to a tenth of a second more is found out by the filter.
    func plays(_ on: Bool, late: Double = 0) {
        state.withLock { state in
            state.isPlaying = on
            // A little less than it says: a sound that is there before its copy could not be removed.
            if on { state.late = max(0, Int((late - 0.02) * rate)) }
        }
        if !on { pass(now: .infinity) }
    }

    /// `time` is when the first sample was handed to the loudspeaker, in seconds of the Mac's clock.
    func played(_ samples: [Int16], at time: Double) {
        guard time.isFinite else { return }
        state.withLock { $0.shift -= $0.copy.add(samples, at: time * rate) }
        pass(now: time)
    }

    /// `time` is when the first sample was recorded.
    func heard(_ samples: [Int16], at time: Double, now: Double) {
        let time = time.isFinite ? time : now - Double(samples.count) / rate
        state.withLock { $0.shift += $0.microphone.add(samples, at: time * rate) }
        pass(now: now)
    }

    /// Hands on what is complete, and what has waited long enough.
    private func pass(now: Double) {
        // Given away inside the lock, or two threads could change the order.
        state.withLock { state in
            let microphone = state.microphone
            var until = microphone.end
            if state.isPlaying { until = min(until, max(state.copy.end + state.late - state.shift, now.isFinite ? Int((now - Self.patience) * rate - microphone.ahead) : until)) }
            guard until > microphone.from else { return }
            state.keepUp()
            let range = microphone.from..<until, back = state.shift - state.late
            let clean = state.filter.clean(microphone.piece(range), played: state.copy.piece(range.lowerBound + back..<range.upperBound + back))
            state.microphone.forget(before: until)
            // A little more, in case the copy is moved back.
            state.copy.forget(before: until + back - Int(0.1 * rate))
            give(clean)
        }
    }
}

/// A copy of what the other apps play, taken with the permission for the screen. It is on only while the microphone is and something plays,
/// and it is only ever compared with the microphone, on this Mac.
final class Playback: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct State {
        var watch: Task<Void, Never>?
        var stream: SCStream?
        var ended = false
    }

    /// Until when the service of macOS that delivers the copy is at work for Volaire. Extended while it is, so nothing can leave it on.
    static let listensUntil = OSAllocatedUnfairLock(initialState: Date.distantPast)
    static func listens(for seconds: Double) { listensUntil.withLock { $0 = max($0, Date() + seconds) } }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let queue = DispatchQueue(label: "volaire.playback", qos: .userInitiated)
    private let cleaner: Cleaner
    /// Volaire itself is silent. A test plays something of its own.
    private let includesOwn: Bool
#if TRIAL
    /// Gets a copy of the copy.
    nonisolated(unsafe) var witness: (([Int16], Double) -> Void)?
#endif

    init(_ cleaner: Cleaner, includesOwn: Bool = false) { (self.cleaner, self.includesOwn) = (cleaner, includesOwn) }

    func open() {
        guard CGPreflightScreenCaptureAccess() else { return }
        let watch = Task(priority: .userInitiated) { [weak self] in
            var quiet = 0, wait = 0.5
            while !Task.isCancelled {
                guard let self else { return }
                let isOn = includesOwn || !OtherSound.now().playing.isEmpty
                quiet = isOn ? 0 : quiet + 1
                let (isRunning, hasEnded) = state.withLockUnchecked { ($0.stream != nil, $0.ended) }
                if isRunning { Self.listens(for: 3) }
                // A song that has just ended is often followed by the next one.
                if isRunning, hasEnded || quiet > 20 { stop() }
                if isOn, !isRunning || hasEnded {
                    // What failed once will most likely fail again.
                    wait = await start() ? 0.5 : min(2 * wait, 30)
                } else if isRunning { cleaner.plays(true, late: Self.latency()) }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        state.withLockUnchecked { $0.watch = watch }
    }

    func close() {
        state.withLockUnchecked { state in
            defer { state.watch = nil }
            return state.watch
        }?.cancel()
        stop()
    }

    /// Whether it works. The output device is asked again now and then, because headphones come and go.
    private func start() async -> Bool {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false), let display = content.displays.first else { return false }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = !includesOwn
        config.sampleRate = Int(rate)
        config.channelCount = 1
        // There is no sound without a picture, so it is as small and as rare as possible.
        (config.width, config.height) = (2, 2)
        config.minimumFrameInterval = CMTime(value: 60, timescale: 1)
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        Self.listens(for: 5)
        guard (try? stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)) != nil, (try? await stream.startCapture()) != nil else { return false }
        let isWanted = state.withLockUnchecked { state in
            guard state.watch?.isCancelled == false else { return false }
            (state.stream, state.ended) = (stream, false)
            return true
        }
        guard isWanted else { stream.stopCapture { _ in }; return true }
        cleaner.plays(true, late: Self.latency())
        return true
    }

    private func stop() {
        let stream = state.withLockUnchecked { state in
            defer { (state.stream, state.ended) = (nil, false) }
            return state.stream
        }
        guard let stream else { return }
        cleaner.plays(false)
        stream.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { state.withLockUnchecked { if $0.stream === stream { $0.ended = true } } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sample.isValid else { return }
        let time = sample.presentationTimeStamp.seconds
        try? sample.withAudioBufferList { list, _ in
            guard let format = sample.formatDescription?.audioStreamBasicDescription, let samples = Self.samples(list, format) else { return }
            cleaner.played(samples, at: time)
#if TRIAL
            witness?(samples, time)
#endif
        }
    }

    private static func samples(_ list: UnsafeMutableAudioBufferListPointer, _ format: AudioStreamBasicDescription) -> [Int16]? {
        guard format.mSampleRate == rate, let data = list.first?.mData, let size = list.first?.mDataByteSize else { return nil }
        let floats = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(size) / MemoryLayout<Float>.size)
        let step = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? 1 : max(1, Int(format.mChannelsPerFrame))
        return stride(from: 0, to: floats.count, by: step).map { Int16(max(-32768, min(32767, (floats[$0] * 32768).rounded()))) }
    }

    /// How long the current output device holds a sound back, in seconds. Bluetooth takes a fifth of a second.
    static func latency() -> Double {
        func read<Value: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ value: Value) -> Value? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var value = value, size = UInt32(MemoryLayout<Value>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
        }
        let out = kAudioObjectPropertyScopeOutput
        guard let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0)),
              let rate = read(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, 0.0), rate > 0 else { return 0 }
        var frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize].reduce(0) { $0 + Double(read(device, $1, out, UInt32(0)) ?? 0) }
        if let stream = read(device, kAudioDevicePropertyStreams, out, AudioObjectID(0)) { frames += Double(read(stream, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0) }
        return frames / rate
    }
}
