import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox
import os

/// Only these aggregate counters leave the driver. There is no frame history.
public struct ScreenActivity: Equatable, Sendable {
    public let app: String
    public let frames: Int
    public let recognizedRegions: Int
    public let reusedRegions: Int
}

public typealias ScreenObserver = @Sendable (ScreenActivity) async -> Void

enum SightError: Error, LocalizedError, Equatable {
    case preparing, recognitionTimeout, permission, missingWindow, withheld, interrupted, unstable, missingText, noTarget, ambiguous, unverified

    var errorDescription: String? {
        switch self {
        case .preparing: "On-device text recognition is still starting. Try again shortly."
        case .recognitionTimeout: "Reading text on this Mac took too long. Try again shortly."
        case .permission: "Allow Screen Recording for Volaire, then reopen the app."
        case .missingWindow: "I couldn’t match one visible window to this app. Bring the window into view and try again."
        case .withheld: "I can’t reliably separate the content from protected or editable areas in this window."
        case .interrupted: "The screen stream ended or became unavailable."
        case .unstable: "The window changed while I was reading it. Try again when the content is steady."
        case .missingText: "I couldn’t find readable evidence for that topic on screen."
        case .noTarget: "I couldn’t match the exact text to a visible navigation button."
        case .ambiguous: "I found more than one possible match. No button was pressed."
        case .unverified: "I sent one press but couldn’t verify the result. Check the window before trying again."
        }
    }
}

/// A source window in global, top-left screen points. Neither other apps
/// nor the panel should enter the stream, even if they cover this window.
struct SurfaceScope: Equatable, Sendable {
    let pid: Int32
    let bounds: CGRect
    let title: String

    func matches(pid: Int32?, bounds: CGRect, title: String?) -> Bool {
        self.pid == pid && bounds.width > 1 && bounds.height > 1
            && abs(self.bounds.minX - bounds.minX) <= 1 && abs(self.bounds.minY - bounds.minY) <= 1
            && abs(self.bounds.width - bounds.width) <= 1 && abs(self.bounds.height - bounds.height) <= 1
            && (title ?? "") == self.title
    }

    func pixels(_ rect: CGRect, in size: CGSize) -> CGRect {
        rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            .applying(.init(scaleX: size.width / bounds.width, y: size.height / bounds.height))
    }

    func points(_ rect: CGRect, in size: CGSize) -> CGRect {
        rect.applying(.init(scaleX: bounds.width / size.width, y: bounds.height / size.height))
            .offsetBy(dx: bounds.minX, dy: bounds.minY)
    }
}

