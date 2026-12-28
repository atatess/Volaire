import CoreGraphics
import Foundation

/// How much there is to see in each part of a display. Bubbles go where that is little.
public struct Detail {
    /// Points along the side of a square.
    static let side = 16.0
    /// How far something may be from what it is about. Beyond that nobody would look for it there.
    public static let reach = 400.0
    let columns: Int, rows: Int
    /// Sums over everything above and to the left, so any area is added up at once.
    private let sums: [Float]

    init(columns: Int, rows: Int, _ values: [Float]) {
        (self.columns, self.rows) = (columns, rows)
        var sums = [Float](repeating: 0, count: (columns + 1) * (rows + 1))
        for row in 0..<rows {
            var line: Float = 0
            for column in 0..<columns {
                line += values[row * columns + column]
                sums[(row + 1) * (columns + 1) + column + 1] = sums[row * (columns + 1) + column + 1] + line
            }
        }
        self.sums = sums
    }

    /// The average inside an area, in points from the top left of the display. 0 is plain, 1 is full of edges.
    func amount(in area: CGRect) -> Double {
        let left = max(0, Int(area.minX / Self.side)), right = min(columns, Int((area.maxX / Self.side).rounded(.up)))
        let top = max(0, Int(area.minY / Self.side)), bottom = min(rows, Int((area.maxY / Self.side).rounded(.up)))
        guard left < right, top < bottom else { return 0 }
        func sum(_ row: Int, _ column: Int) -> Float { sums[row * (columns + 1) + column] }
        return Double(sum(bottom, right) - sum(top, right) - sum(bottom, left) + sum(top, left)) / Double((right - left) * (bottom - top))
    }

    /// The best place for something of this size: calm, near `anchor`, and off everything in `avoiding`.
    /// All in points from the top left of the display.
    func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) -> CGRect? {
        let bounds = bounds.insetBy(dx: 12, dy: 12)
        guard size.width <= bounds.width, size.height <= bounds.height else { return nil }
        var best: (place: CGRect, cost: Double)?
        func consider(_ origin: CGPoint) {
            let place = CGRect(origin: origin, size: size)
            guard bounds.contains(place) else { return }
            // The gap to the anchor, not the way between two corners: a wide bubble beside it is still beside it.
            let gap = hypot(max(place.minX - anchor.x, 0, anchor.x - place.maxX), max(place.minY - anchor.y, 0, anchor.y - place.maxY))
            guard gap <= Self.reach else { return }
            var cost = gap / 260 + (gap < 14 ? 1 : 0)
            guard cost < best?.cost ?? .infinity else { return }
            for area in avoiding where area.intersects(place) {
                let common = area.intersection(place)
                cost += 6 + 6 * common.width * common.height / (place.width * place.height)
            }
            guard cost < best?.cost ?? .infinity else { return }
            cost += min(amount(in: place) * 14, 5)
            if cost < best?.cost ?? .infinity { best = (place, cost) }
        }
        // Close by first, because then most of the others need no second look.
        let step = 24.0
        for x in [anchor.x + 22, anchor.x - size.width - 22] { for y in [anchor.y + 18, anchor.y - size.height - 18] { consider(CGPoint(x: x, y: y)) } }
        for y in stride(from: bounds.minY, through: bounds.maxY - size.height, by: step) {
            for x in stride(from: bounds.minX, through: bounds.maxX - size.width, by: step) { consider(CGPoint(x: x, y: y)) }
        }
        return best?.place
    }
}

extension Scene {
    /// How bright the screen is there, in global points. 0 is black, 1 is white.
    public func brightness(in area: CGRect) -> Double? {
        guard let shot = shots.first(where: { $0.lens.bounds.contains(CGPoint(x: area.midX, y: area.midY)) }) else { return nil }
        let bounds = shot.lens.bounds, scale = Double(shot.frame.width) / bounds.width
        return shot.frame.brightness(in: CGRect(x: (area.minX - bounds.minX) * scale, y: (area.minY - bounds.minY) * scale, width: area.width * scale, height: area.height * scale))
    }

    /// A calm place near a point, in global screen points. `bounds` is what is free of the menu bar and the Dock.
    public func room(for size: CGSize, near anchor: CGPoint, in bounds: CGRect, avoiding: [CGRect]) -> CGRect? {
        guard let shot = shots.first(where: { $0.lens.bounds.contains(anchor) }) ?? shots.first else { return nil }
        let origin = shot.lens.bounds.origin
        func local(_ area: CGRect) -> CGRect { area.offsetBy(dx: -origin.x, dy: -origin.y) }
        let detail = shot.frame.detail(scale: Double(shot.frame.width) / shot.lens.bounds.width)
        return detail.room(for: size, near: CGPoint(x: anchor.x - origin.x, y: anchor.y - origin.y), in: local(bounds), avoiding: avoiding.map(local))?
            .offsetBy(dx: origin.x, dy: origin.y)
    }
}
