import Foundation

/// One local search in the first app of an existing observation. Choosing a
/// page authorizes scrolling it only. A transfer still needs its own review.
public struct PageSearch: Sendable {
    public static let maxScrolls = 6
    public let frameID: UUID
    public let topic: String
    public let page: ReadingPage
    public let app: String

    public init(topic: String, in frame: WorkspaceFrame, page: ReadingPage? = nil) throws {
        let query = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try PageTopic(query)
        guard (1...2).contains(frame.windows.count), let first = frame.windows.first,
              !first.webContentMissing else { throw VisiblePassageError.webContentMissing }
        let choices = first.readingPages
        guard let chosen = page ?? (!first.needsPageChoice && choices.count == 1 ? choices.first : nil),
              choices.contains(chosen) else { throw PageSearchError.choosePage }
        _ = try first.readingPage(chosen, forScrolling: true)
        self.frameID = frame.id
        self.topic = query
        self.app = first.appName
        self.page = chosen
    }
}

public struct PageSearchResult: Sendable {
    public let frame: WorkspaceFrame
    public let page: ReadingPage
    public let passage: VisiblePassage
    public let scrolls: Int

    public init(frame: WorkspaceFrame, page: ReadingPage, passage: VisiblePassage, scrolls: Int) {
        self.frame = frame
        self.page = page
        self.passage = passage
        self.scrolls = scrolls
    }
}

public protocol PageSearching: WindowDriving {
    func findPassage(_ search: PageSearch,
                     progress: @escaping @Sendable (Int) async -> Void) async throws -> PageSearchResult
}

enum PageSearchError: Error, Equatable, LocalizedError {
    case choosePage, clipped, exhausted, stationary, timeout

    var errorDescription: String? {
        switch self {
        case .choosePage: "Choose one readable page by title. Try closing other panes if their titles are missing or identical."
        case .clipped: "Bring the whole embedded page into view before searching it."
        case .exhausted: "No reliable match in the readable parts of this page. In Apps, choose Read again before trying a different topic or section."
        case .stationary: "The page didn’t move as expected. Check the current view and read again."
        case .timeout: "The page took too long to settle. Check the current view and read again."
        }
    }
}

/// Offscreen names are only local hints for AXScrollToVisible. The only
/// evidence we can return comes from VisiblePassage on a fresh viewport.
struct PageSearchView {
    struct Hint: Equatable {
        let id: Int
        let text: String
        let frame: CGRect
        let heading: String?
        var precedesTable = false
    }
    let page: ReadingPage
    let report: WindowReport
    let viewport: CGRect
    let hints: [Hint]
    private let query: String
    private let matcher: PageTopic

