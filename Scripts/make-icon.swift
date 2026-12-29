// Renders the Volaire app icon into an .iconset directory. The round one is for the disk image.
// Usage: swift Scripts/make-icon.swift <output.iconset> [--round]
import AppKit

/// All geometry is authored on a 1024-point canvas with a bottom-left origin.
let canvas: CGFloat = 1024
let arguments = CommandLine.arguments
let round = arguments.last == "--round"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

/// Continuous-corner rounded square, matching the Mac icon grid's soft shoulders.
func squircle(_ r: NSRect, radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    // Distances along each edge, as multiples of the corner radius.
    let a: CGFloat = 1.528665, b: CGFloat = 1.088493, c: CGFloat = 0.868407
    let d: CGFloat = 0.631494, e: CGFloat = 0.372824, f: CGFloat = 0.169060
    let g: CGFloat = 0.074911
    let corners: [(NSPoint, CGVector, CGVector)] = [
        (point(r.maxX, r.maxY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1)),
        (point(r.maxX, r.minY), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0)),
        (point(r.minX, r.minY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1)),
        (point(r.minX, r.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0)),
    ]
    for (index, (corner, back, forward)) in corners.enumerated() {
        // u runs back along the incoming edge, v forward along the outgoing one.
        func p(_ u: CGFloat, _ v: CGFloat) -> NSPoint {
            point(corner.x + (back.dx * u + forward.dx * v) * radius,
                  corner.y + (back.dy * u + forward.dy * v) * radius)
        }
        if index == 0 { path.move(to: p(a, 0)) } else { path.line(to: p(a, 0)) }
        path.curve(to: p(d, g), controlPoint1: p(b, 0), controlPoint2: p(c, 0))
        path.curve(to: p(g, d), controlPoint1: p(e, f), controlPoint2: p(f, e))
        path.curve(to: p(0, a), controlPoint1: p(0, c), controlPoint2: p(0, b))
    }
    path.close()
    return path
}

func gradient(_ stops: [(NSColor, CGFloat)]) -> NSGradient {
    var locations = stops.map { $0.1 }
    return NSGradient(colors: stops.map { $0.0 }, atLocations: &locations, colorSpace: .sRGB)!
}

func withState(_ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

/// Shadow metrics ignore the transform, so they are scaled to pixels by hand.
func setShadow(_ c: NSColor, blur: CGFloat, dy: CGFloat, scale: CGFloat) {
    let shadow = NSShadow()
    shadow.shadowColor = c
    shadow.shadowBlurRadius = blur * scale
    shadow.shadowOffset = NSSize(width: 0, height: dy * scale)
    shadow.set()
}

func draw(scale: CGFloat) {
    let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tile = round ? NSBezierPath(ovalIn: tileRect) : squircle(tileRect, radius: 185)

    withState {
        setShadow(color(0x05041A, 0.38), blur: 28, dy: -12, scale: scale)
        color(0x171344).setFill()
        tile.fill()
    }

    withState {
        tile.addClip()
        // Night indigo at the top, lifting to periwinkle at the horizon.
        gradient([(color(0x8E9CF4), 0), (color(0x5458BE), 0.34),
                  (color(0x29246C), 0.68), (color(0x110E35), 1)])
            .draw(in: tileRect, angle: 90)
        gradient([(color(0xC3CCFF, 0.34), 0), (color(0xC3CCFF, 0), 1)])
            .draw(fromCenter: point(380, 150), radius: 0,
                  toCenter: point(380, 150), radius: 520, options: [])

        // The flight mark: two wing planes meeting on a single crease.
        let nose = point(790, 752)
        let leftTip = point(218, 564)
        let heart = point(468, 462)
        let tail = point(578, 232)

        let upper = NSBezierPath()
        upper.move(to: nose)
        upper.curve(to: leftTip, controlPoint1: point(616, 718), controlPoint2: point(418, 646))
        upper.curve(to: heart, controlPoint1: point(316, 536), controlPoint2: point(402, 506))
        upper.close()

        let lower = NSBezierPath()
        lower.move(to: nose)
        lower.line(to: heart)
        lower.curve(to: tail, controlPoint1: point(516, 396), controlPoint2: point(552, 318))
        lower.curve(to: nose, controlPoint1: point(636, 394), controlPoint2: point(718, 602))
        lower.close()

        let silhouette = NSBezierPath()
        silhouette.append(upper)
        silhouette.append(lower)
        withState {
            setShadow(color(0x08062A, 0.45), blur: 46, dy: -26, scale: scale)
            color(0xD9D2E8).setFill()
            silhouette.fill()
        }
        gradient([(color(0xF1E7D6), 0), (color(0xFFF9EC), 0.55), (color(0xFFFEF8), 1)])
            .draw(in: upper, angle: 58)
        gradient([(color(0xA9A8DC), 0), (color(0xD6CFE6), 0.55), (color(0xF3E9DF), 1)])
            .draw(in: lower, angle: 62)

        // A lit edge along the crease makes the fold read at small sizes.
        let crease = NSBezierPath()
        crease.move(to: nose)
        crease.line(to: heart)
        crease.lineWidth = 5
        crease.lineCapStyle = .round
        color(0xFFFFFF, 0.9).setStroke()
        withState {
            silhouette.addClip()
            crease.stroke()
        }

        // Mint sky accent: a small four-point glint ahead of the wing.
        let center = point(296, 762)
        let reach: CGFloat = 54
        let glint = NSBezierPath()
        glint.move(to: point(center.x, center.y + reach))
        for (dx, dy) in [(1.0, 0.0), (0.0, -1.0), (-1.0, 0.0), (0.0, 1.0)] as [(CGFloat, CGFloat)] {
            let end = point(center.x + dx * reach, center.y + dy * reach)
            let start = glint.currentPoint
            let pull: CGFloat = 0.82
            glint.curve(to: end,
                        controlPoint1: point(start.x + (center.x - start.x) * pull,
                                             start.y + (center.y - start.y) * pull),
                        controlPoint2: point(end.x + (center.x - end.x) * pull,
                                             end.y + (center.y - end.y) * pull))
        }
        glint.close()
        withState {
            setShadow(color(0x7CF5D0, 0.8), blur: 34, dy: 0, scale: scale)
            color(0x93F7D6).setFill()
            glint.fill()
        }
    }

    // Hairline rim light so the dark top edge separates from dark backgrounds.
    let edge: CGFloat = round ? 26 : 3
    let rim = round ? NSBezierPath(ovalIn: tileRect.insetBy(dx: edge / 2, dy: edge / 2)) : squircle(tileRect.insetBy(dx: 1.5, dy: 1.5), radius: 183.5)
    rim.lineWidth = edge
    (round ? color(0xF4F1FF, 0.92) : color(0xFFFFFF, 0.13)).setStroke()
    rim.stroke()
}

func render(pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .retagging(with: .sRGB),
        let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { throw CocoaError(.fileWriteUnknown) }

    let scale = CGFloat(pixels) / canvas
    withState {
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        draw(scale: scale)
    }
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

guard arguments.count == (round ? 3 : 2) else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset> [--round]\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(pixels: size).write(to: output.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(pixels: size * 2).write(to: output.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
