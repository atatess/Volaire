import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One complete picture of one display, at the display's own resolution.
/// The buffer is never written after ScreenCaptureKit delivers it.
public final class Frame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let width: Int
    let height: Int
    /// Host time at which the display showed this picture.
    let shown: TimeInterval
    /// Counts pictures that differ from the one before by more than a blinking caret.
    let number: Int
    /// The rows of the menu bar, whose clock changes on its own.
    let quietRows: Int

    init?(buffer: CVPixelBuffer, shown: TimeInterval, number: Int, quietRows: Int) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        self.buffer = buffer
        self.shown = shown
        self.number = number
        self.quietRows = quietRows
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, CVPixelBufferGetBytesPerRow(buffer) >= width * 4 else { return nil }
    }

    private func read<T>(_ body: (UnsafeRawPointer, Int) -> T?) -> T? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return body(UnsafeRawPointer(base), CVPixelBufferGetBytesPerRow(buffer))
    }

    /// Counts the edges of letters, lines and pictures in squares of 16 points. A look at some of the pixels is enough.
    func detail(scale: Double) -> Detail {
        let side = max(4, Int((Detail.side * scale).rounded())), columns = (width + side - 1) / side, rows = (height + side - 1) / side
        let step = max(2, Int(2 * scale))
        let values = read { base, stride -> [Float]? in
            var values = [Float](repeating: 0, count: columns * rows)
            for y in Swift.stride(from: 0, to: height - step, by: step) {
                let line = (base + y * stride).assumingMemoryBound(to: UInt8.self), below = (base + (y + step) * stride).assumingMemoryBound(to: UInt8.self)
                let row = y / side * columns
                for x in Swift.stride(from: 0, to: width - step, by: step) {
                    // Green carries most of the brightness.
                    let here = Int(line[x * 4 + 1])
                    if abs(here - Int(line[(x + step) * 4 + 1])) > 20 || abs(here - Int(below[x * 4 + 1])) > 20 { values[row + x / side] += 1 }
                }
            }
            return values
        } ?? [Float](repeating: 0, count: columns * rows)
        let all = Float((side / step) * (side / step))
        return Detail(columns: columns, rows: rows, values.map { min(1, $0 / all) })
    }

    /// How bright a part of the picture is, in pixels: 0 is black, 1 is white. Nil outside the picture.
    func brightness(in area: CGRect) -> Double? {
        let part = area.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !part.isNull, part.width >= 1, part.height >= 1 else { return nil }
        let step = max(1, Int(min(part.width, part.height) / 24))
        return read { base, stride in
            var sum = 0, count = 0
            for y in Swift.stride(from: Int(part.minY), to: Int(part.maxY), by: step) {
                let line = (base + y * stride).assumingMemoryBound(to: UInt8.self)
                for x in Swift.stride(from: Int(part.minX), to: Int(part.maxX), by: step) {
                    sum += Int(line[x * 4]) * 7 + Int(line[x * 4 + 1]) * 72 + Int(line[x * 4 + 2]) * 21
                    count += 1
                }
            }
            return Double(sum) / Double(count) / 25_500
        }
    }

    /// The brightness of 32 by 32 pixels, spread over an area.
    func sample(in area: CGRect) -> [UInt8]? {
        let area = area.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !area.isNull, area.width >= 32, area.height >= 32 else { return nil }
        return read { base, stride in
            (0..<32).flatMap { row in
                let line = (base + Int(area.minY + (Double(row) + 0.5) * area.height / 32) * stride).assumingMemoryBound(to: UInt8.self)
                return (0..<32).map { line[Int(area.minX + (Double($0) + 0.5) * area.width / 32) * 4 + 1] }
            }
        }
    }

    /// Where two pictures differ, in squares of 64 pixels.
    struct Change: Equatable {
        struct Tile: Equatable {
            var pixels = 0
            var left = Int.max, right = -1, top = Int.max, bottom = -1

            mutating func add(_ other: Tile) {
                pixels += other.pixels
                left = min(left, other.left); right = max(right, other.right)
                top = min(top, other.top); bottom = max(bottom, other.bottom)
            }
        }
        static let side = 64
        var tiles: [Int: Tile] = [:]
        /// The pictures have different sizes or could not be read.
        var everything = false

        var pixels: Int { tiles.values.reduce(0) { $0 + $1.pixels } }

        /// A blinking caret or a few stray pixels are not news, and neither is a square in `ambient`.
        func matters(scale: Double, besides ambient: Set<Int> = []) -> Bool {
            if everything { return true }
            var sum = Tile()
            for (place, tile) in tiles where !ambient.contains(place) { sum.add(tile) }
            guard sum.pixels > 0 else { return false }
            if Double(sum.right - sum.left + 1) <= 3 * scale, Double(sum.bottom - sum.top + 1) <= 60 * scale { return false }
            return Double(sum.pixels) >= 24 * scale * scale
        }

        /// The places that changed, each with some of what is around it, in pixels.
        /// Nil when they are too many or too large to be worth sending apart from the rest of the picture.
        func parts(of size: CGSize) -> [CGRect]? {
            guard !everything else { return nil }
            var parts: [CGRect] = []
            for tile in tiles.values {
                var part = CGRect(x: tile.left, y: tile.top, width: tile.right - tile.left + 1, height: tile.bottom - tile.top + 1).insetBy(dx: -48, dy: -48)
                while let near = parts.firstIndex(where: part.intersects) { part = part.union(parts.remove(at: near)) }
                parts.append(part)
            }
            parts = parts.map { $0.intersection(CGRect(origin: .zero, size: size)) }
            guard parts.count <= 4, parts.reduce(0, { $0 + $1.width * $1.height }) <= 0.12 * size.width * size.height else { return nil }
            return parts.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
        }
    }

    /// Squares in a row.
    var columns: Int { (width + Change.side - 1) / Change.side }

    /// Finds the pixels that differ below the menu bar.
    func change(from old: Frame) -> Change {
        guard old.width == width, old.height == height else { return Change(everything: true) }
        if old.buffer === buffer { return Change() }
        let side = Change.side, columns = columns
        return read { new, newStride in
            old.read { past, pastStride in
                var change = Change()
                var row = [Change.Tile](repeating: Change.Tile(), count: columns)
                var used = false
                for y in quietRows..<height {
                    let a = new + y * newStride, b = past + y * pastStride
                    if memcmp(a, b, width * 4) != 0 {
                        let p = a.assumingMemoryBound(to: UInt32.self), q = b.assumingMemoryBound(to: UInt32.self)
                        for column in 0..<columns {
                            let start = column * side, end = min(width, start + side)
                            if memcmp(p + start, q + start, (end - start) * 4) == 0 { continue }
                            var tile = row[column]
                            for x in start..<end where p[x] != q[x] {
                                tile.pixels += 1
                                if x < tile.left { tile.left = x }
                                if x > tile.right { tile.right = x }
                            }
                            tile.top = min(tile.top, y); tile.bottom = y
                            row[column] = tile
                            used = true
                        }
                    }
                    if used, (y + 1) % side == 0 || y == height - 1 {
                        for column in 0..<columns where row[column].pixels > 0 {
                            change.tiles[(y / side) * columns + column] = row[column]
                            row[column] = Change.Tile()
                        }
                        used = false
                    }
                }
                return change
            }
        } ?? Change(everything: true)
    }

    /// Whether nothing worth a look differs from `old` inside `area`, in pixels of the picture.
    func rests(since old: Frame, in area: CGRect, scale: Double) -> Bool {
        var change = change(from: old)
        change.tiles = change.tiles.filter { _, tile in
            area.intersects(CGRect(x: tile.left, y: tile.top, width: tile.right - tile.left + 1, height: tile.bottom - tile.top + 1))
        }
        return !change.matters(scale: scale)
    }

    /// Whether the area around a point still looks as it did in `old`.
    func matches(_ old: Frame, around point: CGPoint, radius: Double) -> Bool {
        let area = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        // A hover highlight or a caret changes a little. A new control changes a lot.
        return differing(from: old, in: area).map { Double($0.pixels) < 0.12 * $0.size } ?? false
    }

    /// Whether `area` still shows the same words and icons as in `old`. A faint change, such as a see-through background, is none.
    func shows(sameAs old: Frame, in area: CGRect, scale: Double) -> Bool {
        differing(from: old, in: area).map { Double($0.pixels) < 40 * scale * scale } ?? false
    }

    /// How many pixels of `area` clearly differ. Nil when there is nothing to compare.
    private func differing(from old: Frame, in area: CGRect) -> (pixels: Int, size: Double)? {
        guard old.width == width, old.height == height else { return nil }
        let area = area.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        if old.buffer === buffer { return (0, 1) }
        guard !area.isEmpty else { return nil }
        return read { new, newStride in
            old.read { past, pastStride in
                var different = 0
                let x0 = Int(area.minX), x1 = min(Int(area.maxX), width)
                for y in Int(area.minY)..<min(Int(area.maxY), height) {
                    let a = (new + y * newStride + x0 * 4).assumingMemoryBound(to: UInt8.self)
                    let b = (past + y * pastStride + x0 * 4).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<(x1 - x0) {
                        let i = x * 4
                        let gap = abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2]))
                        if gap > 96 { different += 1 }
                    }
                }
                return (different, area.width * area.height)
            }
        } ?? nil
    }

    /// A JPEG of `area` (all of the picture when nil), scaled to `size`.
    func jpeg(of area: CGRect? = nil, size: CGSize, quality: Double = 0.72) -> Data? {
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        let crop = (area ?? whole).integral.intersection(whole)
        guard crop.width >= 1, crop.height >= 1 else { return nil }
        let outWidth = max(1, Int(size.width)), outHeight = max(1, Int(size.height))
        return read { base, stride in
            var source = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: base + Int(crop.minY) * stride + Int(crop.minX) * 4),
                height: vImagePixelCount(crop.height), width: vImagePixelCount(crop.width), rowBytes: stride)
            let bytes = outWidth * 4
            guard let memory = malloc(bytes * outHeight) else { return nil }
            var target = vImage_Buffer(data: memory, height: vImagePixelCount(outHeight),
                                       width: vImagePixelCount(outWidth), rowBytes: bytes)
            guard vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                free(memory)
                return nil
            }
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let provider = CGDataProvider(dataInfo: nil, data: memory, size: bytes * outHeight,
                                                releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) })
            else { free(memory); return nil }
            guard let image = CGImage(width: outWidth, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: bytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                      shouldInterpolate: false, intent: .defaultIntent) else { return nil }
            let data = NSMutableData()
            guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            return CGImageDestinationFinalize(file) ? data as Data : nil
        }
    }
}

