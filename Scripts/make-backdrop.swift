// Draws what is behind the icons in the disk image, for normal and for Retina screens.
// Usage: swift Scripts/make-backdrop.swift <output.tiff>
import AppKit

// The same numbers are in Scripts/release.sh, which puts the icons there.
let window = CGSize(width: 660, height: 420)
/// Title bars differ in height, and people pull at windows. Without the rest they would see white.
let size = CGSize(width: 960, height: 620)
let app = CGPoint(x: 165, y: 226), folder = CGPoint(x: 495, y: 226)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
}

func glow(_ context: CGContext, at center: CGPoint, radius: CGFloat, _ hex: UInt32, _ alpha: CGFloat) {
    context.drawRadialGradient(gradient([(color(hex, alpha), 0), (color(hex, alpha * 0.35), 0.45), (color(hex, 0), 1)]),
                               startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func write(_ text: String, _ font: NSFont, _ alpha: CGFloat, y: CGFloat, spacing: CGFloat = 0) {
    let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: alpha), .kern: spacing])
    words.draw(at: CGPoint(x: (window.width - words.size().width) / 2, y: y))
}

/// Like the one in the app icon: two wings that meet in a fold. Its nose is at 0,0 and points to the right.
func plane(_ context: CGContext, at nose: CGPoint, angle: CGFloat, scale: CGFloat) {
    context.saveGState()
    context.translateBy(x: nose.x, y: nose.y)
    context.rotate(by: angle)
    context.scaleBy(x: scale, y: scale)
    func shape(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }
    let upper = shape([.zero, CGPoint(x: -58, y: -17), CGPoint(x: -44, y: 3)]), lower = shape([.zero, CGPoint(x: -44, y: 3), CGPoint(x: -47, y: 24)])
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -7 * scale), blur: 16 * scale, color: color(0x08062A, 0.55))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.setFillColor(color(0xFFFDF4)); context.addPath(upper); context.fillPath()
    context.setFillColor(color(0xB9AFE6)); context.addPath(lower); context.fillPath()
    context.endTransparencyLayer()
    context.restoreGState()
    context.restoreGState()
}

func draw(_ context: CGContext) {
    // Finder writes the names in black, also in dark mode. Older versions may use white. Both can be read on the tone at that height.
    context.drawLinearGradient(gradient([(color(0x0B0828), 0), (color(0x1D1960), 0.34), (color(0x4644A8), 0.56), (color(0x7D81D6), 0.735), (color(0x8C95E8), 0.88), (color(0xA5B0FA), 1)]),
                               start: .zero, end: CGPoint(x: 0, y: window.height), options: .drawsAfterEndLocation)
    glow(context, at: CGPoint(x: 505, y: 120), radius: 260, 0x9B7BFF, 0.42)
    glow(context, at: CGPoint(x: 120, y: 330), radius: 240, 0x6E7BFF, 0.22)

    // Always the same stars.
    var seed: UInt64 = 20261229
    func random(_ range: ClosedRange<CGFloat>) -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return range.lowerBound + CGFloat(seed >> 33) / CGFloat(1 << 31) * (range.upperBound - range.lowerBound)
    }
    for _ in 0..<170 {
        let y = pow(random(0...1), 1.5) * 250, radius = random(0.35...1.15)
        let place = CGPoint(x: random(6...954), y: y + 6), light = random(0.25...0.95) * (1 - y / 290)
        // None between the letters.
        if CGRect(x: 142, y: 42, width: 376, height: 68).contains(place) { continue }
        context.setFillColor(color(0xE6E9FF, light))
        context.fillEllipse(in: CGRect(x: place.x - radius, y: place.y - radius, width: radius * 2, height: radius * 2))
    }
    for (x, y, r, hex) in [(82.0, 74.0, 6.5, 0x9FF5DC), (586, 58, 5, 0xFFFFFF), (330, 24, 3.6, 0xD9CCFF)] as [(CGFloat, CGFloat, CGFloat, UInt32)] {
        let star = CGMutablePath()
        star.move(to: CGPoint(x: x, y: y - r))
        for (dx, dy) in [(r, 0), (0, r), (-r, 0), (0, -r)] as [(CGFloat, CGFloat)] { star.addQuadCurve(to: CGPoint(x: x + dx, y: y + dy), control: CGPoint(x: x + dx * 0.12, y: y + dy * 0.12)) }
        context.setFillColor(color(hex, 0.95)); context.addPath(star); context.fillPath()
    }

    // Clouds seen from above.
    for (top, swing, shift, hex, alpha) in [(362, 9, 0.4, 0xBFC8FF, 0.30), (380, 8, 2.3, 0xD5DBFF, 0.38), (399, 6, 4.1, 0xF2F3FF, 0.50)] as [(CGFloat, CGFloat, CGFloat, UInt32, CGFloat)] {
        let cloud = CGMutablePath()
        cloud.move(to: CGPoint(x: 0, y: size.height))
        for x in stride(from: 0, through: size.width, by: 2) {
            cloud.addLine(to: CGPoint(x: x, y: top + swing * sin(x / 71 + shift) + swing * 0.6 * sin(x / 33 + shift * 2.1)))
        }
        cloud.addLine(to: CGPoint(x: size.width, y: size.height))
        cloud.closeSubpath()
        context.saveGState()
        context.addPath(cloud); context.clip()
        context.drawLinearGradient(gradient([(color(hex, alpha), 0), (color(hex, alpha * 0.25), 1)]), start: CGPoint(x: 0, y: top - swing * 1.6), end: CGPoint(x: 0, y: window.height), options: .drawsAfterEndLocation)
        context.restoreGState()
    }

    // Where it takes off and where it lands.
    glow(context, at: app, radius: 118, 0xFFFFFF, 0.17)
    glow(context, at: folder, radius: 118, 0xFFFFFF, 0.17)

    // One loop on the way, because it can.
    let route = CGMutablePath()
    route.move(to: CGPoint(x: 243, y: 247))
    route.addCurve(to: CGPoint(x: 341, y: 193), control1: CGPoint(x: 287, y: 254), control2: CGPoint(x: 333, y: 234))
    route.addCurve(to: CGPoint(x: 306, y: 190), control1: CGPoint(x: 347, y: 158), control2: CGPoint(x: 305, y: 158))
    route.addCurve(to: CGPoint(x: 372, y: 219), control1: CGPoint(x: 307, y: 219), control2: CGPoint(x: 342, y: 226))
    context.setStrokeColor(color(0xE4E7FF, 0.85)); context.setLineWidth(2.4); context.setLineCap(.round); context.setLineDash(phase: 0, lengths: [0.1, 7.4])
    context.addPath(route); context.strokePath()
    plane(context, at: CGPoint(x: 419, y: 203), angle: -0.27, scale: 0.80)

    write("One last thing by hand", .systemFont(ofSize: 29, weight: .bold), 1, y: 46, spacing: -0.4)
    write("Drag Volaire into Applications. From then on, just say it.", .systemFont(ofSize: 13.5, weight: .medium), 0.82, y: 87)
}

func render(_ scale: CGFloat) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    // Its size in points tells Finder which of the two is for which screen.
    bitmap.size = size
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    // From the top down, as Finder counts.
    context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    draw(context)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-backdrop.swift <output.tiff>\n".utf8))
    exit(64)
}
let tiff = NSBitmapImageRep.representationOfImageReps(in: [render(1), render(2)], using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!
try tiff.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
