import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import os

public enum SightIssue: Error, LocalizedError, Equatable {
    case permission, locked, unavailable

    public var errorDescription: String? {
        switch self {
        case .permission: "Allow Screen Recording for Volaire in System Settings, then reopen the app."
        case .locked: "The Mac is locked."
        case .unavailable: "macOS stopped sharing the screen. Try again."
        }
    }
}

/// Host time in seconds, on the same clock as each frame's `shown`.
func hostTime() -> TimeInterval { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// Keeps the newest picture of one display. Comparison runs on the capture queue so the
/// newest frame is always ready, and nothing is encoded until a request needs it.
private final class Feed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct State {
        var frame: Frame?
        var watch = Watch()
        var heard = hostTime()
        var ended = false
    }

    let scale: Double
    let quietRows: Int
    let changed: @Sendable () -> Void
    let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(scale: Double, quietRows: Int, changed: @escaping @Sendable () -> Void) {
        self.scale = scale
        self.quietRows = quietRows
        self.changed = changed
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        state.withLockUnchecked { $0.ended = true }
        changed()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let records = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let value = records.first?[.status] as? Int, let status = SCFrameStatus(rawValue: value) else { return }
        let old = state.withLockUnchecked { state -> Frame? in
            state.heard = hostTime()
            if status == .stopped { state.ended = true }
            return state.frame
        }
        // Blank and suspended samples carry no picture. The last complete one stays valid.
        guard status == .complete, let buffer = sample.imageBuffer else { return }
        let time = sample.presentationTimeStamp.seconds
        guard let next = Frame(buffer: buffer, shown: time.isFinite ? time : hostTime(),
                               number: (old?.number ?? 0) + 1, quietRows: quietRows) else { return }
        let change = old.map { next.change(from: $0) }
        let news = state.withLockUnchecked {
            $0.frame = next
            return $0.watch.note(change, columns: next.columns, scale: scale, at: next.shown)
        }
        if news { self.changed() }
#if TRIAL
        if news, let change { Self.witness.withLock { $0 }?(change.tiles.keys.sorted().map { "\($0 % next.columns),\($0 / next.columns)" }) }
#endif
    }
#if TRIAL
    /// Tells a trial which 64-pixel squares counted as news.
    static let witness = OSAllocatedUnfairLock<(@Sendable ([String]) -> Void)?>(initialState: nil)
#endif
}

#if TRIAL
public func witnessNews(_ told: @escaping @Sendable ([String]) -> Void) { Feed.witness.withLock { $0 = told } }
#endif

/// Streams every display while a task needs it. Volaire's own windows are left out.
public final class Sight: @unchecked Sendable {
    private struct Eye {
        let id: CGDirectDisplayID
        let bounds: CGRect
        let lens: Lens
        let stream: SCStream
        let feed: Feed
    }

    private struct State {
        var eyes: [Eye] = []
        /// Grows with every stop, so streams that were still opening then are not kept.
        var stops = 0
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    /// Picture size, in the 32-pixel squares the model is charged for.
    public let patches: Double
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let opening = Gate()

    public init(patches: Double = 1600) { self.patches = patches }
    deinit { stop() }

    /// Starts or repairs the streams. Returns at once when they are healthy.
    public func start() async throws {
        try await opening.run { [self] in
            guard !Self.locked else { throw SightIssue.locked }
            guard CGPreflightScreenCaptureAccess() else { throw SightIssue.permission }
            if healthy { return }
            stop()
            let stops = state.withLockUnchecked { $0.stops }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let main = CGMainDisplayID()
            let displays = content.displays.sorted { ($0.displayID == main ? 0 : 1, $0.frame.minX) < ($1.displayID == main ? 0 : 1, $1.frame.minX) }
            guard !displays.isEmpty else { throw SightIssue.unavailable }
            let own = content.applications.filter { $0.processID == getpid() }
            var eyes: [Eye] = []
            for (index, display) in displays.enumerated() {
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                if #available(macOS 14.2, *) { filter.includeMenuBar = true }
                let bounds = CGDisplayBounds(display.displayID)
                let scale = Double(filter.pointPixelScale)
                let config = SCStreamConfiguration()
                config.width = Int((bounds.width * scale).rounded())
                config.height = Int((bounds.height * scale).rounded())
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.showsCursor = false
                config.capturesAudio = false
                config.queueDepth = 8
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                let lens = Lens(display: index + 1, bounds: bounds,
                                picture: Lens.picture(for: CGSize(width: config.width, height: config.height), patches: patches))
                let feed = Feed(scale: scale, quietRows: index == 0 ? Int(26 * scale) : 0) { [weak self] in self?.wake() }
                let stream = SCStream(filter: filter, configuration: config, delegate: feed)
                try stream.addStreamOutput(feed, type: .screen, sampleHandlerQueue:
                    DispatchQueue(label: "app.volaire.sight.\(index)", qos: .userInteractive))
                do { try await stream.startCapture() } catch {
                    for eye in eyes { eye.stream.stopCapture { _ in } }
                    throw CGPreflightScreenCaptureAccess() ? SightIssue.unavailable : SightIssue.permission
                }
                eyes.append(Eye(id: display.displayID, bounds: bounds, lens: lens, stream: stream, feed: feed))
            }
            let opened = eyes
            let kept = state.withLockUnchecked { state in
                guard state.stops == stops else { return false }
                state.eyes = opened
                return true
            }
            guard kept else {
                for eye in opened { eye.stream.stopCapture { _ in } }
                throw CancellationError()
            }
        }
        let deadline = hostTime() + 1.5
        while !eyes.allSatisfy({ $0.feed.state.withLockUnchecked { $0.frame != nil } }) {
            guard hostTime() < deadline, !eyes.isEmpty else { throw SightIssue.unavailable }
            await changed(within: 0.1)
            try Task.checkCancellation()
        }
    }

