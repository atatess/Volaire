import CoreGraphics
import Foundation
import NaturalLanguage

public enum VisiblePassageError: Error, Sendable, Equatable, LocalizedError {
    case webContentMissing, ambiguousPage, noText, incomplete, withheld, noMatch

    public var errorDescription: String? {
        switch self {
        case .webContentMissing:
            "The page’s content wasn’t available. Wait for it to finish loading, then read it again."
        case .ambiguousPage:
            "This window shows more than one web page. Close the side panel or split view, then read it again."
        case .noText:
            "No readable text is fully visible. Scroll until the passage is on screen, close any dialog, then read it again."
        case .incomplete:
            "The window was only partly read and no usable text was found. Wait a moment, then read it again."
        case .withheld:
            "The visible text contains or belongs to something Volaire withholds, such as a link, email address, "
                + "file path or secret. Scroll to another passage or select the text you need."
        case .noMatch:
            "Nothing visible matches your request. Scroll to the relevant part, or ask for “this page” to use what’s showing."
        }
    }
}

/// Text copied from what one window shows, for a person to review before any use.
///
/// Every word comes from the report. Blank lines separate passages and “|” separates cells or
/// columns on one line. Page text is only data: nothing in it affects what is chosen beyond matching
/// the goal. Nothing here is sent anywhere.
public struct VisiblePassage: Equatable, Sendable {
    static let limit = 1400

    public let text: String
    /// The text came from a page, never from the browser around it.
    public let isWeb: Bool
    /// The read was incomplete, or text that belongs here was withheld, cut short or didn’t fit.
    /// Text that is merely scrolled out of view does not set this.
    public let partial: Bool

    public static func extract(from report: WindowReport, goal: String) throws -> VisiblePassage {
        try extract(from: report, goal: goal, limit: limit)
    }

    static func extract(from report: WindowReport, goal: String, limit: Int) throws -> VisiblePassage {
        // Defense in depth: the reader should already have refused these.
        guard !Redaction.isPrivateWindow(title: report.windowTitle) else { throw WindowReaderError.privateWindow }
        guard !report.webContentMissing else { throw VisiblePassageError.webContentMissing }

        let page = try PassagePage(report)
        guard !page.blocks.isEmpty else {
            if page.omitted { throw VisiblePassageError.withheld }
            throw report.truncated || page.unread ? VisiblePassageError.incomplete : .noText
        }
        let topic = PassageTopic(goal: goal, app: report.appName)
        let excerpt = try PassageExcerpt(page.blocks, topic: topic, title: report.windowTitle, limit: limit)
        guard excerpt.text.contains(where: \.isLetter), PassageText.wordCount(excerpt.text) > 1 else {
            throw VisiblePassageError.noText
        }
        // Blocks were checked one by one. Together they could still spell out something sensitive.
        guard PassageText.isShareable(excerpt.text) else { throw VisiblePassageError.withheld }
        return VisiblePassage(text: excerpt.text, isWeb: page.isWeb,
                              partial: report.truncated || page.omitted || page.unread || excerpt.shortened)
    }
}

/// A paragraph, heading, list item or table row, in source order.
private struct PassageBlock {
    var text: String
    var isHeading = false
    var table: Int?
    /// The first row of its table, which usually names the columns.
    var isTableHead = false
    /// The table's first row exists but could not be used.
    var lacksTableHead = false
}

// MARK: - Text

private enum PassageText {
    /// Stands in for an attachment, icon glyph or reordered text whose meaning is unknown.
    private static let unknown: Character = "\u{FFFC}"

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func wordCount(_ text: String) -> Int {
        // Scripts written without spaces need a dictionary.
        if matches(text, #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]"#) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
        }
        return text.split { !$0.isLetter && !$0.isNumber && !"'’.,-%".contains($0) }.count
    }

    static func endsSentence(_ text: String) -> Bool {
        matches(text, #"[.!?。！？]["'”’)\]*†‡]*$"#)
    }

    /// Collapses whitespace and drops invisible characters. `nil` when something inside the text
    /// was lost or already redacted, so the remaining words could mislead.
    static func normalize(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\n", "\r", "\u{2028}", "\u{2029}": scalars.append("\n")
            case "\u{200C}", "\u{200D}": scalars.append(scalar)
            case "\u{202D}", "\u{202E}", "\u{FFFC}", "\u{FFFD}": scalars.append("\u{FFFC}")
            default:
                switch scalar.properties.generalCategory {
                case .privateUse, .unassigned, .surrogate: scalars.append("\u{FFFC}")
                case _ where scalar.properties.isWhitespace: scalars.append(" ")
                case .control, .format: break
                default: scalars.append(scalar)
                }
            }
        }
        let lines = String(scalars).split(separator: "\n").map {
            $0.split(separator: " ").joined(separator: " ")
        }
        let text = lines.filter { !$0.isEmpty }.joined(separator: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC} \n"))
        guard !text.contains(unknown),
              !matches(text, #"\[(?:withheld|link|email|path|secret|number)\]"#) else { return nil }
        return text
    }

    static func isShareable(_ text: String) -> Bool {
        let clean = Redaction.clean(text, limit: 8000)
        return clean.text == text && !clean.redacted && (try? WindowPrompt.check(text, limit: 32_000)) != nil
    }

    static func sentences(_ text: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
    }

    /// The complete sentences before a cut, or `nil` if there are none.
    static func beforeCut(_ text: String) -> String? {
        guard let last = sentences(text).last, last.lowerBound > text.startIndex else { return nil }
        let kept = text[..<last.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return endsSentence(kept) ? kept : nil
    }

    /// Runs arrive without their outer spaces, so spacing is inferred from the characters that meet.
    static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        let next = b.dropFirst().first
        let ideographic = #"^[\p{Han}\p{Hiragana}\p{Katakana}、。]$"#
        let tight = ",.;:!?%)]}”’…、。".contains(first) || "([{“‘$€£¥₺".contains(last)
            || ("-/'".contains(first) && next?.isLetter == true)
            || (matches(String(last), ideographic) && matches(String(first), ideographic))
        return a + (tight ? "" : " ") + b
    }
}

// MARK: - Reading order

/// Rebuilds readable blocks from the parts of the window a person can actually see.
///
/// Anonymous containers are absent from a report, so paragraphs are recovered from geometry. When a
/// piece of a sentence is redacted, clipped or replaced by a control, the whole sentence's block goes:
/// a missing word such as “not” would change its meaning. The same goes for a piece that was never read.
///
/// What a label or column name says about nearby values holds wherever the page is scrolled, so
/// sensitivity is decided from the whole report. Only visible text is ever copied.
private struct PassagePage {
    private(set) var blocks: [PassageBlock] = []
    private(set) var isWeb = false
    /// Visible text was withheld, cut short or could not be placed on screen.
    private(set) var omitted = false
    /// Text here was left out because something next to it could not be read.
    private(set) var unread = false

