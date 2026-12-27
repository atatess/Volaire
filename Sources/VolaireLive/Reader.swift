@preconcurrency import ApplicationServices
import AppKit
import Foundation

/// The written content of the front window: exact characters, including what is scrolled out of sight.
public struct Reading: Equatable, Sendable {
    /// The app and the title of the window.
    public var place: String
    public var lines: [String]
    /// Time ran out before the end.
    public var isCut: Bool
    /// Only the last part of a very long text was fetched.
    public var startsLate: Bool

    public init(place: String, lines: [String], isCut: Bool = false, startsLate: Bool = false) {
        self.place = place
        self.lines = lines
        self.isCut = isCut
        self.startsLate = startsLate
    }

    /// Written in an app for documents, and not on a page or in a chat.
    public var isDocument = false

    /// The most characters one reading adds to the conversation. A page is full of menus and other offers, a document of what was asked for.
    static let (most, mostOfDocument) = (9000, 30_000)

    /// All of it, or only the parts around `wanted`. Each line of the content has a mark, so none of it can pass for a line of Volaire's own.
    func excerpt(_ wanted: String = "", most limit: Int = .max) -> String {
        let most = min(limit, isDocument && wanted.isEmpty ? Self.mostOfDocument : Self.most)
        let size = lines.reduce(0) { $0 + $1.count + 1 }
        guard size > 0 else { return isCut ? "\(place) did not give its text in time. Use look." : "\(place) gives no text. Use look." }
        let gaps = (startsLate ? " The beginning is missing." : "") + (isCut ? " The end is missing." : "")
        guard !wanted.isEmpty else {
            let (text, whole) = Self.fit(lines[...], most)
            return whole ? "Text of \(place):\(gaps)\n\(text)"
                : "Only the first part of the \(size) characters of \(place).\(gaps) For the rest, write read and a few words that stand near what you need. A later part can change what an earlier one says, so look for the same subject there before you rely on it.\n\(text)"
        }
        let hits = Self.find(wanted, in: lines)
        guard !hits.isEmpty else {
            return "“\(wanted)” is not in the \(size) characters of \(place).\(gaps) It begins:\n" + Self.fit(lines[...], min(most, 1200)).text
        }
        var ranges: [Range<Int>] = []
        for hit in hits {
            let near = max(0, hit - 4)..<min(lines.count, hit + 7)
            if let last = ranges.last, near.lowerBound <= last.upperBound { ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, near.upperBound) } else { ranges.append(near) }
        }
        var parts: [String] = [], left = most, shown = 0
        for range in ranges where left > 80 {
            let part = around(hits.filter(range.contains), in: range, wanted, left)
            parts.append(part)
            left -= part.count
            shown += 1
        }
        return "Around “\(wanted)” in \(place), \(shown) of \(ranges.count) places:\(gaps)\n" + parts.joined(separator: "\n…\n")
    }

    private static func fit(_ lines: ArraySlice<String>, _ most: Int) -> (text: String, whole: Bool) {
        var out: [String] = [], left = most
        for line in lines {
            guard left > 0 else { return (out.joined(separator: "\n"), false) }
            out.append("> " + line.prefix(left))
            left -= line.count + 1
        }
        return (out.joined(separator: "\n"), left >= 0)
    }

    /// The lines of `range` as far as they fit. The hits come first, or what stands before them could use up the room.
    private func around(_ hits: [Int], in range: Range<Int>, _ wanted: String, _ most: Int) -> String {
        let whole = Self.fit(lines[range], most)
        if whole.whole { return whole.text }
        var out: [Int: String] = [:], left = most
        func add(_ index: Int, _ text: String) {
            guard out[index] == nil, text.count <= left else { return }
            out[index] = "> " + text
            left -= text.count + 1
        }
        for hit in hits where left > 80 { add(hit, Self.window(on: wanted, in: lines[hit], min(left, max(600, most / hits.count)))) }
        for index in range.sorted(by: { a, b in hits.map { abs($0 - a) }.min()! < hits.map { abs($0 - b) }.min()! }) { add(index, lines[index]) }
        return out.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
    }

    /// The part of a long line in which the wanted words stand.
    private static func window(on wanted: String, in line: String, _ most: Int) -> String {
        guard line.count > most else { return line }
        let folded = Wording.fold(line), phrase = Wording.fold(wanted)
        let words = [phrase] + phrase.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
        let place = words.lazy.compactMap { folded.range(of: $0) }.first.map { folded.distance(from: folded.startIndex, to: $0.lowerBound) } ?? 0
        let start = max(0, min(place - most / 3, line.count - most + 2))
        return (start > 0 ? "…" : "") + line.dropFirst(start).prefix(most - 2) + (start + most - 2 < line.count ? "…" : "")
    }

    /// Lines with the whole phrase. Otherwise lines with all of its words close by, then with any of them.
    private static func find(_ wanted: String, in lines: [String]) -> [Int] {
        let folded = lines.map(Wording.fold), phrase = Wording.fold(wanted).trimmingCharacters(in: .whitespaces)
        guard !phrase.isEmpty else { return [] }
        let exact = folded.indices.filter { folded[$0].contains(phrase) }
        if !exact.isEmpty { return exact }
        let words = phrase.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 || $0.allSatisfy(\.isNumber) }
        guard words.count > 1 else { return words.first.map { word in folded.indices.filter { folded[$0].contains(word) } } ?? [] }
        let near = folded.indices.filter { index in
            let around = folded[index..<min(folded.count, index + 4)]
            return words.allSatisfy { word in around.contains { $0.contains(word) } }
        }
        return near.isEmpty ? folded.indices.filter { line in words.contains { folded[line].contains($0) } } : near
    }

    /// Controls whose text is no text of its own.
    static func speaks(_ role: String) -> Bool { ["AXButton", "AXPopUpButton", "AXCheckBox"].contains(role) || Places.isText(role) }

    /// What a control on a page says. A button counts once, and only when its name is more than a word.
    /// `names` are its title, its description and the hint inside an empty field, of which a page often gives only one.
    static func control(_ role: String, names: [String], value: Any?, isSecret: Bool, _ buttons: inout Set<String>) -> String? {
        let names = names.map(Probe.clean).filter { !$0.isEmpty }, title = names.first ?? ""
        switch role {
        // The button of an account says whose it is, which no task needs.
        case "AXButton": return title.contains(" ") && !title.contains(#/\S@\S+\.\S/#) && buttons.insert(title).inserted ? "[\(title.prefix(300))]" : nil
        case "AXCheckBox":
            guard !title.isEmpty, let state = value as? Int else { return nil }
            return "\(title): \(state == 0 ? "off" : "on")"
        case _ where speaks(role):
            guard !isSecret, let text = (value as? String).map(Probe.clean), !text.isEmpty else { return nil }
            let shown = open(text, names)
            return title.isEmpty ? shown : "\(title): \(shown)"
        default: return nil
        }
    }

    /// The text of a field, unless it is one to keep to oneself. The model is told, or it would take the field for an empty one.
    static func open(_ text: String, _ names: [String]) -> String {
        names.contains(where: Wording.isSecret) ? "(filled in, kept private)" : Wording.isCardNumber(text) ? "(left out, looks like a card number)" : text
    }

    /// Puts the pieces of a page back together. Links and bold words are pieces of their own, inside a sentence.
    static func join(_ pieces: [String]) -> [String] {
        var lines: [String] = [], line = ""
        func end() {
            // Pictures leave a mark of their own in the text.
            let text = Probe.clean(line).replacingOccurrences(of: "\u{FFFC}", with: "").split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            if !text.isEmpty { lines.append(text) }
            line = ""
        }
        for piece in pieces where !piece.isEmpty {
            if piece.first?.isNewline == true { end() }
            if let last = line.last, let first = piece.first, !last.isWhitespace, !first.isWhitespace,
               !",.;:!?)]}%’”»…'".contains(first), !"([{“«‘/-–₺$€£#@".contains(last) { end() }
            for (index, part) in piece.split(whereSeparator: \.isNewline).enumerated() {
                if index > 0 { end() }
                line += part
            }
            if piece.last?.isNewline == true { end() }
        }
        end()
        return lines
    }
}

