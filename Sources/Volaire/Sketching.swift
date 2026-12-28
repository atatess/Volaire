import AppKit
import QuartzCore
import VolaireLive

/// Turns what the model wants drawn into layers.
@MainActor
enum Sketching {
    /// `local` brings a place of the screen to the display it is on.
    static func layers(for sketch: Sketch, at local: (CGPoint) -> CGPoint, size: CGSize) -> [CALayer] {
        let points = sketch.points.map(local), area = sketch.area.map { CGRect(origin: local($0.origin), size: $0.size) }
        func words(_ area: CGRect) -> [CALayer] { sketch.text.isEmpty ? [] : [chip(sketch.text, beside: area, in: size)] }
        switch sketch.shape {
        case .label: return points.first.map { [chip(sketch.text, at: $0, in: size)] } ?? []
        case .point:
            guard let point = points.first else { return [] }
            var layers: [CALayer] = []
            if let area { layers += stroke(CGPath(roundedRect: area, cornerWidth: min(8, area.height / 2), cornerHeight: min(8, area.height / 2), transform: nil), nil, filled: false) }
            if !sketch.text.isEmpty { layers.append(chip(sketch.text, beside: CGRect(origin: point, size: CGSize(width: 20, height: 20)).union(area ?? .null), in: size)) }
            return layers
        case .circle: return area.map { stroke(sketch.filled ? CGPath(ellipseIn: $0, transform: nil) : loop(around: $0), sketch.tint, filled: sketch.filled) + words($0) } ?? []
        case .box:
            return area.map { area in
                let corner = min(6, area.width / 4, area.height / 4)
                return stroke(CGPath(roundedRect: area, cornerWidth: corner, cornerHeight: corner, transform: nil), sketch.tint, filled: sketch.filled) + words(area)
            } ?? []
        case .underline:
            return area.map { area in
                let path = CGMutablePath()
                path.move(to: CGPoint(x: area.minX, y: area.maxY + 1))
                path.addQuadCurve(to: CGPoint(x: area.maxX, y: area.maxY), control: CGPoint(x: area.midX, y: area.maxY + 4))
                return stroke(path, sketch.tint, filled: false) + words(area)
            } ?? []
        case .line:
            let path = CGMutablePath()
            path.addLines(between: points)
            if sketch.filled { path.closeSubpath() }
            return stroke(path, sketch.tint, filled: sketch.filled)
        case .curve: return stroke(smooth(points, closed: sketch.filled), sketch.tint, filled: sketch.filled)
        case .arrow:
            guard let from = points.first, let next = points.dropFirst().first else { return [] }
            // The words stand where the arrow begins, on the side it does not go to.
            var chips = words(CGRect(origin: from, size: .zero))
            if let chip = chips.first {
                let down = next.y >= from.y, side = abs(next.x - from.x) > 2 * abs(next.y - from.y)
                chip.frame.origin.x = max(8, min(size.width - chip.frame.width - 8, side ? (next.x > from.x ? from.x - chip.frame.width - 6 : from.x + 6) : from.x - chip.frame.width / 2))
                chip.frame.origin.y = max(32, min(size.height - chip.frame.height - 8, side ? from.y - chip.frame.height / 2 : down ? from.y - chip.frame.height - 6 : from.y + 6))
                chips = [chip]
            }
            return stroke(arrow(points), sketch.tint, filled: false) + chips
        }
    }