    /// What an element inherits from the elements around it.
    private struct Place {
        var barred = false
        var redacted = false
        /// The part of the screen in which descendants can show.
        var clip: CGRect?
        /// Nearest known frame that is not a viewport.
        var frame: CGRect?
        /// The elements around it, outermost first.
        var path: [Int] = []
        var webAreas: [Int] = []
        var main: Int?
        var mainFrame: CGRect?
        var heading: Int?
        /// The tables around it, outermost first.
        var tables: [Int] = []
        var row: Int?
        var cell: Int?
        var link: Int?
        /// Text already taken from an enclosing element.
        var wrapper: String?

        var table: Int? { tables.last }
    }

    private struct Draft {
        var text: String
        /// Everything it says, hidden and redacted parts included. For checks only, never for output.
        var context: String
        var first: CGRect?
        var last: CGRect?
        let place: Place
        /// The elements around its latest run.
        var path: [Int]
        /// The elements around all of its runs.
        var common: [Int]
        let order: Int
        /// Some of it is on screen.
        var seen: Bool
        /// Its latest piece stands for content that was never read.
        var isGap = false
        /// It touches content that was never read.
        var lost = false
        /// Part of it is missing, so it cannot be used.
        var spoiled = false
        /// Complete up to its end. Anything that follows on from it is skipped.
        var cut = false
        var linkOnly: Bool
        var longestRun: Int
    }

    private enum Flow { case inline, column, below, none }

    private static let viewports: Set<String> = ["AXWindow", "AXScrollArea", "AXWebArea"]
    private static let dialogRoles: Set<String> = ["AXSheet", "AXDialog", "AXDrawer", "AXPopover", "AXMenu"]
    private static let dialogSubroles: Set<String> = [
        "AXApplicationDialog", "AXApplicationAlertDialog", "AXDialog", "AXSystemDialog",
    ]
    private static let landmarks: Set<String> = [
        "AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkContentInfo", "AXLandmarkSearch",
    ]
    private static let controlRoles: Set<String> = Redaction.fieldRoles.union(dialogRoles).union([
        "AXToolbar", "AXMenuBar", "AXMenuBarItem", "AXMenuItem", "AXMenuButton", "AXButton", "AXRadioGroup",
        "AXDisclosureTriangle", "AXScrollBar", "AXValueIndicator", "AXProgressIndicator", "AXBusyIndicator",
        "AXRelevanceIndicator", "AXLevelIndicator", "AXSplitter", "AXGrowArea", "AXRuler", "AXHelpTag",
        "AXOutline", "AXBrowser", "AXColumn", "AXImage", "AXWindow",
    ])
    private static let containerRoles: Set<String> = ["AXList", "AXSplitGroup", "AXTabGroup"]
    private static let containerSubroles: Set<String> = ["AXLandmarkMain", "AXLandmarkRegion", "AXDocumentArticle"]
    /// Cells holding these say something that text alone would miss.
    private static let telling = Redaction.fieldRoles.union(["AXImage", "AXLevelIndicator", "AXProgressIndicator"])

    private let rows: [(element: ObservedElement, place: Place)]
    private let parents: Set<Int>
    /// Elements missing some of their content.
    private let incomplete: Set<Int>
    /// Elements with readable text inside.
    private let textful: Set<Int>
    /// Elements that hold separate blocks rather than the words of one.
    private let containers: Set<Int>
    private let tables: PassageTables
    private let covers: [CGRect]
    private let fieldNames: Set<String>
    private let title: String
    private let truncated: Bool

    init(_ report: WindowReport) throws {
        guard let root = report.elements.first(where: { $0.parentID == nil }) else { throw VisiblePassageError.noText }
        var places: [Int: Place] = [:]
        var rows: [(element: ObservedElement, place: Place)] = []
        for element in report.elements where places[element.id] == nil {
            // Parents come first. An element that isn't inside this window is ignored.
            guard element.id == root.id || element.parentID.map({ places[$0] != nil }) == true else { continue }
            let outer = element.parentID.flatMap { places[$0] } ?? Place()
            places[element.id] = Self.place(element, in: outer, isRoot: element.id == root.id)
            rows.append((element, outer))
        }
        self.rows = rows
        parents = Set(rows.compactMap(\.element.parentID))
        covers = Self.covers(rows, window: root.frame)
        fieldNames = Set(rows.map(\.element).filter { Redaction.fieldRoles.contains($0.role) && !$0.label.isEmpty }
            .map { Self.name($0.label) })
        title = Self.name(report.windowTitle)
        truncated = report.truncated
        let incomplete = Set(rows.filter { Self.isIncomplete($0.element, truncated: report.truncated) }.map(\.element.id))
        self.incomplete = incomplete
        textful = Set(rows.filter { element, place in
            !place.barred && element.role == "AXStaticText" && !Self.words(of: element).isEmpty && !Self.isTiny(element.frame)
        }.flatMap(\.place.path))
        containers = Set(rows.map(\.element).filter {
            $0.id == root.id || Self.viewports.contains($0.role) || Self.containerRoles.contains($0.role)
                || Self.containerSubroles.contains($0.subrole)
        }.map(\.id))
        tables = PassageTables(rows.map { element, place in
            PassageTables.Entry(
                element: element, tables: place.tables, row: place.row, cell: place.cell,
                webAreas: place.webAreas, isBarred: place.barred || Self.isBarred(element),
                isIncomplete: incomplete.contains(element.id))
        })

        let areas = rows.filter { $0.element.role == "AXWebArea" && !$0.place.barred }
        let pages = areas.filter { $0.place.webAreas.isEmpty && Self.shows($0.element, in: $0.place.clip) }
        guard pages.count <= 1 else { throw VisiblePassageError.ambiguousPage }
        isWeb = !areas.isEmpty
        guard isWeb else {
            read { $0.webAreas.isEmpty }
            return
        }
        // A page that can't be seen is never replaced by the browser's own text.
        guard let page = pages.first?.element.id else { return }
        let mains = rows.filter {
            $0.element.subrole == "AXLandmarkMain" && $0.place.webAreas == [page] && !$0.place.barred
                && Self.shows($0.element, in: $0.place.clip)
        }
        if mains.count == 1 { read { $0.webAreas == [page] && $0.main == mains[0].element.id } }
        if blocks.isEmpty { read { $0.webAreas == [page] } }
        // Some sites put the whole document in one frame.
        let embedded = areas.filter { $0.place.webAreas == [page] && Self.shows($0.element, in: $0.place.clip) }
        if blocks.isEmpty, embedded.count == 1 { read { $0.webAreas == [page, embedded[0].element.id] } }
    }