/// Counts what is worth another look.
struct Watch {
    /// Every visible change.
    private(set) var changes = 0
    /// The same without places that move all the time, such as a playing video.
    private(set) var news = 0
    /// Host time of the last news.
    private(set) var newsShown: TimeInterval = 0
    /// Host time of the last news in a large part of the screen, as when a window or a sheet opens.
    private(set) var stirred: TimeInterval = 0
    /// Host time of the last news in each square, and of the last one that was everywhere.
    private var places: [Int: TimeInterval] = [:]
    private var everywhere: TimeInterval = 0
    private var ambience = Ambience()

    /// The first picture has nothing to be compared with. True for news.
    mutating func note(_ change: Frame.Change?, columns: Int, scale: Double, at time: TimeInterval) -> Bool {
        var isNews = true
        if let change {
            guard change.matters(scale: scale) else { return false }
            let busy = ambience.busy(in: change, columns: columns, at: time)
            isNews = change.matters(scale: scale, besides: busy)
            if isNews, change.everything || Double(change.tiles.count { !busy.contains($0.key) }) >= 40 * scale * scale { stirred = time }
            if isNews {
                if change.everything { everywhere = time }
                for place in change.tiles.keys where !busy.contains(place) { places[place] = time }
            }
        }
        changes += 1
        if isNews { news += 1; newsShown = time }
        return isNews
    }

