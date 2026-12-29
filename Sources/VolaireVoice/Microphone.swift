import AVFoundation
import CoreAudio
import os

/// The Mac's chosen microphone. It is on only between `open` and `close`, and nothing it hears is kept.
public final class Microphone: Ear, @unchecked Sendable {
    private struct State {
        var engine: AVAudioEngine?
        var sink: AsyncThrowingStream<[Int16], any Error>.Continuation?
        var changes: (any NSObjectProtocol)?
        var closed = false
        var cleaner: Cleaner?
        var playback: Playback?
    }

    /// What the last microphone learned about the room. The next one is most likely in the same place.
    private static let learned = OSAllocatedUnfairLock(initialState: EchoFilter())

    private let queue = DispatchQueue(label: "volaire.microphone", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    /// What macOS calls the microphone that is chosen now. Nil without one.
    public static var name: String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    /// Asks the user the first time.
    public static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    public func open() async throws -> AsyncThrowingStream<[Int16], any Error> {
        guard await Self.allowed() else { throw VoiceIssue.denied }
        let (stream, sink) = AsyncThrowingStream<[Int16], any Error>.makeStream()
        let cleaner = Cleaner(Self.learned.withLock { $0 }) { sink.yield($0) }, playback = Playback(cleaner)
        state.withLockUnchecked { ($0.sink, $0.cleaner, $0.playback) = (sink, cleaner, playback) }
        playback.open()
        // Starting the hardware can take a while.
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { done.resume(with: Result { try self.start() }) }
        }
        return stream
    }

    public func close() {
        state.withLockUnchecked { $0.closed = true }
        queue.async { self.end() }
    }

