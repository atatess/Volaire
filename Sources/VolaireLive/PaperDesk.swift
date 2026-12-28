#if TRIAL
import AppKit
import CoreVideo
import os

/// A Mac that is only a picture. It writes down what would have been done to it, so replies can be timed
/// without touching the real one.
public final class PaperDesk: World, @unchecked Sendable {
    private struct State { var news = 1, shown: TimeInterval = 0, app = "Finder", pid: pid_t = 100, steps = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let picture: CVPixelBuffer
    private let lens: Lens
    private let log: @Sendable (String) -> Void

    public init?(picture path: String, log: @escaping @Sendable (String) -> Void) {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        picture = buffer
        let size = CGSize(width: image.width, height: image.height)
        lens = Lens(display: 1, bounds: CGRect(origin: .zero, size: size), picture: Lens.picture(for: size, patches: 1600))
        self.log = log
    }

    /// Steps other than opening something.
    public var steps: Int { state.withLock { $0.steps } }
    public func reset() { state.withLock { $0 = State(news: $0.news) } }

    public func open() async throws {}
    public func close() {}
    public func scene() async throws -> Scene {
        let (news, shown) = state.withLock { ($0.news, $0.shown) }
        guard let frame = Frame(buffer: picture, shown: shown, number: news, quietRows: 0) else { throw SightIssue.unavailable }
        return Scene(shots: [.init(lens: lens, frame: frame)])
    }
    public var changes: Int { state.withLock { $0.news } }
    public var news: Int { changes }
    public var newsShown: TimeInterval { state.withLock { $0.shown } }
    public var stirred: TimeInterval { 0 }
    public func newest(in area: CGRect) -> TimeInterval { newsShown }
    public func changed(within seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(min(seconds, 0.02))) }
    public func front() async -> (pid: pid_t, text: String) { state.withLock { ($0.pid, $0.app + " — " + $0.app) } }
    public var frontPID: pid_t { state.withLock { $0.pid } }
    public func hasWindow(_ pid: pid_t) -> Bool { true }
    public var frontWindow: CGRect? { lens.bounds }
    public func reading() async throws -> Reading? { Reading(place: state.withLock { $0.app }, lines: ["This page is still empty."]) }
    public func target(at point: CGPoint) async -> Target { Target(app: state.withLock { $0.app }, role: "AXButton", names: ["Something"]) }
    public func raise(at point: CGPoint) async -> Bool { false }
    public func find(_ name: String, scrolling: Bool) async -> Found { .none }
    public func command(_ path: [String]) async -> Command { .silent }
    public func focus(submitting: Bool) async -> Target { Target(app: state.withLock { $0.app }, role: "AXTextField") }
    public func selection(at point: CGPoint) async -> Target? { Target() }
    public func release() {}
    public func draw(_ sketch: Sketch) async {}
    public func clear() async {}
    public func giveBack() {}
    public var drawings: Int { get async { 0 } }
    public func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect? { nil }
    public func brightness(in area: CGRect) async -> Double? { nil }
    public func application(_ name: String) async -> URL? { nil }
    public var openable: [String: String]? { nil }
    public func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        log("\(step)")
        guard case .open(let name) = step else {
            state.withLock { $0.steps += 1; $0.news += 1; $0.shown = hostTime() }
            return nil
        }
        // An app that runs already takes about this long to come forward.
        try await Task.sleep(for: .milliseconds(250))
        return state.withLock { state in
            state.app = name
            state.pid += 1
            state.news += 1
            state.shown = hostTime()
            return state.pid
        }
    }
}
#endif