    /// Host time of the last news in the part of the picture that `area` covers, in its pixels.
    func newest(in area: CGRect, columns: Int) -> TimeInterval {
        let side = Double(Frame.Change.side)
        return places.reduce(everywhere) { newest, place in
            let square = CGRect(x: Double(place.key % columns) * side, y: Double(place.key / columns) * side, width: side, height: side)
            return place.value > newest && square.intersects(area) ? place.value : newest
        }
    }

    /// A video that ended or a spinner that stopped is news too, although nothing changes at that moment.
    mutating func rest(at time: TimeInterval) {
        let ended = ambience.rested(at: time)
        guard !ended.isEmpty else { return }
        for place in ended { places[place] = time }
        news += 1
        newsShown = time
    }

    /// Volaire is about to do something, and what that shows is always worth seeing once.
    mutating func expect() { ambience.forgetLoops() }
}

/// Learns which squares keep changing on their own, such as a playing video, a spinner or a shimmering
/// placeholder, so that a real event elsewhere stands out from them.
struct Ambience {
    private struct Streak {
        var since: TimeInterval, last: TimeInterval, count = 0
        /// The rows that changed.
        var top: Int, bottom: Int
        /// It began where a loop was expected.
        var expected = false
        /// How often the movement has come back.
        var turns = 0

