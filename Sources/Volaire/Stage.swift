import AppKit
import QuartzCore
import SwiftUI
import VolaireLive

/// The glass over every display, with Volaire's own pointer and what it draws.
/// Every click goes through it, and the pictures for the model leave it out. Nothing ever waits for it.
@MainActor
final class Stage {
    /// Over open menus, because Volaire also works in those.
    nonisolated static let level = NSWindow.Level(Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)

    /// Places count from the top left, as everywhere else. AppKit turns the layer over for that, and would turn it back otherwise.
    final class Glass: NSView {
        override var isFlipped: Bool { true }
    }

    @MainActor private final class Pane {
        let window: NSPanel
        let bounds: CGRect
        let drawings = CALayer()
        let pointer = Stage.arrow()

        init(_ screen: NSScreen, bounds: CGRect) {
            self.bounds = bounds
            window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.canHide = false
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.level = Stage.level
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.setAccessibilityElement(false)
            let root = CALayer(), view = Glass(frame: NSRect(origin: .zero, size: screen.frame.size))
            root.frame = view.bounds
            drawings.frame = view.bounds
            root.addSublayer(drawings)
            pointer.opacity = 0
            root.addSublayer(pointer)
            Stage.sharpen(root, screen.backingScaleFactor)
            view.layer = root
            view.wantsLayer = true
            window.contentView = view
            window.setFrame(screen.frame, display: false)
        }