    public func stop() {
        let eyes = state.withLockUnchecked { state in
            defer { state.eyes = []; state.stops += 1 }
            return state.eyes
        }
        for eye in eyes { eye.stream.stopCapture { _ in } }
        wake()
    }

    public var running: Bool { !eyes.isEmpty }

    private var eyes: [Eye] { state.withLockUnchecked { $0.eyes } }

    /// False after macOS ended a stream, a display changed, or samples stopped arriving.
    private var healthy: Bool {
        let eyes = eyes
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard !eyes.isEmpty, eyes.count == Int(count) else { return false }
        let now = hostTime()
        return eyes.allSatisfy { eye in
            let (ended, heard) = eye.feed.state.withLockUnchecked { ($0.ended, $0.heard) }
            return !ended && now - heard < 2 && CGDisplayBounds(eye.id) == eye.bounds
        }
    }

    static var locked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// The newest picture of every display.
    func scene() async throws -> Scene {
        if !healthy || Self.locked { try await start() }
        let shots = eyes.compactMap { eye in
            eye.feed.state.withLockUnchecked { $0.frame }.map { Scene.Shot(lens: eye.lens, frame: $0) }
        }
        guard !shots.isEmpty else { throw SightIssue.unavailable }
        return Scene(shots: shots)
    }

    /// Counts every visible change since the streams opened.
    var changes: Int { eyes.reduce(0) { $0 + $1.feed.state.withLockUnchecked { $0.watch.changes } } }

    /// The same without places that move all the time, such as a playing video.
    var news: Int {
        let now = hostTime()
        return eyes.reduce(0) { $0 + $1.feed.state.withLockUnchecked { $0.watch.rest(at: now); return $0.watch.news } }
    }

    func expect() { for eye in eyes { eye.feed.state.withLockUnchecked { $0.watch.expect() } } }

    /// Host time of the last such change.
    var newsShown: TimeInterval { eyes.map { $0.feed.state.withLockUnchecked { $0.watch.newsShown } }.max() ?? 0 }

    var stirred: TimeInterval { eyes.map { $0.feed.state.withLockUnchecked { $0.watch.stirred } }.max() ?? 0 }

    func newest(in area: CGRect) -> TimeInterval {
        eyes.map { eye in
            let part = area.intersection(eye.bounds)
            guard !part.isEmpty else { return 0 }
            let scale = eye.feed.scale
            let pixels = CGRect(x: (part.minX - eye.bounds.minX) * scale, y: (part.minY - eye.bounds.minY) * scale, width: part.width * scale, height: part.height * scale)
            return eye.feed.state.withLockUnchecked { state in state.frame.map { state.watch.newest(in: pixels, columns: $0.columns) } ?? 0 }
        }.max() ?? 0
    }

    // MARK: Waiting

    private func wake() {
        let waiters = state.withLockUnchecked { state in
            defer { state.waiters = [:] }
            return state.waiters
        }
        for waiter in waiters.values { waiter.resume() }
    }

    private func release(_ id: UUID) {
        state.withLockUnchecked { $0.waiters.removeValue(forKey: id) }?.resume()
    }

    /// Returns at the next news, on cancellation, or after `seconds`.
    func changed(within seconds: TimeInterval) async {
        guard seconds > 0, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLockUnchecked { $0.waiters[id] = continuation }
                // Only now can the timer find the waiter it has to release.
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds) { [weak self] in self?.release(id) }
                if Task.isCancelled { release(id) }
            }
        } onCancel: { release(id) }
    }
}

/// Lets one caller open the streams while others wait for the same result.
private actor Gate {
    private var current: Task<Void, any Error>?

    func run(_ work: @escaping @Sendable () async throws -> Void) async throws {
        if let current { return try await current.value }
        let task = Task { try await work() }
        current = task
        defer { current = nil }
        try await task.value
    }
}