/// The callback retains a single complete, immutable image buffer. A new frame
/// replaces it immediately, even when Vision is busy with the previous image.
/// No OCR, image conversion, filesystem or network work on the sample queue.
private final class LatestFrame: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Slot {
        var buffer: CVPixelBuffer?
        var number = 0
        var closed = false
        var stopRequested = false
    }
    let chromeHeight: Int
    init(chromeHeight: Int) { self.chromeHeight = chromeHeight }

    // WindowServer can emit complete samples for an animated sharing badge
    // even with no content changes. Compare actual BGRA rows below the
    // masked title bar. Ignore stride padding, never skip content pixels.
    private func identical(_ previous: CVPixelBuffer, _ next: CVPixelBuffer) -> Bool {
        let height = CVPixelBufferGetHeight(next)
        let width = CVPixelBufferGetWidth(next)
        guard height == CVPixelBufferGetHeight(previous), width == CVPixelBufferGetWidth(previous),
              height > chromeHeight, CVPixelBufferGetPixelFormatType(next) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetPixelFormatType(previous) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(previous, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(previous, .readOnly) }
        guard CVPixelBufferLockBaseAddress(next, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(next, .readOnly) }
        guard let lhs = CVPixelBufferGetBaseAddress(previous), let rhs = CVPixelBufferGetBaseAddress(next)
        else { return false }
        let a = CVPixelBufferGetBytesPerRow(previous), b = CVPixelBufferGetBytesPerRow(next)
        guard a >= width * 4 && b >= width * 4 else { return false }
        for y in chromeHeight..<height {
            if memcmp(lhs + y * a, rhs + y * b, width * 4) != 0 { return false }
        }
        return true
    }

    private let slot = OSAllocatedUnfairLock(uncheckedState: Slot())
    var number: Int { slot.withLockUnchecked { $0.number } }
    func current(_ number: Int) -> Bool {
        slot.withLockUnchecked { !$0.closed && $0.buffer != nil && $0.number == number }
    }

    // Dropping a bad sample invalidates this feed. The owner must still
    // tell ScreenCaptureKit to stop once, even after that invalidation.
    @discardableResult
    func invalidate(requestStop: Bool = false) -> Bool {
        slot.withLockUnchecked {
            $0.closed = true
            $0.buffer = nil
            guard requestStop && !$0.stopRequested else { return false }
            $0.stopRequested = true
            return true
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { invalidate() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let records = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let value = records.first?[.status] as? Int, let status = SCFrameStatus(rawValue: value)
        else { invalidate(); return }
        switch status {
        case .idle: return
        case .started: return
        case .complete:
            guard let buffer = sample.imageBuffer else { invalidate(); return }
            if let old = slot.withLockUnchecked({ $0.buffer }), identical(old, buffer) { return }
            slot.withLockUnchecked {
                guard !$0.closed else { return }
                $0.number += 1
                $0.buffer = buffer
            }
        default: invalidate()
        }
    }

    func image(after previous: Int) throws -> (Int, CGImage)? {
        let snapshot = slot.withLockUnchecked { $0 }
        guard !snapshot.closed else { throw SightError.interrupted }
        guard snapshot.number > previous, let buffer = snapshot.buffer else { return nil }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image else { throw SightError.interrupted }
        return (snapshot.number, image)
    }
}

/// Read by one WindowDriver. ScreenCaptureKit owns the producer queue, the
/// inbox synchronizes callbacks, and configuration is immutable after start.
final class SurfaceStream: @unchecked Sendable {
    let scope: SurfaceScope
    let id: CGWindowID
    private let stream: SCStream
    private let inbox: LatestFrame

    private init(scope: SurfaceScope, id: CGWindowID, stream: SCStream, inbox: LatestFrame) {
        self.scope = scope
        self.id = id
        self.stream = stream
        self.inbox = inbox
    }

    static func start(_ scope: SurfaceScope) async throws -> SurfaceStream {
        try await ScreenWork.run(until: .now.advanced(by: .seconds(2))) {
            try await open(scope)
        }
    }

    private static func open(_ scope: SurfaceScope) async throws -> SurfaceStream {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw SightError.permission }
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        let windows = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false).windows
        try Task.checkCancellation()
        let candidates = windows.filter {
            $0.windowLayer == 0
                && scope.matches(pid: $0.owningApplication?.processID, bounds: $0.frame, title: $0.title)
        }
        guard candidates.count == 1, let window = candidates.first, window.isOnScreen else { throw SightError.missingWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale), 2560 / scope.bounds.width, 1800 / scope.bounds.height)
        config.width = max(2, Int((scale * scope.bounds.width / 2).rounded()) * 2)
        config.height = max(2, Int((scale * scope.bounds.height / 2).rounded()) * 2)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.scalesToFit = true
        config.preservesAspectRatio = true
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let inbox = LatestFrame(chromeHeight: Int(32 * CGFloat(config.height) / scope.bounds.height))
        let stream = SCStream(filter: filter, configuration: config, delegate: inbox)
        let queue = DispatchQueue(label: "app.volaire.screen", qos: .userInitiated)
        try stream.addStreamOutput(inbox, type: .screen, sampleHandlerQueue: queue)
        try Task.checkCancellation()
        let source = SurfaceStream(scope: scope, id: window.windowID, stream: stream, inbox: inbox)
        do {
            try await stream.startCapture()
            try Task.checkCancellation()
            return source
        } catch {
            source.close()
            throw error
        }
    }

    var count: Int { inbox.number }
    func current(_ frame: Int) -> Bool { inbox.current(frame) }

    func next(after previous: Int = 0, until deadline: ContinuousClock.Instant) async throws -> (Int, CGImage) {
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard !WindowReader.screenLocked, CGPreflightScreenCaptureAccess() else { throw SightError.interrupted }
            if let image = try inbox.image(after: previous) { return image }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw SightError.unstable
    }

    func close() {
        if inbox.invalidate(requestStop: true) { stream.stopCapture { _ in } }
    }

    deinit { close() }
}

/// One warm-up per process. Only work which actually needs OCR waits
/// for it. A cancelled request stops waiting without cancelling warm-up
/// for later requests. The warm-up image contains no user content.
final class ScreenPreparation: Sendable {
    static let shared = ScreenPreparation()
    private let ready = OSAllocatedUnfairLock(initialState: false)

    init(load: @escaping @Sendable () async -> Void = { ScreenText.prepare() }) {
        Task.detached(priority: .utility) { [ready] in
            await load()
            ready.withLock { $0 = true }
        }
    }

    func wait(until deadline: ContinuousClock.Instant, progress: JourneyProgress) async throws {
        try Task.checkCancellation()
        guard !ready.withLock({ $0 }) else { return }
        await progress("Preparing on-device text recognition…")
        while !ready.withLock({ $0 }) {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw SightError.preparing }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw SightError.preparing }
    }
}

/// An OS request (including a cold Vision call) can block long after the
/// desktop task has been cancelled. Never wait for a late result or give
/// the worker permission to send input. A late stream closes on release.
enum ScreenWork {
    static func run<Value: Sendable>(until deadline: ContinuousClock.Instant,
                                     timeout: SightError = .unstable,
                                     work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw timeout }
        let (results, sink) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let worker = Task {
            do {
                try Task.checkCancellation()
                let value = try await work()
                try Task.checkCancellation()
                sink.yield(value)
                sink.finish()
            } catch { sink.finish(throwing: error) }
        }
        let timer = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                sink.finish(throwing: timeout)
            } catch {}
        }
        defer { worker.cancel(); timer.cancel(); sink.finish() }
        var iterator = results.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw timeout }
        return result
    }
}