        func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY) }
        func local(_ area: CGRect) -> CGRect { area.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
    }

    /// Where the pointer rests between two tasks, in global points from the top left. Nil when there is no such place in view.
    var home: (() -> CGPoint?)?
    /// Told when the pointer leaves its place and when it is back.
    var away: ((Bool) -> Void)?
    /// Where the pointer is now. Nil at home.
    private(set) var spot: CGPoint?
    private(set) var count = 0
    private var panes: [CGDirectDisplayID: Pane] = [:]
    private var hiding: Task<Void, Never>?
    /// When the last stroke that was asked for will be complete.
    private var drawnUntil: CFTimeInterval = 0
    private var monitors: [Any] = []
    private var switches: (any NSObjectProtocol)?
    /// There is a picture among the drawings, and not only marks. And the app they are in.
    private var hasPicture = false, front: pid_t?
    /// Where something is drawn, so nothing else is put on it. In global points from the top left.
    private(set) var taken: [CGRect] = []
    /// Counts how often everything was taken away.
    private(set) var canvas = 0
    /// Told when there is something new to see.
    var drew: (() -> Void)?
    /// The work is over, but the pointer still shows the user something.
    private var restsLater = false
    private var isCalm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func pane(at point: CGPoint) -> Pane? {
        guard let screen = NSScreen.screens.first(where: { CGDisplayBounds($0.id).contains(point) }) else { return nil }
        let bounds = CGDisplayBounds(screen.id)
        if let pane = panes[screen.id], pane.bounds == bounds { return pane }
        panes[screen.id]?.window.orderOut(nil)
        let pane = Pane(screen, bounds: bounds)
        panes[screen.id] = pane
        return pane
    }

    private func show(_ pane: Pane) {
        hiding?.cancel()
        if !pane.window.isVisible { pane.window.orderFrontRegardless() }
    }

    /// An empty window over the whole screen would still cost something with every picture.
    private func hideSoon() {
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard let self, !Task.isCancelled, spot == nil, count == 0 else { return }
            for pane in panes.values { pane.window.orderOut(nil) }
        }
    }

    // MARK: The pointer

    /// Glides to a place. The step itself does not wait for it.
    func aim(at point: CGPoint) {
        guard let pane = pane(at: point) else { return }
        restsLater = false
        show(pane)
        let pointer = pane.pointer, goal = pane.local(point)
        let from: CGPoint
        if let spot, pane.bounds.contains(spot) { from = pointer.presentation()?.position ?? pane.local(spot) } else {
            // It comes out of the place where it rests, or appears close by.
            from = home?().flatMap { pane.bounds.contains($0) ? pane.local($0) : nil } ?? CGPoint(x: goal.x + 60, y: goal.y + 60)
            for other in panes.values where other !== pane { Self.fade(other.pointer, to: 0, over: 0.15) }
        }
        if spot == nil { away?(true) }
        spot = point
        Self.fade(pointer, to: 1, over: 0.12)
        let way = hypot(goal.x - from.x, goal.y - from.y)
        Self.quietly { pointer.position = goal }
        pointer.removeAnimation(forKey: "move")
        guard way > 1, !isCalm else { return }
        let move = CABasicAnimation(keyPath: "position")
        (move.fromValue, move.toValue) = (from, goal)
        move.duration = min(0.34, 0.14 + way / 6000)
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
        pointer.add(move, forKey: "move")
    }

    /// What it looks like when a step happens.
    func act(_ step: Step, at points: [CGPoint]) {
        guard step.acts else { return }
        // Drawings belong to what was on the screen, and that is about to change.
        clear()
        guard let point = points.first else { return }
        aim(at: points.last ?? point)
        guard let pane = pane(at: point), !isCalm else { return }
        switch step {
        case .click, .drag: ripple(at: pane.local(points.last ?? point), on: pane)
        default: break
        }
    }

    private func ripple(at point: CGPoint, on pane: Pane) {
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -11, y: -11, width: 22, height: 22), transform: nil)
        ring.position = point
        ring.fillColor = Look.purple.withAlphaComponent(0.16).cgColor
        ring.strokeColor = Look.purple.withAlphaComponent(0.65).cgColor
        ring.lineWidth = 1.5
        ring.opacity = 0
        Self.sharpen(ring, pane.window.backingScaleFactor)
        pane.window.contentView?.layer?.insertSublayer(ring, below: pane.pointer)
        let grow = CABasicAnimation(keyPath: "transform.scale"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        (grow.fromValue, grow.toValue) = (0.35, 1.25)
        (fade.fromValue, fade.toValue) = (1, 0)
        both.animations = [grow, fade]
        both.duration = 0.42
        both.beginTime = CACurrentMediaTime() + 0.1
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(both, forKey: nil)
        CATransaction.commit()
    }

    /// Nothing more to do, so it moves out of the way.
    func rest() {
        guard let spot, let pane = pane(at: spot) else { return }
        restsLater = pane.drawings.sublayers?.contains { $0.name == "point" } == true
        guard !restsLater else { return }
        self.spot = nil
        let pointer = pane.pointer
        if let place = home?(), pane.bounds.contains(place), !isCalm {
            let move = CABasicAnimation(keyPath: "position"), from = pointer.presentation()?.position ?? pointer.position
            (move.fromValue, move.toValue) = (from, pane.local(place))
            move.duration = 0.38
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.2, 1)
            Self.quietly { pointer.position = pane.local(place) }
            pointer.add(move, forKey: "move")
            Self.fade(pointer, to: 0, over: 0.16, after: 0.26)
        } else { Self.fade(pointer, to: 0, over: 0.3) }
        away?(false)
        hideSoon()
    }

    // MARK: Drawing

    func draw(_ sketch: Sketch) {
        let middle = CGPoint(x: sketch.extent.midX, y: sketch.extent.midY)
        guard let pane = pane(at: sketch.points.last ?? middle) else { return }
        show(pane)
        let scale = pane.window.backingScaleFactor, now = CACurrentMediaTime()
        if sketch.shape == .point {
            // Only the newest instruction counts.
            for layer in pane.drawings.sublayers ?? [] where layer.name == "point" { layer.removeFromSuperlayer(); count -= 1 }
        }
        let strokes = Sketching.layers(for: sketch, at: pane.local, size: pane.bounds.size)
        let layer = CALayer()
        layer.name = sketch.shape == .point ? "point" : nil
        strokes.forEach(layer.addSublayer)
        Self.sharpen(layer, scale)
        Self.quietly { pane.drawings.addSublayer(layer) }
        count += 1
        let words = strokes.filter { !($0 is CAShapeLayer) }.map { $0.frame.offsetBy(dx: pane.bounds.minX, dy: pane.bounds.minY) }
        switch sketch.shape {
        // Along a line there is room beside it. Only its ends say something.
        case .arrow, .line: taken += [sketch.points.first, sketch.points.last].compactMap { $0.map { CGRect(origin: $0, size: .zero).insetBy(dx: -26, dy: -26) } } + words
        default: taken += words + [sketch.extent.insetBy(dx: -8, dy: -8)]
        }
        if sketch.filled || sketch.shape == .curve { hasPicture = true }
        watch()
        drew?()
        // A picture of many parts should not take longer than looking at it.
        let start = max(now, drawnUntil), length = isCalm ? 0 : drawnUntil - now > 0.6 ? 0.09 : 0.3
        if sketch.shape == .point { aim(at: sketch.points.last ?? middle) }
        guard length > 0 else { return }
        drawnUntil = start + length
        for case let stroke as CAShapeLayer in strokes where stroke.fillColor == nil {
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            (draw.fromValue, draw.toValue) = (0, 1)
            (draw.beginTime, draw.duration, draw.fillMode) = (start, length, .backwards)
            draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stroke.add(draw, forKey: "draw")
        }
        let appear = CABasicAnimation(keyPath: "opacity")
        (appear.fromValue, appear.toValue) = (0, 1)
        (appear.beginTime, appear.duration, appear.fillMode) = (start, min(length, 0.12), .backwards)
        layer.add(appear, forKey: "appear")
        // The pointer holds the pen.
        guard sketch.shape != .point, sketch.shape != .label, let path = strokes.compactMap({ ($0 as? CAShapeLayer)?.path }).first, !path.isEmpty else { return }
        let bounds = pane.bounds, end = path.currentPoint
        let begins = spot == nil || !bounds.contains(spot!)
        if begins { aim(at: CGPoint(x: end.x + bounds.minX, y: end.y + bounds.minY)) }
        let follow = CAKeyframeAnimation(keyPath: "position")
        follow.path = path
        follow.calculationMode = .paced
        (follow.beginTime, follow.duration) = (start, length)
        spot = CGPoint(x: end.x + bounds.minX, y: end.y + bounds.minY)
        Self.quietly { pane.pointer.position = end }
        pane.pointer.add(follow, forKey: "draw\(count)")
    }

    func clear() {
        guard count > 0 else { return }
        count = 0
        drawnUntil = 0
        (hasPicture, taken) = (false, [])
        canvas += 1
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let switches { NSWorkspace.shared.notificationCenter.removeObserver(switches) }
        switches = nil
        for pane in panes.values {
            for layer in pane.drawings.sublayers ?? [] {
                // It is gone already, and only fades.
                layer.name = nil
                CATransaction.begin()
                CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
                Self.fade(layer, to: 0, over: 0.22)
                CATransaction.commit()
            }
        }
        if restsLater { rest() } else { hideSoon() }
    }

    /// A display came or went, or has another size. Nothing here fits any more.
    func reset() {
        clear()
        if spot != nil { away?(false) }
        (spot, restsLater) = (nil, false)
        for pane in panes.values { pane.window.orderOut(nil) }
        panes = [:]
    }

    /// What was marked can be somewhere else once the user scrolls, clicks, uses a shortcut or goes to another app.
    private func watch() {
        guard switches == nil else { return }
        front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var scrolled = 0.0
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            scrolled += abs(event.scrollingDeltaY) + abs(event.scrollingDeltaX)
            if scrolled > 24 { MainActor.assumeIsolated { self?.clear() } }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let isShortcut = event.modifierFlags.contains(.command)
            guard event.keyCode == 53 || isShortcut else { return }
            MainActor.assumeIsolated { if let self, !isShortcut || !self.hasPicture { self.clear() } }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.hasPicture { self.clear() } }
        }) { monitors.append(monitor) }
        switches = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier, pid != getpid() else { return }
            // An app that was opened just before can come forward a moment later.
            MainActor.assumeIsolated { if self?.front != pid { self?.clear() } }
        }
    }

    // MARK: Layers

    private static func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private static func fade(_ layer: CALayer, to opacity: Float, over seconds: Double, after delay: Double = 0) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        quietly { layer.opacity = opacity }
        layer.removeAnimation(forKey: "fade")
        guard from != opacity else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (from, opacity, seconds)
        (fade.beginTime, fade.fillMode) = (CACurrentMediaTime() + delay, .backwards)
        layer.add(fade, forKey: "fade")
    }

    fileprivate static func sharpen(_ layer: CALayer, _ scale: CGFloat) {
        layer.contentsScale = scale
        layer.sublayers?.forEach { sharpen($0, scale) }
    }

    /// See-through and purple, with a light and a dark outline, so it shows on every background without covering much.
    static func arrow() -> CALayer {
        let all = CALayer(), path = Look.arrow
        let edge = CAShapeLayer(), glass = CAGradientLayer(), mask = CAShapeLayer(), line = CAShapeLayer()
        edge.path = path
        edge.fillColor = nil
        edge.strokeColor = Look.purple.withAlphaComponent(0.7).cgColor
        (edge.lineWidth, edge.lineJoin) = (3.2, .round)
        edge.shadowColor = Look.purple.cgColor
        (edge.shadowOpacity, edge.shadowRadius, edge.shadowOffset) = (0.45, 4, .zero)
        mask.path = path
        mask.lineJoin = .round
        glass.frame = path.boundingBoxOfPath.insetBy(dx: -1, dy: -1)
        mask.position = CGPoint(x: -glass.frame.minX, y: -glass.frame.minY)
        glass.colors = [Look.purple.withAlphaComponent(0.20).cgColor, Look.purple.withAlphaComponent(0.42).cgColor]
        (glass.startPoint, glass.endPoint) = (CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1))
        glass.mask = mask
        line.path = path
        line.fillColor = nil
        line.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        (line.lineWidth, line.lineJoin) = (1.3, .round)
        [edge, glass, line].forEach(all.addSublayer)
        all.zPosition = 10
        return all
    }
}