    private static func place(_ element: ObservedElement, in outer: Place, isRoot: Bool) -> Place {
        var place = outer
        let viewport = isRoot || viewports.contains(element.role)
        if viewport {
            if let frame = element.frame { place.clip = place.clip?.intersection(frame) ?? frame }
            place.frame = nil
        } else if let frame = element.frame {
            place.frame = frame
        }
        // A page's title often names its site, which says nothing about the text inside it.
        if !viewport, element.redacted { place.redacted = true }
        if !isRoot, isBarred(element) || isSidebar(element, in: outer) { place.barred = true }
        switch element.role {
        case "AXWebArea":
            place.webAreas.append(element.id)
            place.main = nil
            place.mainFrame = nil
        case "AXHeading": place.heading = element.id
        case "AXTable", "AXGrid":
            place.tables.append(element.id)
            (place.row, place.cell) = (nil, nil)
        case "AXRow": (place.row, place.cell) = (element.id, nil)
        case "AXCell": place.cell = element.id
        case "AXLink": place.link = element.id
        case "AXStaticText" where !element.value.isEmpty: place.wrapper = element.value
        default: break
        }
        if element.subrole == "AXLandmarkMain" {
            place.main = element.id
            place.mainFrame = element.frame
        }
        place.path.append(element.id)
        return place
    }

    private static func isIncomplete(_ element: ObservedElement, truncated: Bool) -> Bool {
        if element.incompleteChildren { return true }
        // Text that failed to read arrives empty. A narrow one is just a space.
        guard truncated, element.role == "AXStaticText", words(of: element).isEmpty, let frame = element.frame
        else { return false }
        return !isTiny(frame) && frame.width > min(frame.height, 24) / 2
    }

    /// For screen readers only, or squeezed against the edge that it scrolled past.
    private static func isTiny(_ frame: CGRect?) -> Bool {
        frame.map { $0.width <= 2 || $0.height <= 2 } ?? false
    }