    init(_ host: WindowReport, page: ReadingPage, query: String, matcher: PageTopic) throws {
        let report = try host.readingPage(page, forScrolling: true)
        guard let window = report.elements.first?.frame,
              let area = report.elements.first(where: { $0.role == "AXWebArea" })?.frame
        else { throw WindowOperationError.stale }
        let viewport = window.intersection(area)
        guard !viewport.isEmpty, viewport.isFiniteRect,
              !report.elements.contains(where: { row in
                  guard ["AXSheet", "AXDrawer", "AXMenu", "AXDialog", "AXPopover"].contains(row.role)
                        || row.subrole.contains("Dialog") || row.subrole.contains("Alert") else { return false }
                  guard let frame = row.frame else { return true }
                  let cover = frame.intersection(viewport)
                  guard cover.width > 2, cover.height > 2 else { return false }
                  // The projection also uses popovers for the geometry of
                  // child frames. Small overlays mask only the text they cover.
                  return ["AXSheet", "AXDrawer", "AXMenu", "AXDialog"].contains(row.role)
                      || row.subrole.contains("Dialog")
                      || cover.width * cover.height > viewport.width * viewport.height / 2
              }) else { throw WindowOperationError.busy }
        self.report = report
        self.matcher = matcher
        self.viewport = viewport
        self.page = page
        self.query = query

        // Work with the host indices, never ids from the renumbered subtree.
        var included = Set([page.id])
        var hints: [Hint] = []
        var headings: Set<Int> = []
        var heading: String?
        var mains: [Int] = []
        var mainByID: [Int: Int] = [:]
        for row in host.elements {
            guard let parent = row.parentID, included.contains(parent), !row.redacted, !row.editable,
                  !row.subrole.contains("Secure"), !row.subrole.contains("Dialog"),
                  !row.subrole.contains("Alert"), !row.subrole.contains("Math"),
                  !["AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkContentInfo", "AXLandmarkSearch",
                    "AXDeleteStyleGroup", "AXCodeStyleGroup"].contains(row.subrole),
                  !Redaction.shouldWithholdValue(context: [row.label]) else { continue }
            mainByID[row.id] = mainByID[parent]
            if row.subrole == "AXLandmarkMain", row.frame?.intersects(viewport) != false {
                mains.append(row.id)
                mainByID[row.id] = row.id
                heading = nil
            }
            if row.subrole == "AXLandmarkComplementary" {
                guard let id = mainByID[parent], let main = host.elements.first(where: { $0.id == id })?.frame,
                      let bounds = row.frame, main.width > 0, main.intersection(bounds).width >= 0.8 * main.width
                else { continue }
            }
            switch row.role {
            case "AXGroup", "AXHeading", "AXList", "AXListItem", "AXTable", "AXRow", "AXCell",
                 "AXGrid", "AXArticle", "AXSection":
                included.insert(row.id)
                // Web views often expose table geometry before the cells.
                // Reveal its caption to give the reader a chance to read
                // the header and the rows together.
                if ["AXTable", "AXGrid"].contains(row.role), !hints.isEmpty {
                    hints[hints.count - 1].precedesTable = true
                }
                if row.role == "AXHeading" {
                    heading = row.label
                    headings.insert(row.id)
                }
            case "AXStaticText":
                let text = row.value.isEmpty ? row.label : row.value
                guard !row.incompleteChildren, !text.isEmpty,
                      !Redaction.shouldWithholdValue(context: [text]),
                      row.actions.contains("AXScrollToVisible"), !row.actions.contains("AXPress"),
                      let bounds = row.frame, bounds.isFiniteRect, !bounds.isEmpty,
                      bounds.maxX > viewport.minX, bounds.minX < viewport.maxX else { continue }
                if headings.contains(parent) { heading = text }
                hints.append(Hint(id: row.id, text: text, frame: bounds, heading: heading))
            default: break
            }
        }
        self.hints = mains.count == 1 ? hints.filter { mainByID[$0.id] == mains.first } : hints
    }

    /// Do the more expensive paragraph and table work only after motion stops.
    func match() throws -> VisiblePassage? {
        do {
            let passage = try VisiblePassage.extract(from: report, goal: query)
            return matcher.matches(passage) ? passage : nil
        } catch let error as VisiblePassageError {
            switch error {
            case .noMatch, .noText, .incomplete, .withheld: return nil
            case .webContentMissing, .ambiguousPage: throw error
            }
        }
    }

    /// Do not reuse a hint after a jump. If the page exposes only part of
    /// the document, explore further down using the next text as a landmark.
    func next(excluding tried: Set<Int>) -> Hint? {
        let candidates = hints.filter { hint in
            let frame = hint.frame
            guard !tried.contains(hint.id), frame.width > 2 else { return false }
            if frame.height <= 2 {
                return abs(frame.midY - viewport.minY) <= 2 || abs(frame.midY - viewport.maxY) <= 2
            }
            return frame.minY < viewport.minY - 1 || frame.maxY > viewport.maxY + 1
        }
        var best: Hint?
        var score = 0
        for hint in candidates {
            let relevance = matcher.score(hint.text, under: hint.heading)
            if relevance > score {
                score = relevance
                best = hint
            }
        }
        if let best { return best }
        // AX can clamp a scrolled-out paragraph to a one-point strip. Prefer
        // the next distinct paragraph instead of issuing a global wheel event.
        guard report.truncated || hints.contains(where: { matcher.score($0.text) > 0 }) else { return nil }
        let below = candidates.filter { $0.frame.minY >= viewport.maxY - 2 }
        return below.first(where: \.precedesTable) ?? below.first
    }

    func sameView(as other: Self) -> Bool {
        guard viewport == other.viewport, report.truncated == other.report.truncated,
              report.elements.count == other.report.elements.count else { return false }
        return zip(report.elements, other.report.elements).allSatisfy { left, right in
            if left == right { return true }
            // Tolerate a ticking counter outside the viewport. All geometry,
            // the visible content and the shape of the tree must still match.
            guard left.role == "AXStaticText", right.role == left.role, left.subrole == right.subrole,
                  let bounds = left.frame, bounds == right.frame, !bounds.intersects(viewport),
                  left.parentID == right.parentID, left.id == right.id, left.actions == right.actions,
                  !left.redacted, !right.redacted, !left.editable, !right.editable,
                  !left.incompleteChildren, !right.incompleteChildren else { return false }
            return true
        }
    }
}

private extension CGRect {
    var isFiniteRect: Bool {
        minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite
    }
}
