import CoreGraphics
import Foundation

/// A place in the picture the model was shown, in that picture's pixels.
public struct Spot: Equatable, Sendable {
    /// Counted from 1. The main display is always 1.
    public var display: Int
    public var x: Double
    public var y: Double
    /// Written instead of a place. The Mac looks for the control with this name when the step runs.
    public var name: String?

    public init(_ x: Double, _ y: Double, display: Int = 1) {
        self.display = display
        self.x = x
        self.y = y
    }

    public init(named name: String) {
        self.init(0, 0)
        self.name = name
    }
}

public struct Chord: Equatable, Sendable {
    public enum Modifier: String, Sendable, CaseIterable { case command, option, control, shift }
    public var modifiers: Set<Modifier>
    /// A name such as `return`, or the character the key types.
    public var key: String

    public init(_ key: String, _ modifiers: Set<Modifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public var text: String {
        (Modifier.allCases.filter(modifiers.contains).map { $0 == .command ? "cmd" : $0 == .control ? "ctrl" : $0.rawValue }
            + [key]).joined(separator: "+")
    }

    static let named: Set<String> = [
        "return", "tab", "space", "delete", "forwarddelete", "escape", "up", "down", "left", "right",
        "home", "end", "pageup", "pagedown", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
    ]

    init?(parsing text: String) {
        var rest = text.lowercased().filter { !$0.isWhitespace }
        guard !rest.isEmpty else { return nil }
        // A final plus is the key itself, as in cmd++.
        var last: String?
        if rest == "+" || rest.hasSuffix("++") { last = "+"; rest.removeLast(rest == "+" ? 1 : 2) }
        var parts = rest.split(separator: "+").map(String.init)
        if last == nil { last = parts.popLast() }
        guard var key = last else { return nil }
        var modifiers: Set<Modifier> = []
        for part in parts {
            switch part {
            case "cmd", "command", "⌘", "meta", "super": modifiers.insert(.command)
            case "opt", "option", "alt", "⌥": modifiers.insert(.option)
            case "ctrl", "control", "⌃": modifiers.insert(.control)
            case "shift", "⇧": modifiers.insert(.shift)
            default: return nil
            }
        }
        let aliases = ["enter": "return", "esc": "escape", "backspace": "delete", "del": "delete", "spacebar": "space",
                       "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
                       "page_up": "pageup", "page_down": "pagedown", "pgup": "pageup", "pgdn": "pagedown"]
        key = aliases[key] ?? key
        guard Self.named.contains(key) || key.count == 1 else { return nil }
        self.init(key, modifiers)
    }
}

/// One line of a reply.
public enum Step: Equatable, Sendable {
    public enum Button: Sendable { case left, right }
    /// `with` holds the keys that are down meanwhile, such as Command to add to a selection.
    case click(Spot, button: Button, count: Int, target: String, with: Set<Chord.Modifier> = [])
    case hover(Spot)
    case drag(Spot, Spot)
    case scroll(Spot, dx: Double, dy: Double)
    case type(String)
    case press(Chord)
    case open(String)
    /// A command of the menu bar, from the menu's name to its own.
    case menu([String])
    /// Without a size it shows the front window.
    case look(Spot, width: Double, height: Double)
    /// The exact text of the front window, or only the parts around these words.
    case gather(String)
    case wait(Double)
    case draw(Drawing)
    /// Takes away everything that was drawn.
    case clear
    case note(String)
    case say(String)
    case ask(String)
    case done(String)

    /// Whether running it can change something outside Volaire.
    public var acts: Bool {
        switch self {
        case .click, .hover, .drag, .scroll, .type, .press, .open, .menu: true
        case .look, .gather, .wait, .draw, .clear, .note, .say, .ask, .done: false
        }
    }

    /// The same step with other places.
    func placed(at spots: [Spot]) -> Step {
        switch self {
        case let .click(_, button, count, target, held): .click(spots[0], button: button, count: count, target: target, with: held)
        case .hover: .hover(spots[0])
        case .drag: .drag(spots[0], spots[1])
        case let .scroll(_, dx, dy): .scroll(spots[0], dx: dx, dy: dy)
        default: self
        }
    }

    /// Line breaks and tabs inside typed text move to another control or send it, so each is a step of its own.
    var pieces: [Step] {
        guard case .type(let text) = self else { return [self] }
        var pieces: [Step] = [], run = ""
        for character in text {
            guard character.isNewline || character == "\t" else { run.append(character); continue }
            if !run.isEmpty { pieces.append(.type(run)); run = "" }
            pieces.append(.press(Chord(character == "\t" ? "tab" : "return")))
        }
        if !run.isEmpty { pieces.append(.type(run)) }
        return pieces
    }