    private static func color(_ tint: Drawing.Tint?) -> NSColor { tint.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) } ?? Look.purple }

    /// A line with a faint edge around it, so it also shows on a background of its own colour.
    private static func stroke(_ path: CGPath, _ tint: Drawing.Tint?, filled: Bool) -> [CAShapeLayer] {
        let color = color(tint)
        func layer(_ width: CGFloat, _ color: NSColor) -> CAShapeLayer {
            let layer = CAShapeLayer()
            layer.path = path
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            (layer.lineWidth, layer.lineCap, layer.lineJoin) = (width, .round, .round)
            return layer
        }
        if filled {
            let layer = CAShapeLayer()
            layer.path = path
            layer.fillColor = color.cgColor
            return [layer]
        }
        let isLight = (color.usingColorSpace(.sRGB) ?? color).luminance > 0.75
        return [layer(6.5, (isLight ? NSColor.black : .white).withAlphaComponent(isLight ? 0.25 : 0.5)), layer(3.5, color.withAlphaComponent(0.95))]
    }

    /// Around something, a little past where it began, as by hand.
    private static func loop(around area: CGRect) -> CGPath {
        let path = CGMutablePath(), turns = 1.06, steps = 60
        for step in 0...steps {
            let part = Double(step) / Double(steps), angle = -2.2 + part * turns * 2 * .pi, wide = 1 + 0.03 * part
            let point = CGPoint(x: area.midX + cos(angle) * area.width / 2 * wide, y: area.midY + sin(angle) * area.height / 2 * wide)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// One curve through all places.
    static func smooth(_ points: [CGPoint], closed: Bool) -> CGPath {
        let path = CGMutablePath()
        guard points.count > 2 else { path.addLines(between: points); return path }
        var points = points
        let meets = hypot(points[0].x - points[points.count - 1].x, points[0].y - points[points.count - 1].y) < 3
        if meets { points.removeLast() }
        let closed = closed || meets, count = points.count
        func at(_ index: Int) -> CGPoint { closed ? points[(index + count) % count] : points[max(0, min(count - 1, index))] }
        path.move(to: points[0])
        for index in 0..<(closed ? count : count - 1) {
            let (before, from, to, after) = (at(index - 1), at(index), at(index + 1), at(index + 2))
            path.addCurve(to: to, control1: CGPoint(x: from.x + (to.x - before.x) / 6, y: from.y + (to.y - before.y) / 6),
                          control2: CGPoint(x: to.x - (after.x - from.x) / 6, y: to.y - (after.y - from.y) / 6))
        }
        if closed { path.closeSubpath() }
        return path
    }

    private static func arrow(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath(), tip = points[points.count - 1]
        var last = points[points.count - 2]
        if points.count == 2 {
            // A slight bend looks drawn, and leaves what lies on the straight way readable.
            let (from, across) = (points[0], CGVector(dx: tip.x - points[0].x, dy: tip.y - points[0].y))
            last = CGPoint(x: from.x + across.dx / 2 + across.dy * 0.12, y: from.y + across.dy / 2 - across.dx * 0.12)
            path.move(to: from)
            path.addQuadCurve(to: tip, control: last)
        } else { path.addPath(smooth(points, closed: false)) }
        let angle = atan2(tip.y - last.y, tip.x - last.x), long = min(16, max(9, hypot(tip.x - last.x, tip.y - last.y) / 3))
        path.move(to: CGPoint(x: tip.x - cos(angle - 0.5) * long, y: tip.y - sin(angle - 0.5) * long))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x - cos(angle + 0.5) * long, y: tip.y - sin(angle + 0.5) * long))
        return path
    }

    // MARK: Words

    private static func words(_ text: String) -> (NSAttributedString, CGSize) {
        let words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white])
        let size = words.boundingRect(with: CGSize(width: 280, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return (words, CGSize(width: size.width.rounded(.up) + 2, height: size.height.rounded(.up)))
    }

    private static func chip(_ text: String, at point: CGPoint, in size: CGSize) -> CALayer {
        let (words, room) = words(text), whole = CGSize(width: room.width + 20, height: room.height + 12)
        return chip(words, room, CGRect(x: max(8, min(point.x, size.width - whole.width - 8)), y: max(32, min(point.y, size.height - whole.height - 8)), width: whole.width, height: whole.height))
    }

    /// Beside something, on the side where there is room, and never on it.
    private static func chip(_ text: String, beside area: CGRect, in size: CGSize) -> CALayer {
        let (words, room) = words(text), whole = CGSize(width: room.width + 20, height: room.height + 12)
        let below = area.maxY + 14 + whole.height < size.height
        let place = CGRect(x: max(8, min(area.minX + 14, size.width - whole.width - 8)), y: below ? area.maxY + 12 : max(32, area.minY - whole.height - 12), width: whole.width, height: whole.height)
        return chip(words, room, place)
    }

    private static func chip(_ words: NSAttributedString, _ room: CGSize, _ place: CGRect) -> CALayer {
        let chip = CALayer(), text = CATextLayer()
        chip.frame = place
        chip.cornerRadius = min(12, place.height / 2)
        chip.cornerCurve = .continuous
        chip.backgroundColor = NSColor(srgbRed: 0.24, green: 0.15, blue: 0.43, alpha: 0.9).cgColor
        chip.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        chip.borderWidth = 1
        text.string = words
        text.isWrapped = true
        text.frame = CGRect(x: 10, y: 6, width: room.width, height: room.height)
        chip.addSublayer(text)
        return chip
    }
}

private extension NSColor {
    var luminance: Double { 0.2126 * redComponent + 0.7152 * greenComponent + 0.0722 * blueComponent }
}
