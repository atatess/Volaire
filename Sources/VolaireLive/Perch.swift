import CoreGraphics
import Foundation

/// Where a step has put the user's pointer. It goes back to them as soon as nothing there needs it:
/// many menus of web pages close when the pointer leaves them.
struct Perch {
    /// Something that opened beside the pointer.
    struct Opening {
        /// In global points.
        let area: CGRect
        /// What was there before, and how much of that it covers.
        let before: [UInt8]
        let share: Double
        let window: CGRect?
    }
    let point: CGPoint
    /// A click can open something. Scrolling and dragging cannot.
    private(set) var opens: Bool
    private(set) var opening: Opening?

    init(at point: CGPoint, opens: Bool, after last: Perch? = nil) {
        (self.point, self.opens) = (point, opens)
        // A click inside a menu may leave it open.
        if let opening = last?.opening, opening.area.insetBy(dx: -12, dy: -12).contains(point) { self.opening = opening }
    }

    /// Itself as long as something is open there that needs the pointer. `old` is the picture from before the last steps, `new` the one after them.
    func kept(since old: Scene?, now new: Scene, window: CGRect?) -> Perch? {
        var kept = self
        var closed = CGRect.null
        if let now = opening, now.window != window || (new.differs(from: now.before, in: now.area) ?? 0) < now.share / 2 { (kept.opening, closed) = (nil, now.area) }
        // What just closed there also looks different now.
        if opens, let old, let found = Self.opening(at: point, old, new, window), !closed.insetBy(dx: -24, dy: -24).contains(found.area) { kept.opening = found }
        kept.opens = false
        return kept.opening == nil ? nil : kept
    }

    private static func opening(at point: CGPoint, _ old: Scene, _ new: Scene, _ window: CGRect?) -> Opening? {
        guard let shot = new.shots.first(where: { $0.lens.bounds.contains(point) }), let past = old.shots.first(where: { $0.lens == shot.lens }) else { return nil }
        let bounds = shot.lens.bounds, scale = Double(shot.frame.width) / bounds.width
        let here = CGPoint(x: (point.x - bounds.minX) * scale, y: (point.y - bounds.minY) * scale)
        guard let part = shot.frame.change(from: past.frame).patches(within: 16 * scale).first(where: { $0.insetBy(dx: -24 * scale, dy: -24 * scale).contains(here) }) else { return nil }
        let area = CGRect(x: part.minX / scale + bounds.minX, y: part.minY / scale + bounds.minY, width: part.width / scale, height: part.height / scale)
        // A row that is now selected is not that high, and a new page fills the window.
        let most = window.map { $0.width * $0.height } ?? bounds.width * bounds.height
        guard area.width >= 56, area.height >= 56, area.width * area.height < 0.7 * most, let before = old.sample(of: area) else { return nil }
        let share = new.differs(from: before, in: area) ?? 0
        return share > 0.1 ? Opening(area: area, before: before, share: share, window: window) : nil
    }
}

extension Frame.Change {
    /// The places that changed, in pixels. Those that are closer to each other than `gap` count as one.
    func patches(within gap: Double) -> [CGRect] {
        guard !everything else { return [] }
        var patches: [CGRect] = []
        for tile in tiles.values {
            var patch = CGRect(x: tile.left, y: tile.top, width: tile.right - tile.left + 1, height: tile.bottom - tile.top + 1)
            while let near = patches.firstIndex(where: { $0.insetBy(dx: -gap, dy: -gap).intersects(patch) }) { patch = patch.union(patches.remove(at: near)) }
            patches.append(patch)
        }
        return patches
    }
}

private extension Scene {
    /// The brightness of 32 by 32 points of an area, given in global points. That is enough to know it again.
    func sample(of area: CGRect) -> [UInt8]? {
        guard let shot = shots.first(where: { $0.lens.bounds.contains(CGPoint(x: area.midX, y: area.midY)) }) else { return nil }
        let bounds = shot.lens.bounds, scale = Double(shot.frame.width) / bounds.width
        return shot.frame.sample(in: CGRect(x: (area.minX - bounds.minX) * scale, y: (area.minY - bounds.minY) * scale, width: area.width * scale, height: area.height * scale))
    }

    /// How much of the area looks different, from 0 to 1.
    func differs(from before: [UInt8], in area: CGRect) -> Double? {
        guard let now = sample(of: area), now.count == before.count else { return nil }
        return Double(zip(now, before).count { abs(Int($0) - Int($1)) > 6 }) / Double(now.count)
    }
}