    /// The keys that write these lines in an app that goes on with a list by itself, as Pages does. It adds the next bullet or number to
    /// every new line, so only the first one is typed, and one more Return on an empty line ends the list. Nil when there is nothing to change.
    static func continued(_ text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A list within a list needs more than this.
        guard !lines.contains(where: { $0.contains(#/^\s+([•*–◦-]|\d{1,3}[.)]) /#) }) else { return nil }
        // What stands before an item, up to its first letter, and what the app puts before the next one. A list starts with a bullet or with 1.
        func mark(_ line: String) -> (whole: Substring, sign: String, next: String)? {
            if let found = line.prefixMatch(of: #/([•*-]) +(?=\S)/#) { return (found.0, String(found.1), String(found.1)) }
            guard let found = line.prefixMatch(of: #/(\d{1,3})([.)]) +(?=\S)/#), let number = Int(found.1) else { return nil }
            return (found.0, "\(found.1)\(found.2)", "\(number + 1)\(found.2)")
        }
        var out: [String] = [], next: String?
        for line in lines {
            let mark = mark(line)
            if let mark, mark.sign == next {
                out.append(String(line.dropFirst(mark.whole.count)))
                next = mark.next
                continue
            }
            if next != nil { out.append("") }
            out.append(line)
            next = mark.flatMap { ["•", "*", "-", "1.", "1)"].contains($0.sign) ? $0.next : nil }
        }
        let keys = out.joined(separator: "\n")
        return keys == text ? nil : keys
    }

    public struct Unreadable: Error, Equatable { public let reason: String }

    /// A line and whether the model marked it as final, such as `final click 812,640 Send`.
    static func read(_ line: String) throws -> (step: Step, isFinal: Bool) {
        let text = bare(line)
        guard text.lowercased().hasPrefix("final"), let next = text.dropFirst(5).first, next == ":" || next.isWhitespace,
              let step = try? parse(String(text.dropFirst(6))) else { return (try parse(line), false) }
        return (step, true)
    }

    /// Without a bullet or quotes in front. Spaces at the end can be part of what should be typed.
    private static func bare(_ line: String) -> String {
        var text = String(line.drop(while: \.isWhitespace))
        for prefix in ["- ", "* ", "> "] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasPrefix("`"), text.hasSuffix("`"), text.count > 1 { text = String(text.dropFirst().dropLast()) }
        return text
    }

    public static func parse(_ line: String) throws -> Step {
        let text = bare(line)
        if let click = try click(text) { return click }
        let word = text.prefix { !$0.isWhitespace && $0 != ":" }
        let verb = word.lowercased()
        var rest = String(text.dropFirst(word.count))
        // Typed text keeps its own spacing after the single separator.
        if rest.first == ":" { rest.removeFirst() }
        if rest.first?.isWhitespace == true { rest.removeFirst() }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)

        func needed(_ value: String, _ name: String) throws -> String {
            guard !value.isEmpty else { throw Unreadable(reason: "\(name) needs text") }
            return value
        }
        switch verb {
        case "hover":
            var scan = Scan(trimmed)
            guard let spot = scan.place() else { throw Unreadable(reason: "hover needs X,Y") }
            return .hover(spot)
        case "drag":
            var scan = Scan(trimmed)
            guard let from = scan.place() else { throw Unreadable(reason: "drag needs X1,Y1 X2,Y2") }
            scan.skip("to")
            guard let to = scan.place() else { throw Unreadable(reason: "drag needs X1,Y1 X2,Y2") }
            return .drag(from, to)
        case "scroll":
            var scan = Scan(trimmed)
            guard let spot = scan.place() else { throw Unreadable(reason: "scroll needs X,Y DIRECTION AMOUNT") }
            let parts = scan.remainder.lowercased().split(separator: " ")
            guard let way = parts.first else { throw Unreadable(reason: "scroll needs up, down, left or right") }
            let amount = parts.count > 1 ? Double(parts[1]) ?? 400 : 400
            guard amount.isFinite, amount > 0 else { throw Unreadable(reason: "scroll needs a positive amount") }
            let pixels = min(amount, 20_000)
            switch way {
            case "down": return .scroll(spot, dx: 0, dy: -pixels)
            case "up": return .scroll(spot, dx: 0, dy: pixels)
            case "right": return .scroll(spot, dx: -pixels, dy: 0)
            case "left": return .scroll(spot, dx: pixels, dy: 0)
            default: throw Unreadable(reason: "scroll needs up, down, left or right")
            }
        case "type":
            return .type(unescape(try needed(rest, "type")))
        case "press":
            guard let chord = Chord(parsing: trimmed) else { throw Unreadable(reason: "press needs one key, such as cmd+l") }
            return .press(chord)
        case "open":
            return .open(try needed(trimmed, "open"))
        case "menu":
            let path = trimmed.split { ">›→▸".contains($0) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”")) }
            guard path.count > 1, path.count < 6, !path.contains("") else { throw Unreadable(reason: "menu needs the whole path, such as menu File > Print…") }
            guard !["apple", "\u{F8FF}"].contains(path[0].lowercased()) else { throw Unreadable(reason: "menu reaches only the menus of the app in front, not the Apple menu") }
            return .menu(path)
        case "look":
            if trimmed.isEmpty || trimmed.lowercased().hasPrefix("window") || trimmed.lowercased().hasPrefix("front") { return .look(Spot(0, 0), width: 0, height: 0) }
            var scan = Scan(trimmed)
            guard let spot = scan.spot(), let size = scan.spot(), size.x > 0, size.y > 0 else {
                throw Unreadable(reason: "look needs X,Y WIDTH,HEIGHT, or nothing for the front window")
            }
            return .look(spot, width: size.x, height: size.y)
        case "read":
            // "read window" and the like mean all of it.
            let all = ["window", "page", "front window", "the page", "all", "text", "document"]
            let words = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
            return .gather(all.contains(words.lowercased()) ? "" : words)
        case "wait":
            let seconds = trimmed.split(separator: " ").first.flatMap { Double($0.filter { $0.isNumber || $0 == "." }) } ?? 5
            return .wait(min(max(seconds, 0.2), 60))
        case "clear", "erase":
            // It must not look as if something in an app had been emptied.
            guard ["", "all", "everything", "drawing", "drawings", "the drawing", "the drawings"].contains(trimmed.lowercased()) else {
                throw Unreadable(reason: "clear takes away your own drawings and nothing else. To empty a field: click it, press cmd+a, press delete")
            }
            return .clear
        case let name where Drawing.Shape(rawValue: name) != nil: return .draw(try drawing(Drawing.Shape(rawValue: name)!, trimmed))
        case "note": return .note(try needed(trimmed, "note"))
        case "say": return .say(try needed(trimmed, "say"))
        case "ask": return .ask(try needed(trimmed, "ask"))
        case "done": return .done(unescape(trimmed))
        default: throw Unreadable(reason: "not a command")
        }
    }

    /// Reads `click X,Y`, `double X,Y`, `right click X,Y`, `cmd+click X,Y` and the like. Nil when the line is something else.
    private static func click(_ text: String) throws -> Step? {
        let kinds: Set<Substring> = ["click", "double", "triple", "right", "left"]
        let keys: [Substring: Chord.Modifier] = ["cmd": .command, "command": .command, "⌘": .command, "shift": .shift, "⇧": .shift,
                                                 "option": .option, "opt": .option, "alt": .option, "⌥": .option, "ctrl": .control, "control": .control]
        let head = text.prefix { !$0.isNumber && $0 != "(" && $0 != ":" && Scan.quotes[$0] == nil }
        var words = head.lowercased().split { $0.isWhitespace || $0 == "+" || $0 == "-" }
        if words.last == "on" || words.last == "at" { words.removeLast() }
        guard let first = words.first, first != "left" || words.contains("click"), kinds.contains(first) || (keys[first] != nil && words.contains(where: kinds.contains)) else { return nil }
        var scan = Scan(String(text.dropFirst(head.count).drop { $0 == ":" }))
        guard words.allSatisfy({ kinds.contains($0) || keys[$0] != nil }), let spot = scan.place() else { throw Unreadable(reason: "\(first) needs X,Y, or a name in quotes") }
        var held = Set(words.compactMap { keys[$0] })
        // On a Mac, Control turns a click into a right click.
        let right = held.remove(.control) != nil || words.contains("right")
        return .click(spot, button: right ? .right : .left, count: words.contains("double") ? 2 : words.contains("triple") ? 3 : 1,
                      target: spot.name ?? scan.remainder, with: held)
    }

    /// Reads what follows `circle`, `arrow` and the like: a colour, places, and words for the shapes that have some.
    private static func drawing(_ shape: Drawing.Shape, _ text: String) throws -> Drawing {
        var scan = Scan(text), drawing = Drawing(shape, [])
        while let word = scan.word(where: { $0 == "filled" || Drawing.Tint($0) != nil }) {
            if word == "filled" { drawing.filled = true } else { drawing.tint = Drawing.Tint(word) }
        }
        guard let first = scan.place() else { throw Unreadable(reason: "\(shape.rawValue) needs X,Y, or a name in quotes") }
        drawing.spots = [first]
        switch shape {
        case .circle, .box, .underline:
            defer { if !drawing.filled { drawing.text = unescape(scan.remainder) } }
            guard first.name == nil else { break }
            guard let size = scan.spot(), size.x > 0, size.y > 0 else { throw Unreadable(reason: "\(shape.rawValue) needs X,Y WIDTH,HEIGHT, or a name in quotes") }
            drawing.size = CGSize(width: size.x, height: size.y)
        case .arrow, .line, .curve:
            // What follows the end of an arrow are its words, even if they begin with a number or a quote.
            while drawing.spots.count < (shape == .arrow ? 2 : Drawing.most), let next = { scan.skip("to"); return scan.place() }() { drawing.spots.append(next) }
            guard drawing.spots.count > 1 else { throw Unreadable(reason: "\(shape.rawValue) needs at least two places") }
            // A picture is made of filled parts, and words behind one of them only say which part it is.
            if shape == .arrow { drawing.text = unescape(scan.remainder) }
        case .label, .point:
            drawing.text = unescape(scan.remainder)
            guard shape == .point || !drawing.text.isEmpty else { throw Unreadable(reason: "label needs X,Y TEXT") }
        }
        return drawing
    }

    private static func unescape(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var out = "", escaped = false
        for character in text {
            if escaped {
                switch character {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\\": out.append("\\")
                default: out.append("\\"); out.append(character)
                }
                escaped = false
            } else if character == "\\" { escaped = true } else { out.append(character) }
        }
        return escaped ? out + "\\" : out
    }

    /// Reads `X,Y`, `(X, Y)`, `2:X,Y` or a name in quotes from the front of a line.
    private struct Scan {
        /// What opens a name, and what can close it.
        static let quotes: [Character: String] = ["\"": "\"", "“": "”\"", "„": "“”\"", "«": "»"]
        private var text: Substring
        init(_ text: String) { self.text = text[...] }

        var remainder: String {
            var rest = text.trimmingCharacters(in: .whitespaces)
            if rest.first == ":" { rest = rest.dropFirst().trimmingCharacters(in: .whitespaces) }
            if rest.count > 1, rest.first == "\"", rest.last == "\"" { rest = String(rest.dropFirst().dropLast()) }
            return rest
        }

        mutating func skip(_ word: String) {
            let rest = text.drop(while: \.isWhitespace)
            if rest.lowercased().hasPrefix(word + " ") { text = rest.dropFirst(word.count) }
        }

        /// The next word, if it is one of those.
        mutating func word(where fits: (String) -> Bool) -> String? {
            let rest = text.drop(while: \.isWhitespace), word = rest.prefix { !$0.isWhitespace }
            guard fits(word.lowercased()) else { return nil }
            text = rest.dropFirst(word.count)
            return word.lowercased()
        }

        mutating func place() -> Spot? {
            let rest = text.drop(while: \.isWhitespace)
            guard let open = rest.first, let closing = Self.quotes[open] else { return spot() }
            let name = rest.dropFirst().prefix { !closing.contains($0) }
            guard name.endIndex < rest.endIndex, name.contains(where: { !$0.isWhitespace }) else { return nil }
            text = rest[rest.index(after: name.endIndex)...]
            return Spot(named: name.trimmingCharacters(in: .whitespaces))
        }

        mutating func spot() -> Spot? {
            var rest = text.drop { $0.isWhitespace || $0 == "(" }
            guard var first = Self.number(&rest) else { return nil }
            var display = 1
            if rest.first == ":", first >= 1, first <= 16, first == first.rounded() {
                rest = rest.dropFirst()
                display = Int(first)
                guard let x = Self.number(&rest) else { return nil }
                first = x
            }
            rest = rest.drop(while: \.isWhitespace)
            guard rest.first == "," || rest.first == "x" else { return nil }
            rest = rest.dropFirst()
            guard let second = Self.number(&rest) else { return nil }
            text = rest.drop { $0 == ")" }
            return Spot(first, second, display: display)
        }

        private static func number(_ text: inout Substring) -> Double? {
            let rest = text.drop(while: \.isWhitespace)
            let digits = rest.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            guard let value = Double(digits), value.isFinite else { return nil }
            text = rest.dropFirst(digits.count)
            // No screen is that large, and a whole number could not hold it later.
            return min(value, 1_000_000)
        }
    }
}

/// Hands over each line of a reply the moment its line break arrives.
struct LineSplitter {
    private var pending = ""

    mutating func push(_ text: String) -> [String] {
        pending += text
        guard pending.contains(where: \.isNewline) else { return [] }
        var lines = pending.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        pending = lines.removeLast()
        return lines.filter(Self.matters)
    }

    /// The last line has no line break. Call this only when the reply is complete.
    mutating func finish() -> String? {
        defer { pending = "" }
        return Self.matters(pending) ? pending : nil
    }

    private static func matters(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && !text.hasPrefix("```")
    }
}