    /// Everything a text element says, including a name that differs from its text.
    private static func words(of element: ObservedElement) -> String {
        // A heading's value is its level.
        let parts = element.role == "AXHeading" || element.label == element.value
            ? [element.label] : [element.label, element.value]
        return parts.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: " ")
    }

    /// Articles can mark examples as complementary. Keep an inset spanning
    /// the main column, but exclude sidebars and unplaced asides.
    private static func isSidebar(_ element: ObservedElement, in outer: Place) -> Bool {
        guard element.subrole == "AXLandmarkComplementary" else { return false }
        guard let main = outer.mainFrame, let box = element.frame, main.width > 0 else { return true }
        return main.intersection(box).width < 0.8 * main.width
    }

    private static func isBarred(_ element: ObservedElement) -> Bool {
        element.editable || controlRoles.contains(element.role) || landmarks.contains(element.subrole)
            || dialogSubroles.contains(element.subrole)
            || element.role.contains("Secure") || element.subrole.contains("Secure")
            // Flattened formulas and struck-out text read as something else.
            || element.subrole.contains("Math") || element.subrole == "AXDeleteStyleGroup"
            || (["AXGroup", "AXList"].contains(element.role) && Redaction.shouldWithholdValue(context: [element.label]))
    }

    /// Areas drawn over the content: dialogs, toolbars and thin sticky headers.
    private static func covers(_ rows: [(element: ObservedElement, place: Place)], window: CGRect?) -> [CGRect] {
        rows.compactMap { element, place in
            guard !place.barred, let frame = element.frame, !frame.isEmpty else { return nil }
            if element.role == "AXToolbar", place.webAreas.isEmpty, let window, frame.width >= window.width / 2 {
                // Content can also scroll beneath the tabs or status bar beyond it.
                return frame.midY < window.midY
                    ? CGRect(x: frame.minX, y: window.minY, width: frame.width, height: frame.maxY - window.minY)
                    : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: window.maxY - frame.minY)
            }
            let floats = element.role == "AXToolbar" || dialogRoles.contains(element.role)
                || (element.parentID != nil && dialogSubroles.contains(element.subrole))
                || ((landmarks.contains(element.subrole) || isSidebar(element, in: place)) && frame.height < 160)
            return floats ? frame : nil
        }
    }

    private static func shows(_ element: ObservedElement, in clip: CGRect?) -> Bool {
        guard let frame = element.frame, let clip else { return true }
        let seen = frame.intersection(clip)
        return !seen.isNull && seen.width >= 40 && seen.height >= 40
    }

    private static func name(_ text: String) -> String {
        SequencePrompt.key(text).trimmingCharacters(in: CharacterSet(charactersIn: " :*"))
    }

    // MARK: Runs

    private mutating func read(where included: (Place) -> Bool) {
        var drafts: [Draft] = []
        var open: Draft?
        var obstacle: CGRect?
        var unclear: Set<Int> = []

        func close() {
            if let done = open { drafts.append(done) }
            open = nil
            obstacle = nil
        }
        func add(_ run: Draft) {
            if let current = open, let merged = merge(current, run, past: obstacle) {
                open = merged
                obstacle = nil
            } else {
                close()
                open = run
            }
        }

        for (element, outer) in rows where included(outer) && !outer.barred {
            if element.role == "AXListMarker" {
                close()
                continue
            }
            let isLeaf = !parents.contains(element.id)
            // A cell whose content isn't static text must not pass for a blank one.
            if element.role == "AXCell", Self.isBarred(element) || (isLeaf && !Self.words(of: element).isEmpty) {
                unclear.insert(element.id)
            }
            if isGap(element, in: outer) {
                let frame = Self.isTiny(element.frame) ? nil : element.frame
                let onScreen = element.frame.map { outer.clip?.insetBy(dx: 2, dy: 2).intersects($0) != false } ?? true
                // What scrolled away can be missing without any loss to the text on screen.
                if frame == nil, !onScreen { continue }
                if onScreen { unread = true }
                if let frame, frame.height > Self.tallestGap {
                    // A whole section. It only matters to a sentence that seems to run into it.
                    if let current = open, let last = current.last, flow(last, frame) == .inline,
                       !PassageText.endsSentence(current.text) {
                        open?.spoiled = true
                        open?.lost = true
                    }
                    close()
                    continue
                }
                var place = outer
                if element.role == "AXHeading" { place.heading = element.id }
                add(Draft(text: "", context: Self.words(of: element), first: frame, last: frame, place: place,
                          path: outer.path, common: outer.path, order: element.id, seen: false, isGap: true,
                          lost: true, spoiled: true, linkOnly: false, longestRun: 0))
                continue
            }
            if Self.isBarred(element) || (element.role == "AXLink" && isLeaf) {
                if let cell = outer.cell, Self.telling.contains(element.role) { unclear.insert(cell) }
                let decoration = element.role == "AXImage" && element.label.isEmpty
                if !decoration, let frame = element.frame, let last = open?.last, flow(last, frame) == .inline {
                    obstacle = frame
                }
                continue
            }
            guard element.role == "AXStaticText" || (element.role == "AXHeading" && isLeaf) else { continue }

            var place = outer
            if element.role == "AXHeading" { place.heading = element.id }
            // A heading's value is its level.
            let raw = element.role == "AXHeading" || element.value.isEmpty ? element.label : element.value
            guard !raw.allSatisfy(\.isWhitespace) else { continue }
            let frame = element.frame ?? outer.frame
            var run = Draft(text: "", context: Self.words(of: element), first: frame, last: frame, place: place,
                            path: outer.path, common: outer.path, order: element.id, seen: false,
                            spoiled: true, linkOnly: outer.link != nil, longestRun: 0)
            if Self.isTiny(frame) {
                // Never copied, but it can still name what follows it.
                if let cell = outer.cell { unclear.insert(cell) }
                if outer.table == nil { drafts.append(run) }
                continue
            }

            var text = PassageText.normalize(raw)
            if let found = text, let wrapper = outer.wrapper.flatMap(PassageText.normalize),
               wrapper.contains(found) { continue }
            if text?.isEmpty == true { continue }
            var cut = false
            if element.redacted || outer.redacted { text = nil }
            let visible = isVisible(frame, in: outer.clip, characters: raw.count)
            if visible == false {
                text = nil
            } else if visible == nil || text == nil {
                text = nil
                omitted = true
            } else if let whole = text, whole.hasSuffix("…") {
                text = PassageText.beforeCut(whole)
                cut = true
                omitted = true
            }
            // A name such as “Password” on the element itself describes its text.
            if text != nil, element.role == "AXStaticText", !element.value.isEmpty, element.label != element.value,
               Redaction.shouldWithholdValue(context: [element.label]) {
                text = nil
                omitted = true
            }
            run.text = text ?? ""
            run.seen = visible == true
            run.spoiled = text == nil
            run.cut = cut
            run.longestRun = PassageText.wordCount(run.text)
            add(run)
        }
        close()
        drafts.sort { $0.order < $1.order }
        for index in expose(drafts) {
            drafts[index].spoiled = true
            drafts[index].lost = true
        }
        if drafts.contains(where: { $0.lost && $0.seen }) { unread = true }
        assemble(drafts, unclear: unclear)
    }

    // MARK: Unread content

    /// Taller than this, a gap is a section of the page rather than part of a sentence.
    private static let tallestGap: CGFloat = 160

    /// An element that should have had text and has none, such as an emptied span between two words.
    private func isGap(_ element: ObservedElement, in outer: Place) -> Bool {
        incomplete.contains(element.id) && !textful.contains(element.id) && outer.table == nil
            && !["AXTable", "AXGrid", "AXWebArea", "AXWindow"].contains(element.role) && !Self.isBarred(element)
    }

    /// Whether something unread could sit between two consecutive runs.
    private func mayMissBetween(_ a: [Int], _ b: [Int]) -> Bool {
        let shared = zip(a, b).prefix { $0 == $1 }.count
        return a.dropFirst(max(shared - 1, 0)).contains(where: incomplete.contains)
            || b.dropFirst(shared).contains(where: incomplete.contains)
    }

    /// Text that could be the rest of a sentence whose other part was never read.
    ///
    /// An element that is missing a child doesn't say where the child was. If its text is one paragraph,
    /// the paragraph goes. If it holds separate blocks, those that are whole by themselves stay.
    private func expose(_ drafts: [Draft]) -> [Int] {
        var paragraphs: [Int: Bool] = [:]
        func isParagraph(_ id: Int) -> Bool {
            if let known = paragraphs[id] { return known }
            let inside = drafts.filter { !$0.isGap && $0.place.path.contains(id) }
            let isApart = zip(inside, inside.dropFirst()).contains { a, b in
                if a.place.heading != b.place.heading || a.place.table != b.place.table { return true }
                guard let from = a.last, let to = b.first else { return false }
                return flow(from, to) == .none
            }
            paragraphs[id] = !isApart
            return !isApart
        }
        return drafts.indices.filter { index in
            let draft = drafts[index]
            // Tables are judged by their own rows and cells.
            guard !draft.spoiled, draft.place.table == nil else { return false }
            let heading = draft.place.heading.flatMap(draft.common.firstIndex(of:))
            return draft.common.indices.contains { position in
                let id = draft.common[position]
                guard incomplete.contains(id) else { return false }
                if let heading, position < heading { return false }
                if draft.place.heading == id { return true }
                if !containers.contains(id), isParagraph(id) { return true }
                // A complete element of its own is a unit, unless it is a link, which may sit in a sentence.
                if position + 1 < draft.common.count, !incomplete.contains(draft.common[position + 1]),
                   draft.common[position + 1] != draft.place.link { return false }
                return !PassageText.endsSentence(draft.text)
                    || draft.text.first(where: \.isLetter)?.isLowercase == true
            }
        }
    }

    // MARK: Geometry

    /// `nil` when the position is unknown.
    private func isVisible(_ frame: CGRect?, in clip: CGRect?, characters: Int) -> Bool? {
        guard let frame, let clip else { return nil }
        guard clip.insetBy(dx: -2, dy: -2).contains(frame) else { return false }
        // Too small to be showing all of its characters.
        guard frame.width * frame.height >= CGFloat(characters) * 20 else { return false }
        return !covers.contains {
            let shared = $0.intersection(frame)
            return !shared.isNull && shared.width > 2 && shared.height > 2
        }
    }

    private func flow(_ a: CGRect, _ b: CGRect) -> Flow {
        let height = min(a.height, b.height)
        let line = min(height, 24)
        let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let across = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        if shared > height * 0.4 {
            let gap = -across
            // Side by side, in either writing direction. Two tall frames are page columns.
            if gap >= -line / 2 {
                if a.height > 40, b.height > 40, height > 0.7 * max(a.height, b.height) { return .none }
                return gap <= line * 0.7 ? .inline : .column
            }
            // A wrapped run's frame spans every line it touches, so its neighbors overlap it.
            return max(a.height, b.height) > height * 1.6 ? .inline : .none
        }
        if shared > 0, across > 0, a.height > 30 || b.height > 30, b.maxY > a.maxY { return .inline }
        let gap = b.minY - a.maxY
        return gap >= -height * 0.4 && gap <= line * 0.6 && across > 0 ? .below : .none
    }

    /// Continues `a` with `b`, or returns `nil` when `b` starts something new.
    private func merge(_ a: Draft, _ b: Draft, past obstacle: CGRect?) -> Draft? {
        guard a.place.heading == b.place.heading, a.place.row == b.place.row, a.place.cell == b.place.cell,
              a.place.webAreas == b.place.webAreas else { return nil }
        var result = a
        result.last = b.last
        result.context = a.context + " " + b.context
        result.path = b.path
        result.common = zip(a.common, b.path).prefix { $0 == $1 }.map(\.0)
        result.seen = a.seen || b.seen
        result.isGap = b.isGap
        result.lost = a.lost || b.lost
        result.linkOnly = a.linkOnly && b.linkOnly
        result.longestRun = max(a.longestRun, b.longestRun)
        result.cut = b.cut
        let mayMiss = mayMissBetween(a.path, b.path)
        guard let from = a.last, let to = b.last else {
            if a.isGap || b.isGap, a.path.last == b.path.last {
                result.spoiled = true
                return result
            }
            // Without a position, assume a lost piece belongs to a neighbor that reads as unfinished.
            guard a.spoiled || b.spoiled, !PassageText.endsSentence(a.text),
                  b.text.first?.isUppercase != true else { return nil }
            result.spoiled = true
            return result
        }
        let interrupted = obstacle.map { flow($0, to) == .inline } ?? false
        let step = interrupted ? .inline : flow(from, to)
        // A gap that wraps overlaps its neighbors. A tall one beside them is another part of the page.
        if (a.isGap && from.height > 60) || (b.isGap && to.height > 60),
           min(from.maxX, to.maxX) - max(from.minX, to.minX) <= 2 { return nil }
        switch step {
        case .none: return nil
        case .inline: break
        case .column:
            if a.isGap || b.isGap || mayMiss {
                result.spoiled = true
                result.lost = true
                return result
            }
            if a.spoiled || b.spoiled || a.cut { return nil }
            // In a partial read, a gap inside a sentence is probably an unread word.
            if truncated, b.text.first?.isLowercase == true, a.text.last?.isLetter == true,
               PassageText.wordCount(a.text) > 2 {
                result.spoiled = true
                return result
            }
            guard !a.linkOnly, !b.linkOnly, a.text.count + b.text.count <= 160 else { return nil }
            result.text = a.text + " | " + b.text
            return result
        case .below:
            // Stacked lines are one paragraph only if the first reads as unfinished.
            if a.place.link != b.place.link, a.linkOnly, b.linkOnly { return nil }
            let unfinished = !PassageText.endsSentence(a.text)
                && (a.text.count >= 40 || a.text.hasSuffix(",") || b.text.first?.isLowercase == true)
            guard a.spoiled || b.spoiled || unfinished else { return nil }
        }
        if a.cut {
            result.cut = true
            result.text = a.text
            result.spoiled = a.spoiled
            return result
        }
        if mayMiss { result.lost = true }
        result.spoiled = a.spoiled || b.spoiled || interrupted || mayMiss
        guard !result.spoiled else { return result }
        // A raised or lowered number: “m²” may read as “m2”, but “10²” must not become “102” or “10 2”.
        let shifted = b.text.count <= 3 && b.text.allSatisfy(\.isNumber) && to.height < from.height * 0.85
            && from.height < to.height * 1.9 && abs(to.midY - from.midY) > from.height * 0.15
        if shifted, a.text.last?.isNumber == true {
            result.spoiled = true
        } else if shifted, a.text.last?.isLetter == true {
            result.text = a.text + b.text
        } else {
            result.text = PassageText.join(a.text, b.text)
        }
        return result
    }

    // MARK: Blocks

    /// The values that a sensitive label may be naming.
    private struct Guard {
        /// Follows the text down the page. `nil` until a position is known.
        var frame: CGRect?
        /// Covers a list of values, not only the next one.
        var isLasting = true
        /// Set by a sentence, which rarely names a value. Only something like a code is withheld.
        var codesOnly = false
        var metValue = false
        var metSentence = false

        /// A clipped or unplaced element may be anywhere, so it counts as near.
        func reaches(_ next: CGRect?) -> Bool {
            guard let frame, let next, !isTiny(frame), !isTiny(next) else { return true }
            return max(frame.minY, next.minY) - min(frame.maxY, next.maxY) <= 60
        }
    }

    private mutating func assemble(_ drafts: [Draft], unclear: Set<Int>) {
        var found: [(draft: Draft, isRow: Bool)] = []
        var index = 0
        while index < drafts.count {
            let first = drafts[index]
            var end = index + 1
            if let row = first.place.row {
                while end < drafts.count, drafts[end].place.row == row { end += 1 }
                let group = Array(drafts[index..<end])
                let columns = tables.cells[row] ?? []
                if columns.count > 1, group.map(\.text.count).reduce(0, +) <= 400 {
                    found.append((Self.row(group, columns: columns, unclear: unclear), true))
                } else {
                    found += group.map { ($0, false) }
                }
            } else {
                found.append((first, false))
            }
            index = end
        }

        var privateTables = tables.withheld
        var kept: [(block: PassageBlock, draft: Draft)] = []
        var label: Guard?
        for (draft, isRow) in found {
            if draft.place.tables.contains(where: privateTables.contains)
                || draft.place.row.map(tables.withheldRows.contains) == true {
                if draft.seen { omitted = true }
                label = nil
                continue
            }
            if draft.place.tables.contains(where: tables.unread.contains)
                || draft.place.row.map(tables.unreadRows.contains) == true {
                if draft.seen { unread = true }
                label = nil
                continue
            }
            let text = draft.text.replacingOccurrences(of: #"(?<=\S) ?\[\d{1,3}\]"#, with: "", options: .regularExpression)
            // A hidden or damaged piece still says what it is about.
            let subject = draft.spoiled ? draft.context : text
            guard subject.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            // Short links are navigation. Longer ones can be headlines.
            if draft.linkOnly, max(draft.longestRun, draft.spoiled ? PassageText.wordCount(subject) : 0) < 5 { continue }
            let words = PassageText.wordCount(subject)
            let isSentence = words >= 4 && PassageText.endsSentence(subject)
            let isHeading = draft.place.heading != nil
            let isSensitive = Redaction.shouldWithholdValue(context: [subject])
            let isCode = Self.holdsCode(subject) || Self.isBareCode(subject)

            if var current = label {
                label = nil
                var isValue = false
                if current.codesOnly {
                    isValue = !isSentence && isCode
                } else if isHeading {
                    isValue = isCode
                } else if isSentence {
                    current.metSentence = true
                } else if let table = draft.place.tables.first {
                    isValue = current.reaches(draft.first)
                    if isValue { privateTables.insert(table) }
                } else if current.metSentence {
                    isValue = current.reaches(draft.first) && (words <= 6 || isCode)
                } else {
                    isValue = !current.metValue || (current.isLasting && current.reaches(draft.first))
                }
                if isValue || (isSentence && !current.codesOnly && !isHeading) {
                    current.metValue = current.metValue || isValue
                    current.frame = draft.last
                    if draft.place.table == nil { label = current }
                }
                if isValue {
                    // One label can follow another before either value.
                    if isSensitive { label = Guard(frame: draft.last) }
                    if draft.seen { omitted = true }
                    continue
                }
            }
            if isSensitive, !isRow {
                let isLabel = words <= 5 || isHeading || subject.hasSuffix(":")
                if isSentence {
                    if label == nil { label = Guard(frame: draft.last, codesOnly: true) }
                } else {
                    label = Guard(frame: draft.last, isLasting: isLabel)
                }
            }
            guard !draft.spoiled else {
                if isSensitive, draft.seen { omitted = true }
                continue
            }
            if isSensitive {
                if isRow || Self.holdsCode(text) {
                    omitted = true
                    continue
                }
                if words <= 5, !isSentence, !isHeading { continue }
            }
            if !isRow, fieldNames.contains(Self.name(text)) { continue }
            // A native title bar repeats the window's title as text. A page's own heading may match it.
            if !isWeb, !title.isEmpty, Self.name(text) == title { continue }
            guard PassageText.isShareable(text) else {
                omitted = true
                continue
            }
            let twin = kept.contains { other in
                guard other.block.text == text else { return false }
                if words >= 5 { return true }
                guard let a = other.draft.last, let b = draft.last else { return false }
                return a.intersects(b)
            }
            if twin { continue }
            if let previous = kept.last, !PassageText.isShareable(previous.block.text + "\n\n" + text) {
                kept.removeLast()
                omitted = true
                continue
            }
            var block = PassageBlock(text: text, isHeading: draft.place.heading != nil)
            if isRow, let table = draft.place.table, !draft.place.webAreas.isEmpty {
                block.table = table
                block.isTableHead = tables.heads[table] == draft.place.row
                block.lacksTableHead = !block.isTableHead
                    && !kept.contains { $0.block.table == table && $0.block.isTableHead }
            }
            kept.append((block, draft))
        }
        blocks = kept.map(\.block)
    }

    /// One line per table row. Empty cells keep their place so that values stay under their columns.
    private static func row(_ group: [Draft], columns: [Int], unclear: Set<Int>) -> Draft {
        var result = group[0]
        let texts = columns.map { cell in
            group.filter { $0.place.cell == cell }.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        result.text = texts.joined(separator: " | ").split(separator: " ").joined(separator: " ")
        result.context = group.map(\.context).joined(separator: " ")
        result.last = group.last?.last
        result.seen = group.contains(where: \.seen)
        result.linkOnly = group.allSatisfy(\.linkOnly)
        result.longestRun = group.map(\.longestRun).max() ?? 0
        result.spoiled = group.contains { draft in
            draft.spoiled || draft.cut || !columns.contains { $0 == draft.place.cell }
        } || zip(columns, texts).contains { $1.isEmpty && unclear.contains($0) }
        return result
    }

    /// Nothing but groups of digits or mixed letters and digits, such as “482 913”.
    private static func isBareCode(_ text: String) -> Bool {
        PassageText.matches(text, #"^(?=[\p{L}\-]*\p{N})[\p{L}\p{N}\-]+(?:\s+(?=[\p{L}\-]*\p{N})[\p{L}\p{N}\-]+)*$"#)
    }

    /// A long number or mixed letters and digits, other than a year or an amount.
    private static func holdsCode(_ text: String) -> Bool {
        PassageText.matches(text, #"(?<![\p{L}\p{N}$€£₺.,])(?!(?:19|20)\d{2}(?!\d))(?:\d{4,}|(?=[a-z\-]*\d)(?=[\d\-]*[a-z])[a-z\d\-]{6,})"#)
    }
}

// MARK: - Tables

/// What the structure of each table says about its rows, wherever they are on or off the screen.
private struct PassageTables {
    struct Entry {
        let element: ObservedElement
        let tables: [Int]
        let row: Int?
        let cell: Int?
        let webAreas: [Int]
        let isBarred: Bool
        let isIncomplete: Bool
    }

    /// Each row's cells, in order.
    private(set) var cells: [Int: [Int]] = [:]
    /// The row that names each table's columns.
    private(set) var heads: [Int: Int] = [:]
    /// Tables with a column, caption or label such as “Password”.
    private(set) var withheld: Set<Int> = []
    /// Rows that name something sensitive, or whose cells can't be matched to the columns.
    private(set) var withheldRows: Set<Int> = []
    /// Tables whose rows or column names were not all read.
    private(set) var unread: Set<Int> = []
    private(set) var unreadRows: Set<Int> = []

    init(_ entries: [Entry]) {
        var order: [(id: Int, webAreas: [Int])] = []
        var rows: [Int: [Int]] = [:]
        var frames: [Int: CGRect] = [:]
        var names: [Int: [String]] = [:]  // Every name and value, by row.
        var texts: [Int: [String]] = [:]  // Static text, by cell.
        var outerRows: Set<Int> = []  // Rows with another table inside.
        var damaged: Set<Int> = []  // Rows with anything redacted or, even inside a button, unread.
        for entry in entries {
            let element = entry.element
            if let frame = element.frame { frames[element.id] = frame }
            let said = [element.label, element.value].filter { !$0.isEmpty }
            if ["AXTable", "AXGrid"].contains(element.role) {
                order.append((element.id, entry.webAreas))
                if element.incompleteChildren { unread.insert(element.id) }
                if said.contains(where: Self.isLabel) { withheld.insert(element.id) }
                if let row = entry.row, !entry.isBarred { outerRows.insert(row) }
                continue
            }
            guard let table = entry.tables.last else { continue }
            if element.role == "AXRow" {
                rows[table, default: []].append(element.id)
                if element.incompleteChildren { unreadRows.insert(element.id) }
                if element.redacted { damaged.insert(element.id) }
                names[element.id] = said
                continue
            }
            guard let row = entry.row else {
                if said.contains(where: Self.isLabel) { withheld.insert(table) }
                if entry.isIncomplete, !entry.isBarred { unread.insert(table) }
                continue
            }
            names[row, default: []] += said
            if element.redacted || entry.isIncomplete { damaged.insert(row) }
            if entry.isIncomplete, !entry.isBarred { unreadRows.insert(row) }
            if element.role == "AXCell" {
                if entry.cell == nil { cells[row, default: []].append(element.id) }
            } else if element.role == "AXStaticText", let cell = entry.cell {
                texts[cell, default: []].append(element.value.isEmpty ? element.label : element.value)
            }
        }
        // Words split across runs can form a name together.
        for (row, columns) in cells { names[row, default: []] += columns.compactMap { texts[$0]?.joined(separator: " ") } }

        var previous: (id: Int, isHeadOnly: Bool, width: Int, webAreas: [Int])?
        for (table, webAreas) in order {
            let lines = rows[table] ?? []
            let widths = lines.map { cells[$0]?.count ?? 0 }
            let width = widths.max() ?? 0
            // Titles and grouped column names come before the first row with every column.
            let zone = lines.prefix((widths.firstIndex(of: width) ?? -1) + 1)
            let head = zip(lines, widths).first { $1 > 1 }?.0 ?? lines.first
            heads[table] = head
            if zone.contains(where: unreadRows.contains) { unread.insert(table) }
            if zone.contains(where: { damaged.contains($0) || Redaction.shouldWithholdValue(context: names[$0] ?? []) }) {
                withheld.insert(table)
            }
            // Some grids keep their column names in a table of their own.
            if let previous, previous.isHeadOnly, previous.width == width, previous.webAreas == webAreas {
                if withheld.contains(previous.id) { withheld.insert(table) }
                if unread.contains(previous.id) { unread.insert(table) }
            }
            previous = (table, lines.count == 1, width, webAreas)

            for (row, count) in zip(lines, widths) {
                if Redaction.shouldWithholdValue(context: names[row] ?? []) { withheldRows.insert(row) }
                // Another set of column names, or the title of a group of rows, further down.
                let filled = (cells[row] ?? []).enumerated().compactMap { column, cell in
                    texts[cell].map { (column, $0.joined(separator: " ")) }
                }
                if filled.contains(where: { ($0.0 > 0 || filled.count == 1) && Self.isSecretName($0.1) }) {
                    withheld.insert(table)
                }
                guard let head, row != head, let named = cells[head], named.count > 1, let columns = cells[row] else {
                    if width > 1, count == 0 { withheldRows.insert(row) }
                    continue
                }
                let fits = columns.count == 1
                    ? Self.spans(frames[columns[0]], frames[row] ?? frames[table])
                    : columns.count == named.count && zip(columns, named).allSatisfy { Self.lineUp(frames[$0], frames[$1]) }
                if !fits { withheldRows.insert(row) }
            }
        }
        // Beside its other cells, the one with a table inside would look blank.
        withheldRows.formUnion(outerRows.filter { (cells[$0]?.count ?? 0) > 1 })
    }

    /// A short name, as opposed to a sentence about the subject.
    private static func isLabel(_ text: String) -> Bool {
        PassageText.wordCount(text) <= 5 && Redaction.shouldWithholdValue(context: [text])
    }

    /// Narrower than `isLabel`, because cells also mention ways to pay.
    private static func isSecretName(_ text: String) -> Bool {
        PassageText.wordCount(text) <= 3 && isLabel(text) && !PassageText.matches(text, #"^credit cards?$"#)
    }

    private static func spans(_ cell: CGRect?, _ row: CGRect?) -> Bool {
        guard let cell, let row else { return false }
        return cell.width >= row.width * 0.9
    }

    /// Whether a cell sits under its column's name. Clipped or unknown frames can't tell.
    private static func lineUp(_ cell: CGRect?, _ name: CGRect?) -> Bool {
        guard let cell, let name, cell.width > 2, name.width > 2 else { return true }
        let shared = min(cell.maxX, name.maxX) - max(cell.minX, name.minX)
        return shared >= min(cell.width, name.width) / 2
    }
}

// MARK: - Relevance

/// The operator's own words, minus those that describe the request rather than its subject.
private struct PassageTopic {
    let words: Set<String>
    /// The goal points at whatever is showing, such as “summarize this”.
    let pointsAtPage: Bool

    private static let filler: Set<String> = Set("""
        a an the this that these those it its i me my we our you your is are was were be been do does did done has have \
        had can could would should will may might please want need like let us of by to for from in into onto on at with \
        within without and or but not as if so than then there here what which who whom whose when where why how about \
        all any some each every more most much many just only also very no yes up out over under between \
        copy paste put get give take make create draft write rewrite prepare build add insert use using find show tell \
        read extract pull grab collect summarize summarise summary compare comparison explain describe turn change \
        convert send share shorten short shorter brief briefly concise clear simple new key main important relevant \
        visible current open showing shown point points fact facts finding findings takeaway takeaways highlight \
        highlights detail details evidence information info source text passage content contents section paragraph \
        sentence statement article page webpage web website site browser tab app window screen document \
        slide slides deck presentation keynote title headline subtitle caption metric credit layout note notes bullet \
        bullets audience executive executives
        """.split(whereSeparator: \.isWhitespace).map { stem(String($0)) })

    init(goal: String, app: String) {
        let raw = Self.tokens(goal)
        words = Set(raw).subtracting(Self.filler).subtracting(Self.tokens(app))
        pointsAtPage = PassageText.matches(
            goal, #"\b(this|here|visible|showing|on (?:the )?screen|(?:the|current|open) (?:web ?)?page)\b"#)
    }

    static func tokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
            .flatMap { text[$0].split { !$0.isLetter && !$0.isNumber } }
            .map { stem(String($0)) }
            .filter { $0.count > 1 || $0.first?.isNumber == true || $0.first?.isASCII == false }
    }

    /// Enough to match “prices” with “pricing”. A wrong match only affects what is offered for review.
    static func stem(_ word: String) -> String {
        var word = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        guard word.count > 3, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return word }
        if word.hasSuffix("ies"), word.count > 4 { return word.dropLast(3) + "y" }
        if word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
        for ending in ["ing", "ed"] where word.hasSuffix(ending) && word.count - ending.count >= 3 {
            word.removeLast(ending.count)
            if word.count > 3, word.last == word.dropLast().last, word.last != "s", word.last != "l" { word.removeLast() }
            return word
        }
        if word.hasSuffix("e"), word.count > 3 { word.removeLast() }
        return word
    }
}

/// Chooses whole blocks, or whole consecutive sentences of a long one, and keeps source order.
private struct PassageExcerpt {
    private(set) var text = ""
    /// Text that belonged here didn't fit, or a table's column names are missing.
    private(set) var shortened = false

    private static let separator = "\n\n"
    private static let qualifier =
        #"^(?:however|but|yet|although|though|except|excluding|unless|only|instead|nevertheless|by contrast|in contrast|on the other hand|that said)\b"#
    private static let backReference = #"^(?:this|these|that|those|it|they|its|their|such)\b"#

    init(_ blocks: [PassageBlock], topic: PassageTopic, title: String, limit: Int) throws {
        let tokens = blocks.map { Set(PassageTopic.tokens($0.text)) }
        let hits = tokens.map(topic.words.intersection)
        let general = hits.allSatisfy(\.isEmpty)
        // The title only shows that the goal is about this page. It is never quoted.
        guard !general || topic.words.isEmpty || topic.pointsAtPage
                || !topic.words.isDisjoint(with: PassageTopic.tokens(title)) else {
            throw VisiblePassageError.noMatch
        }

        var headings = [Int?](repeating: nil, count: blocks.count)
        var latest: Int?
        for index in blocks.indices {
            // Levels aren't reported, so a heading is never treated as part of the one before it.
            if blocks[index].isHeading { latest = index } else { headings[index] = latest }
        }

        var order: [Int]
        if general {
            let start = blocks.indices.first { index in
                let block = blocks[index]
                if block.isHeading { return index + 1 < blocks.count && !blocks[index + 1].isHeading }
                let words = PassageText.wordCount(block.text)
                return block.table != nil || words >= 8 || (words >= 4 && PassageText.endsSentence(block.text))
            }
            order = Array(blocks.indices.suffix(from: start ?? 0))
        } else {
            // A word found everywhere says little about where to look.
            var spread: [String: Int] = [:]
            for word in hits.joined() { spread[word, default: 0] += 1 }
            func weight(_ words: Set<String>) -> Double {
                words.reduce(0) { $0 + 1 / (1 + log(Double(spread[$1] ?? 1))) }
            }
            let scores = blocks.indices.map { index in
                weight(hits[index]) + (headings[index].map { weight(hits[$0].subtracting(hits[index])) } ?? 0) / 2
            }
            let floor = (scores.max() ?? 0) / 4
            order = blocks.indices.filter { scores[$0] > 0 && scores[$0] >= floor }
                .sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        }

        var chosen: [Int: String] = [:]
        func room(adding extra: [Int]) -> Int {
            let texts = chosen.values.map(\.count) + extra.map { blocks[$0].text.count }
            return limit - texts.reduce(0, +) - texts.count * Self.separator.count
        }
        for index in order where chosen[index] == nil {
            let context = Self.context(of: index, in: blocks, headings: headings).filter { chosen[$0] == nil }
            if room(adding: context + [index]) >= -Self.separator.count {
                for item in context + [index] { chosen[item] = blocks[item].text }
                continue
            }
            shortened = true
            let space = room(adding: context)
            if space >= 160, blocks[index].table == nil,
               let part = Self.sentences(of: blocks[index].text, matching: topic.words, limit: space) {
                for item in context { chosen[item] = blocks[item].text }
                chosen[index] = part
            }
            // A general draft reads from the top, so it ends where the space does.
            if general { break }
        }
        if chosen.keys.contains(where: { blocks[$0].lacksTableHead }) { shortened = true }
        text = chosen.sorted { $0.key < $1.key }.map(\.value).joined(separator: Self.separator)
    }

    /// Blocks without which this one could mislead: its heading, its column names, the other half
    /// of a label and value, a footnote, and a neighbor that qualifies it.
    private static func context(of index: Int, in blocks: [PassageBlock], headings: [Int?]) -> [Int] {
        var context: Set<Int> = []
        let block = blocks[index]
        if let heading = headings[index] { context.insert(heading) }
        if let table = block.table, !block.isTableHead,
           let head = blocks.firstIndex(where: { $0.table == table && $0.isTableHead }) { context.insert(head) }

        func isFragment(_ block: PassageBlock) -> Bool {
            block.table == nil && !block.text.contains(" | ")
                && !PassageText.endsSentence(block.text) && PassageText.wordCount(block.text) <= 6
        }
        // “$20 a month” completes the label before it, while “Island plan” needs what follows.
        let isFigure = !block.isHeading && isFragment(block) && PassageText.matches(block.text, #"^[^\p{L}]*\d"#)
        if index + 1 < blocks.count {
            let next = blocks[index + 1]
            if block.isHeading || block.isTableHead || (isFragment(block) && !isFigure)
                || PassageText.matches(next.text, qualifier) {
                if !next.isHeading { context.insert(index + 1) }
            }
        }
        if index > 0, !block.isHeading {
            if isFigure || PassageText.matches(block.text, qualifier)
                || PassageText.matches(block.text, backReference) { context.insert(index - 1) }
        }
        for mark in ["*", "†", "‡"] where block.text.contains(mark) && !block.text.hasPrefix(mark) {
            if let note = blocks.firstIndex(where: { $0.text.hasPrefix(mark) }) { context.insert(note) }
        }
        context.remove(index)
        return context.sorted()
    }

    /// The best run of consecutive sentences that fits, copied exactly.
    private static func sentences(of text: String, matching words: Set<String>, limit: Int) -> String? {
        let ranges = PassageText.sentences(text)
        guard !ranges.isEmpty else { return nil }
        func trimmed(_ first: Int, _ last: Int) -> String {
            text[ranges[first].lowerBound..<ranges[last].upperBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let scores = ranges.map { words.intersection(PassageTopic.tokens(String(text[$0]))).count }
        let best = scores.max() ?? 0
        guard var first = scores.firstIndex(of: best) else { return nil }
        var last = first
        while first > 0, PassageText.matches(trimmed(first, first), qualifier + "|" + backReference) { first -= 1 }
        guard trimmed(first, last).count <= limit else { return nil }
        while last + 1 < ranges.count, trimmed(first, last + 1).count <= limit { last += 1 }
        while first > 0, trimmed(first - 1, last).count <= limit { first -= 1 }
        // Don't stop right before a sentence that takes the claim back.
        while last + 1 < ranges.count, PassageText.matches(trimmed(last + 1, last + 1), qualifier) {
            guard last > first else { return nil }
            last -= 1
        }
        return trimmed(first, last)
    }
}