        /// Several changes in a row, not one event.
        var isRun: Bool { count >= 4 }
        var length: TimeInterval { last - since }
    }
    private var streaks: [Int: Streak] = [:]
    /// The last run in each square before the current one.
    private var earlier: [Int: Streak] = [:]
    /// How long movement that passes from square to square has gone on, by its start.
    private var reach: [TimeInterval: TimeInterval] = [:]
    /// A square that changed again and again for this long is no longer news.
    static let learning = 0.6
    static let gap = 0.35
    /// A run that comes back in the same rows within this time is a loop.
    static let loop = 4.0
    /// Movement this long was something of its own, so its end is an event.
    static let show = 1.5

    /// Squares that were already busy before this change. `columns` is the number of squares in a row.
    mutating func busy(in change: Frame.Change, columns: Int, at time: TimeInterval) -> Set<Int> {
        var busy: Set<Int> = [], next = streaks
        for (place, tile) in change.tiles {
            func going(_ streak: Streak?) -> Streak? { streak.flatMap { time - $0.last <= Self.gap ? $0 : nil } }
            // Movement that drifts sideways or down goes on in the square beside it.
            let column = place % columns
            let beside = [column > 0 ? place - 1 : nil, column < columns - 1 ? place + 1 : nil, place - columns, place + columns]
                .compactMap { $0.flatMap { going(streaks[$0]) } }.min { $0.since < $1.since }
            var streak = Streak(since: time, last: time, top: tile.top, bottom: tile.bottom)
            if let own = streaks[place] {
                // A page that opens moves for a moment as well. Only longer movement is taken for a loop.
                if time - own.last <= Self.gap { streak = own } else if own.isRun, own.expected || (reach[own.since] ?? 0) - own.since >= Self.learning { earlier[place] = own }
            }
            if let beside, beside.since < streak.since {
                streak.since = beside.since
                streak.count = max(streak.count, beside.count)
            }
            let known = earlier[place].map { time - $0.last < Self.loop && tile.top >= $0.top - 4 && tile.bottom <= $0.bottom + 4 } == true
            if known, streak.count == 0 { (streak.expected, streak.turns) = (true, (earlier[place]?.turns ?? 0) + 1) }
            if known || (streak.isRun && streak.length >= Self.learning) { busy.insert(place) }
            streak.last = time
            streak.count += 1
            streak.top = min(streak.top, tile.top)
            streak.bottom = max(streak.bottom, tile.bottom)
            next[place] = streak
            reach[streak.since] = time
        }
        streaks = next
        if reach.count > 200 { reach = reach.filter { time - $0.value < 60 } }
        return busy
    }

