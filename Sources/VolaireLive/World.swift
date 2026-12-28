import ApplicationServices
import CoreGraphics
import Foundation

/// The Mac as the pilot uses it. Tests replace it with a scripted one.
public protocol World: Sendable {
    func open() async throws
    func close()
    func scene() async throws -> Scene
    /// Counts every visible change.
    var changes: Int { get }
    /// Counts visible changes outside places that move all the time, such as a playing video.
    var news: Int { get }
    /// Host time of the last news.
    var newsShown: TimeInterval { get }
    /// Host time of the last large movement, such as a window that opens.
    var stirred: TimeInterval { get }
    /// Host time of the last news inside `area`, in global screen points.
    func newest(in area: CGRect) -> TimeInterval
    /// Returns at the next news, or after `seconds`.
    func changed(within seconds: TimeInterval) async
    func front() async -> (pid: pid_t, text: String)
    var frontPID: pid_t { get }
    /// Whether an app that was just opened shows a window yet.
    func hasWindow(_ pid: pid_t) -> Bool
    /// The front app's topmost window, in global screen points.
    var frontWindow: CGRect? { get }
    /// The text of the front window. Nil when its app does not answer.
    func reading() async throws -> Reading?
    func target(at point: CGPoint) async -> Target
    /// Brings the window at that place to the front. False when nothing there needs it.
    func raise(at point: CGPoint) async -> Bool
    /// Looks for the one control of the front app that is called `name`. `scrolling` may bring it into sight on a page.
    func find(_ name: String, scrolling: Bool) async -> Found
    /// Looks up a command of the front app's menu bar without opening the menu.
    func command(_ path: [String]) async -> Command
    /// `submitting` also looks for the button that Return would press.
    func focus(submitting: Bool) async -> Target
    /// The files that go along when the one at `point` is dragged. Nil when Finder did not say.
    func selection(at point: CGPoint) async -> Target?
    /// Carries out one step. `points` are its places in global screen points.
    /// Returns the app that comes to the front when the step opens one.
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t?
    /// Where the app is that `open` would start for this name.
    func application(_ name: String) async -> URL?
    /// The apps that open as soon as the user names one, by what people call them. Nil when nothing opens without the model.
    var openable: [String: String]? { get }
    /// Lets go of anything still held down.
    func release()
    /// Puts the pointer back where the user left it, unless they have moved it since.
    func giveBack()
    /// Draws over the screen, and does not wait until it is drawn.
    func draw(_ sketch: Sketch) async
    /// Takes away everything that was drawn.
    func clear() async
    /// How much of what was drawn is still there.
    var drawings: Int { get async }
    /// A place for something of this size where little is to see, in global points. Nil while the screen is not watched.
    func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect?
    /// How bright the screen is there, from 0 to 1. Nil while the screen is not watched.
    func brightness(in area: CGRect) async -> Double?
}

/// The real Mac: every display, the mouse and the keyboard.
public final class Desk: World {
    private let sight: Sight
    private let hands: Hands

    @MainActor public init(patches: Double = 1600) {
        sight = Sight(patches: patches)
        hands = Hands()
    }

    public func open() async throws {
        do { try await sight.start() } catch is CancellationError {
            // Someone closed the streams while they were opening. This caller still needs them.
            try Task.checkCancellation()
            try await sight.start()
        }
    }
    public func close() { sight.stop() }
    public func scene() async throws -> Scene { try await sight.scene() }
    public var changes: Int { sight.changes }
    public var news: Int { sight.news }
    public var newsShown: TimeInterval { sight.newsShown }
    public var stirred: TimeInterval { sight.stirred }
    public func newest(in area: CGRect) -> TimeInterval { sight.newest(in: area) }
    public func changed(within seconds: TimeInterval) async { await sight.changed(within: seconds) }
    public func front() async -> (pid: pid_t, text: String) { await Probe.front() }
    public var frontPID: pid_t { Probe.frontPID }
    public func hasWindow(_ pid: pid_t) -> Bool { Probe.window(of: pid) != nil }
    public var frontWindow: CGRect? { Probe.window(of: Probe.frontPID) }
    public func reading() async throws -> Reading? { try await Probe.reading() }
    public func target(at point: CGPoint) async -> Target { await Probe.target(at: point) }
    public func raise(at point: CGPoint) async -> Bool { await Probe.raise(at: point) }
    public func find(_ name: String, scrolling: Bool) async -> Found { await Probe.find(name, scrolling: scrolling) }
    public func command(_ path: [String]) async -> Command { await Probe.command(path) }
    public func focus(submitting: Bool) async -> Target { await Probe.focus(submitting: submitting) }
    public func selection(at point: CGPoint) async -> Target? { await Probe.selection(at: point) }
    public func application(_ name: String) async -> URL? { await Hands.application(named: Hands.split(name).thing) }
    public var openable: [String: String]? { Opening.installed }
    public func release() { hands.release() }
    public func giveBack() { hands.giveBack() }
    // The app draws in windows of its own. Whoever puts them on the screen answers for them.
    public func draw(_ sketch: Sketch) async {}
    public func clear() async {}
    public var drawings: Int { 0 }
    public func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) async -> CGRect? {
        guard sight.running else { return nil }
        return try? await sight.scene().room(for: size, near: anchor, in: bounds, avoiding: avoiding)
    }
    public func brightness(in area: CGRect) async -> Double? { sight.running ? try? await sight.scene().brightness(in: area) : nil }

    public func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? {
        guard AXIsProcessTrusted() else { throw HandsIssue.accessibility }
        sight.expect()
        switch step {
        case let .click(_, button, count, _, held): try await hands.click(at: points[0], button: button, count: count, holding: held)
        case .hover: try hands.move(to: points[0])
        case .drag: try await hands.drag(from: points[0], to: points[1])
        case let .scroll(_, dx, dy): try await hands.scroll(at: points[0], dx: dx, dy: dy)
        case .type(let text): try await hands.type(text)
        case .press(let chord): try await hands.press(chord)
        case .open(let name): return try await hands.open(name, in: await Probe.folder())
        case .menu(let path): guard await Probe.choose(path) else { throw HandsIssue.failed }
        case .look, .gather, .wait, .draw, .clear, .note, .say, .ask, .done: break
        }
        return nil
    }
}