private extension NSScreen {
    var id: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID() }
}

/// What Volaire looks like everywhere.
enum Look {
    static let purple = NSColor(srgbRed: 0.545, green: 0.361, blue: 0.965, alpha: 1)
    /// Under white words.
    static let deep = NSColor(srgbRed: 0.427, green: 0.220, blue: 0.878, alpha: 1)
    /// For words and small signs, which have to be read on glass.
    static let ink = NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.769, green: 0.690, blue: 1, alpha: 1) : NSColor(srgbRed: 0.357, green: 0.169, blue: 0.851, alpha: 1)
    }
    /// Behind words on glass.
    static let ground = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.08, alpha: 1) : .white }
    /// Small words. macOS's own grey is too faint on glass.
    static let quiet = Color.primary.opacity(0.75)

    /// Its tip is at 0,0. Without a tail, so it is not mistaken for the user's own.
    nonisolated(unsafe) static let arrow: CGPath = {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 5.6, y: 18.2))
        path.addQuadCurve(to: CGPoint(x: 7.6, y: 18.3), control: CGPoint(x: 6.5, y: 20.2))
        path.addLine(to: CGPoint(x: 10.6, y: 11.4))
        path.addQuadCurve(to: CGPoint(x: 11.8, y: 10.2), control: CGPoint(x: 11, y: 10.5))
        path.addLine(to: CGPoint(x: 18.4, y: 7.5))
        path.addQuadCurve(to: CGPoint(x: 18.3, y: 5.5), control: CGPoint(x: 20.2, y: 6.5))
        path.closeSubpath()
        return path
    }()
}