    /// Where movement has come to an end since the last call: a long one, or a single change where a loop was expected.
    mutating func rested(at time: TimeInterval) -> Set<Int> {
        var ended: Set<Int> = []
        for (place, streak) in streaks {
            let quiet = time - streak.last
            if streak.expected, !streak.isRun, quiet > 0.5 { earlier[place] = nil } else if streak.isRun, streak.length >= Self.show, quiet > 1 {
                earlier[place] = streak
            } else { continue }
            streaks[place] = nil
            ended.insert(place)
        }
        return ended
    }

    /// Keeps only movement that has come back by itself, such as a shimmer. The first turn of anything else may have been an effect.
    mutating func forgetLoops() {
        earlier = earlier.filter { $0.value.turns > 0 }
        streaks = streaks.filter { $0.value.length >= Self.learning }
    }
}

/// How one display maps to the picture the model sees.
public struct Lens: Equatable, Sendable {
    /// Counted from 1.
    public var display: Int
    /// The display in global, top-left points.
    public var bounds: CGRect
    /// The picture sent to the model, in pixels.
    public var picture: CGSize

    public init(display: Int, bounds: CGRect, picture: CGSize) {
        self.display = display
        self.bounds = bounds
        self.picture = picture
    }

    /// Fits a display into `patches` 32-pixel squares, the unit the model is charged in.
    static func picture(for pixels: CGSize, patches: Double) -> CGSize {
        let scale = min(1, (patches * 1024 / (pixels.width * pixels.height)).squareRoot())
        // Whole squares waste nothing at the right edge.
        let width = scale < 1 ? max(32, (pixels.width * scale / 32).rounded(.down) * 32) : pixels.width
        return CGSize(width: width, height: max(1, (pixels.height * width / pixels.width).rounded()))
    }

    /// Where a rectangle of the screen is in the picture.
    func area(_ screen: CGRect) -> CGRect {
        let part = screen.intersection(bounds), across = picture.width / bounds.width, down = picture.height / bounds.height
        return CGRect(x: (part.minX - bounds.minX) * across, y: (part.minY - bounds.minY) * down, width: part.width * across, height: part.height * down)
    }

    /// Where a point of the screen is in the picture.
    func spot(_ point: CGPoint) -> Spot {
        Spot((point.x - bounds.minX) * picture.width / bounds.width, (point.y - bounds.minY) * picture.height / bounds.height, display: display)
    }

    /// Nil when the spot is outside the picture.
    public func point(_ spot: Spot) -> CGPoint? {
        guard spot.display == display, spot.x >= 0, spot.y >= 0, spot.x <= picture.width, spot.y <= picture.height else { return nil }
        let x = bounds.minX + spot.x / picture.width * bounds.width
        let y = bounds.minY + spot.y / picture.height * bounds.height
        return CGPoint(x: min(x, bounds.maxX - 1), y: min(y, bounds.maxY - 1))
    }
}

/// What every display showed at one moment.
public struct Scene: Sendable {
    public struct Shot: Sendable {
        public let lens: Lens
        let frame: Frame
    }
    public let shots: [Shot]

    public func lens(_ display: Int) -> Lens? { shots.first { $0.lens.display == display }?.lens }
    func shot(_ display: Int) -> Shot? { shots.first { $0.lens.display == display } }

    /// What has changed since an earlier scene, by display. Nil when that is a lot.
    func parts(since old: Scene) -> [(shot: Shot, area: CGRect)]? {
        guard old.shots.count == shots.count else { return nil }
        var all: [(shot: Shot, area: CGRect)] = []
        for shot in shots {
            guard let before = old.shot(shot.lens.display), before.lens == shot.lens else { return nil }
            let size = CGSize(width: shot.frame.width, height: shot.frame.height), change = shot.frame.change(from: before.frame)
            guard change.matters(scale: size.width / shot.lens.bounds.width) else { continue }
            guard let parts = change.parts(of: size) else { return nil }
            all += parts.map { (shot, $0) }
        }
        return all
    }
}