    private func start() throws {
        guard !state.withLockUnchecked({ $0.closed }) else { throw CancellationError() }
        let engine = AVAudioEngine(), input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceIssue.microphone }
        let cleaner = state.withLockUnchecked { $0.cleaner }, id = ObjectIdentifier(engine)
        Self.tap(input, format) { cleaner?.heard($0, at: $1, now: AVAudioTime.seconds(forHostTime: mach_absolute_time())) }
        let changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            // Another microphone was chosen or plugged in. The engine has stopped by now.
            guard let self else { return }
            queue.asyncAfter(deadline: .now() + 0.2) {
                // One change can be told more than once. By then another engine runs already.
                guard let now = self.state.withLockUnchecked({ $0.engine }), ObjectIdentifier(now) == id, !now.isRunning else { return }
                self.restart()
            }
        }
        state.withLockUnchecked { ($0.engine, $0.changes) = (engine, changes) }
        engine.prepare()
        do { try engine.start() } catch { stop(); throw VoiceIssue.microphone }
    }

    /// Apart, so the block belongs to no actor: the system calls it on a thread of its own.
    private static func tap(_ input: AVAudioInputNode, _ format: AVAudioFormat, _ give: @escaping @Sendable ([Int16], Double) -> Void) {
        let resampler = Resampler()
        // Without a format of its own. One that no longer fits the device would end the app.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 50), format: nil) { buffer, time in
            let samples = resampler.convert(buffer)
            if !samples.isEmpty { give(samples, AVAudioTime.seconds(forHostTime: time.isHostTimeValid ? time.hostTime : mach_absolute_time())) }
        }
    }

    /// Wireless headphones can take a second or two to be ready.
    private func restart(tries: Int = 8) {
        guard !state.withLockUnchecked({ $0.closed }) else { return }
        stop()
        do { try start() } catch {
            guard tries > 1 else { return state.withLockUnchecked { $0.sink }?.finish(throwing: error) ?? () }
            queue.asyncAfter(deadline: .now() + 0.3) { self.restart(tries: tries - 1) }
        }
    }

    private func stop() {
        let (engine, changes) = state.withLockUnchecked { state in
            defer { (state.engine, state.changes) = (nil, nil) }
            return (state.engine, state.changes)
        }
        if let changes { NotificationCenter.default.removeObserver(changes) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    private func end() {
        stop()
        let (sink, cleaner, playback) = state.withLockUnchecked { state in
            defer { (state.sink, state.cleaner, state.playback) = (nil, nil, nil) }
            return (state.sink, state.cleaner, state.playback)
        }
        playback?.close()
        if let learned = cleaner?.learned { Self.learned.withLock { $0 = learned } }
        sink?.finish()
    }
}

/// The apps besides Volaire that are making or taking sound: music, a video or a call. A microphone hears all of that too.
public struct OtherSound: Equatable, Sendable {
    /// Bundle identifiers, or an empty text for a program that has none.
    public var playing: [String], recording: [String]
    public var isQuiet: Bool { playing.isEmpty && recording.isEmpty }

    public init(playing: [String] = [], recording: [String] = []) { (self.playing, self.recording) = (playing, recording) }

    /// Fast enough for every word. Only the first time takes a tenth of a second.
    public static func now() -> OtherSound { Programs.shared.sound }

    /// Knows which programs play or record something. macOS takes 0.4 ms to say that about one of them, and there are dozens.
    /// So it tells by itself when one begins or ends, and only those are asked for more.
    final class Programs: Sendable {
        static let shared = Programs()
        struct Program { let id: pid_t, name: String; var isWatched: Bool, isBusy: Bool, records: Bool }
        private struct State { var known: [AudioObjectID: Program] = [:], checked = ContinuousClock.now }
        private let state = OSAllocatedUnfairLock(initialState: State()), queue = DispatchQueue(label: "app.volaire.sound", qos: .userInitiated)
        private static let system = AudioObjectID(kAudioObjectSystemObject), news = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyServiceRestarted]

        /// It has to live as long as the app, because macOS keeps a pointer to it.
        init() { queue.sync { begin() } }

        /// Those that use sound in any way, besides Volaire.
        var busy: [AudioObjectID: Program] {
            // News can get lost. So it is checked now and then, and nobody waits for that.
            let (busy, isOld) = state.withLock { state in
                let isOld = state.checked.duration(to: .now) > .seconds(10)
                if isOld { state.checked = .now }
                return (state.known.filter { $0.value.isBusy && $0.value.id != getpid() }, isOld)
            }
            if isOld { queue.async { self.check() } }
            return busy
        }

        var sound: OtherSound {
            var sound = OtherSound()
            for (process, program) in busy where !OtherSound.isOurs(program.name) {
                // When macOS does not answer, a call goes on until it is known to be over.
                let plays = value(process, kAudioProcessPropertyIsRunningOutput) == 1, records = value(process, kAudioProcessPropertyIsRunningInput).map { $0 == 1 } ?? program.records
                if records != program.records { state.withLock { $0.known[process]?.records = records } }
                if plays { sound.playing.append(program.name) }
                if records { sound.recording.append(program.name) }
            }
            return sound
        }

        /// macOS calls it on a thread of its own, where nothing may wait.
        private static let tell: AudioObjectPropertyListenerProc = { object, count, addresses, programs in
            guard let programs else { return noErr }
            Unmanaged<Programs>.fromOpaque(programs).takeUnretainedValue().told(object, (0..<Int(count)).map { addresses[$0].mSelector })
            return noErr
        }

        func told(_ object: AudioObjectID, _ news: [AudioObjectPropertySelector]) {
            queue.async {
                if object != Self.system { return self.ask(object) }
                // After that, macOS has forgotten whom to tell, and its numbers can mean other programs (`AudioHardware.h`).
                if news.contains(kAudioHardwarePropertyServiceRestarted) { self.begin() } else { self.update() }
            }
        }

        /// All of it, from the start.
        private func begin() {
            forget()
            for news in Self.news { _ = watch(Self.system, news) }
            update(isNew: true)
        }

        /// Asks macOS to tell nothing any more.
        func forget() {
            for news in Self.news { drop(Self.system, news) }
            let known = state.withLock { state in
                for process in state.known.keys { state.known[process]?.isWatched = false }
                return Array(state.known.keys)
            }
            for process in known { drop(process, kAudioProcessPropertyIsRunning) }
        }

        /// Whatever is not as it was told means that news got lost.
        private func check() {
            guard let now = OtherSound.processes() else { return later() }
            let known = state.withLock { $0.known }
            if Set(now) != Set(known.keys) || known.contains(where: { process, program in !program.isWatched || value(process, kAudioProcessPropertyIsRunning).map { ($0 == 1) != program.isBusy } ?? false }) { begin() }
        }

        /// Programs have come or gone. If macOS does not say which ones there are, all stays as it was.
        private func update(isNew: Bool = false) {
            guard let now = OtherSound.processes() else { return later() }
            let known = state.withLock { state in
                state.known = state.known.filter { now.contains($0.key) }
                return isNew ? [] : Set(state.known.keys)
            }
            for process in now where !known.contains(process) {
                // First the news, then the question, so nothing is missed in between.
                let isWatched = watch(process, kAudioProcessPropertyIsRunning)
                guard let id = value(process, kAudioProcessPropertyPID), let isBusy = value(process, kAudioProcessPropertyIsRunning) else {
                    // It is just ending, or macOS is not ready yet.
                    later()
                    continue
                }
                let program = Program(id: pid_t(bitPattern: id), name: name(process), isWatched: isWatched, isBusy: isBusy == 1, records: value(process, kAudioProcessPropertyIsRunningInput) == 1)
                state.withLock { $0.known[process] = program }
            }
        }

        private func ask(_ process: AudioObjectID) {
            guard let isBusy = value(process, kAudioProcessPropertyIsRunning) else { return }
            state.withLock { $0.known[process]?.isBusy = isBusy == 1 }
        }

        /// With the first word that comes a second from now.
        private func later() { state.withLock { $0.checked = .now - .seconds(9) } }

        private func watch(_ object: AudioObjectID, _ news: AudioObjectPropertySelector) -> Bool {
            var address = OtherSound.address(news)
            return AudioObjectAddPropertyListener(object, &address, Self.tell, Unmanaged.passUnretained(self).toOpaque()) == noErr
        }

        private func drop(_ object: AudioObjectID, _ news: AudioObjectPropertySelector) {
            var address = OtherSound.address(news)
            AudioObjectRemovePropertyListener(object, &address, Self.tell, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    /// Nil when macOS does not say.
    private static func processes() -> [AudioObjectID]? {
        var address = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }
        return Array(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// macOS hands the sound of the Mac to Volaire through this service, which then looks like an app that records. That is no call.
    /// At any other time it may be someone who records the screen and talks to that.
    static func isOurs(_ app: String, now: Date = Date()) -> Bool { app == "com.apple.replayd" && now < Playback.listensUntil.withLock { $0 } }

    private static func value(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func name(_ process: AudioObjectID) -> String {
        var address = address(kAudioProcessPropertyBundleID), name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }
}