extension Probe {
    /// Reads the front window. Nil when its app does not answer.
    static func reading() async throws -> Reading? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier, bundle = front.bundleIdentifier ?? "", name = clean(front.localizedName ?? "")
        guard !Places.keepsSecrets(bundle) else { throw HandsIssue.notAllowed("the text of \(name) to be read") }
        var before: Reading?
        let end = hostTime() + 2
        for _ in 0..<8 where hostTime() < end {
            let reading = await limited(to: 1.6, otherwise: nil) { gather(pid, name, bundle) }
            guard let reading else { return before }
            // A page that has just been opened fills up in parts. A document is there at once.
            guard Places.isBrowser(bundle) || reading.lines.isEmpty else { return reading }
            if let before, !reading.lines.isEmpty, abs(before.lines.count - reading.lines.count) <= reading.lines.count / 50 { return reading }
            before = reading
            try await Task.sleep(for: .milliseconds(140))
        }
        return before
    }

    private static func gather(_ pid: pid_t, _ name: String, _ bundle: String) -> Reading? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = element(app, kAXFocusedWindowAttribute) else { return Reading(place: name, lines: []) }
        let title = String(string(window, kAXTitleAttribute).prefix(80)), limit = hostTime() + 1.1
        var reading = Reading(place: title.isEmpty || title == name ? name : "\(name) — \(title)", lines: [])
        reading.isDocument = Places.showsDocuments(bundle)
        // The toolbar and the names of other tabs are not what the user reads in a browser.
        if Places.isBrowser(bundle), let page = page(in: window, app, until: limit) { reading.lines = written(on: page, until: limit, &reading.isCut); return reading }
        var pieces: [String] = [], count = 0
        func walk(_ node: AXUIElement, _ depth: Int) {
            count += 1
            guard count < 6000, depth < 40, hostTime() < limit else { reading.isCut = true; return }
            let role = string(node, kAXRoleAttribute)
            switch role {
            case "AXMenuBar", "AXToolbar", "AXScrollBar", "AXSplitter", "AXButton", "AXMenuButton", "AXPopUpButton", "AXImage", "AXRadioButton", "AXSlider": return
            case "AXWebArea": pieces += written(on: node, until: limit, &reading.isCut)
            case "AXStaticText", "AXTextArea", "AXTextField", "AXHeading":
                guard string(node, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return }
                let text = long(node, &reading.startsLate)
                if text.isEmpty { for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) } }
                // A document is a large text area, can be long and has no name to look at.
                let isField = Places.isText(role) && !text.isEmpty && (role != "AXTextArea" || text.count < 200)
                let shown = isField ? Reading.open(text, names(of: node)) : text
                pieces += shown.split(whereSeparator: \.isNewline).map(String.init)
            case "AXRow":
                // One line for each row of a table.
                let start = pieces.count
                for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
                let cells = pieces[start...].filter { !$0.allSatisfy(\.isWhitespace) }
                pieces.removeSubrange(start...)
                if !cells.isEmpty { pieces.append(cells.joined(separator: " | ")) }
            default:
                for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
            }
        }
        walk(window, 0)
        reading.lines = pieces.map(clean).filter { !$0.isEmpty }
        return reading
    }

    /// The page the user sees. The control with the keyboard is usually on it, which saves the search.
    private static func page(in window: AXUIElement, _ app: AXUIElement, until limit: TimeInterval) -> AXUIElement? {
        var node = element(app, kAXFocusedUIElementAttribute), page: AXUIElement?
        for _ in 0..<200 {
            guard let current = node, hostTime() < limit else { break }
            if string(current, kAXRoleAttribute) == "AXWebArea" { page = current }
            node = element(current, kAXParentAttribute)
        }
        if let page { return page }
        var queue = [window], next = 0
        while next < queue.count, next < 800, hostTime() < limit {
            if string(queue[next], kAXRoleAttribute) == "AXWebArea" { return queue[next] }
            queue += value(queue[next], kAXChildrenAttribute) as? [AXUIElement] ?? []
            next += 1
        }
        return nil
    }

    private static func written(on page: AXUIElement, until limit: TimeInterval, _ isCut: inout Bool) -> [String] {
        let most = 9000
        func search(_ keys: Any) -> [AXUIElement] {
            let query: [String: Any] = ["AXSearchKey": keys, "AXDirection": "AXDirectionNext", "AXResultsLimit": most,
                                        "AXImmediateDescendantsOnly": false, "AXVisibleOnly": false]
            var answer: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &answer) == .success else { return [] }
            return answer as? [AXUIElement] ?? []
        }
        // Text inside a button or a field is no text of its own in a browser. A calendar would seem to be empty.
        var nodes = search(["AXStaticTextSearchKey", "AXControlSearchKey"])
        if nodes.isEmpty { nodes = search("AXStaticTextSearchKey") }
        if nodes.isEmpty {
            // Not every browser can search.
            var stack = [page]
            while let node = stack.popLast() {
                guard hostTime() < limit, nodes.count < most else { isCut = true; break }
                let role = string(node, kAXRoleAttribute)
                if role == "AXStaticText" || Reading.speaks(role) { nodes.append(node) }
                if role != "AXStaticText" { stack += (value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed() }
            }
        }
        if nodes.count >= most { isCut = true }
        var pieces: [String] = [], buttons: Set<String> = []
        let wanted = [kAXRoleAttribute, kAXValueAttribute, kAXSubroleAttribute] as CFArray
        for node in nodes {
            guard hostTime() < limit else { isCut = true; break }
            var answer: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, wanted, [], &answer) == .success, let parts = answer as? [AnyObject], parts.count == 3 else { continue }
            let role = parts[0] as? String ?? ""
            if role == "AXStaticText" { pieces.append(parts[1] as? String ?? "") }
            else if Reading.speaks(role),
                    let line = Reading.control(role, names: names(of: node), value: parts[1], isSecret: parts[2] as? String == kAXSecureTextFieldSubrole, &buttons) { pieces.append("\n\(line)\n") }
        }
        return Reading.join(pieces)
    }

    /// Pages name a field in one of these ways, and often leave the others empty.
    private static func names(of node: AXUIElement) -> [String] {
        var answer: CFArray?
        let wanted = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(node, wanted, [], &answer) == .success, let parts = answer as? [AnyObject] else { return [] }
        return parts.compactMap { $0 as? String }
    }

    /// A field's text, or the last part of a very long one, such as a terminal's.
    private static func long(_ node: AXUIElement, _ startsLate: inout Bool) -> String {
        let most = 300_000
        guard let count = value(node, kAXNumberOfCharactersAttribute) as? Int, count > most else {
            let text = value(node, kAXValueAttribute)
            return text as? String ?? (text as? NSAttributedString)?.string ?? ""
        }
        startsLate = true
        var range = CFRange(location: count - most, length: most), result: CFTypeRef?
        guard let place = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(node, kAXStringForRangeParameterizedAttribute as CFString, place, &result) == .success else { return "" }
        return result as? String ?? ""
    }
}
