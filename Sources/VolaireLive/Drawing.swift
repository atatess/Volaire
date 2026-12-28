import CoreGraphics
import Foundation

/// Something Volaire draws over the screen. It changes nothing underneath and lets every click through.
public struct Drawing: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case circle, box, underline, arrow, line, curve, label
        /// Volaire's own pointer goes there and words stand beside it.
        case point
    }
    /// A colour by name or as #RRGGBB.
    public struct Tint: Equatable, Sendable {
        public var red, green, blue: Double

        init(_ hex: UInt32) { (red, green, blue) = (Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255) }

        public init?(_ word: String) {
            let names: [String: UInt32] = ["purple": 0x8B5CF6, "violet": 0x8B5CF6, "red": 0xEF4444, "orange": 0xF97316, "yellow": 0xFACC15, "green": 0x22C55E, "blue": 0x3B82F6,
                                           "cyan": 0x22D3EE, "pink": 0xEC4899, "brown": 0x92400E, "white": 0xFFFFFF, "black": 0x111111, "gray": 0x9CA3AF, "grey": 0x9CA3AF]
            if let hex = names[word] { self.init(hex); return }
            guard word.hasPrefix("#"), word.count == 7, let hex = UInt32(word.dropFirst(), radix: 16) else { return nil }
            self.init(hex)
        }
    }

    public var shape: Shape
    /// Places in the picture the model was shown.
    public var spots: [Spot]
    /// How large it is, for shapes that surround something.
    public var size: CGSize?
    public var text = ""
    public var tint: Tint?
    public var filled = false

    public init(_ shape: Shape, _ spots: [Spot], size: CGSize? = nil, text: String = "", tint: Tint? = nil, filled: Bool = false) {
        (self.shape, self.spots, self.size, self.text, self.tint, self.filled) = (shape, spots, size, text, tint, filled)
    }

    static let most = 40
}

/// A drawing with its places on the real screen, in global points from the top left.
public struct Sketch: Equatable, Sendable {
    public var shape: Drawing.Shape
    public var points: [CGPoint]
    /// What a circle, a box or a line under something belongs to.
    public var area: CGRect?
    public var text: String
    public var tint: Drawing.Tint?
    public var filled: Bool

    public init(_ shape: Drawing.Shape, points: [CGPoint] = [], area: CGRect? = nil, text: String = "", tint: Drawing.Tint? = nil, filled: Bool = false) {
        (self.shape, self.points, self.area, self.text, self.tint, self.filled) = (shape, points, area, text, tint, filled)
    }

    /// All of the screen it takes up.
    public var extent: CGRect {
        let all = points.reduce(area ?? .null) { $0.union(CGRect(origin: $1, size: .zero)) }
        return all.isNull ? .zero : all
    }
}
