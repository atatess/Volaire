import Foundation

/// A choice within one observation. Sharing the title requires explicit inclusion.
public struct ReadingPage: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
}

extension WindowReport {
    public var needsPageChoice: Bool {
        elements.lazy.filter { row in
            guard row.role == "AXWebArea" else { return false }
            guard let frame = row.frame, let window = elements.first?.frame else { return true }
            let visible = frame.intersection(window)
            return visible.width >= 40 && visible.height >= 40
        }.prefix(2).count == 2
    }

    /// Never choose between an embedded page, its host, and sibling frames by relevance.
    /// A selected page never includes text from a child page, even an ad or
    /// player that appeared after the document first became readable.
    public var readingPages: [ReadingPage] {
        guard !webContentMissing else { return [] }
        let pages = elements.filter { $0.role == "AXWebArea" }
        return pages.compactMap { row in
            guard !row.redacted, !row.label.isEmpty, !row.label.hasSuffix("…"),
                  !Redaction.isPrivateWindow(title: row.label, browser: true),
                  !row.label.unicodeScalars.contains(where: {
                      $0.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains($0)
                          || CharacterSet.newlines.contains($0)
                  }),
                  !Redaction.shouldWithholdValue(context: [row.label]),
                  pages.filter({ SequencePrompt.key($0.label) == SequencePrompt.key(row.label) }).count == 1,
                  let bounds = row.frame, let window = elements.first?.frame,
                  bounds.intersection(window).width >= 40, bounds.intersection(window).height >= 40
            else { return nil }
            return ReadingPage(id: row.id, title: row.label)
        }
    }

    public func readingPage(_ page: ReadingPage?, forScrolling: Bool = false) throws -> WindowReport {
        guard needsPageChoice || page != nil else { return self }
        if page == nil { throw VisiblePassageError.ambiguousPage }
        guard let page, readingPages.contains(page), let root = elements.first, root.role == "AXWindow",
              var clip = root.frame, !clip.isEmpty, let area = elements.first(where: { $0.id == page.id })
        else { throw WindowOperationError.ambiguous }
        var parent = area.parentID
        var seen = Set<Int>()
        var embedded = false
        while let id = parent, id != root.id {
            guard seen.insert(id).inserted, let row = elements.first(where: { $0.id == id }),
                  !row.editable, !Redaction.fieldRoles.contains(row.role),
                  !["AXDialog", "AXSheet", "AXDrawer"].contains(row.role),
                  !Redaction.shouldWithholdValue(context: [row.label]) else { throw WindowOperationError.stale }
            if ["AXScrollArea", "AXWebArea"].contains(row.role) {
                if row.role == "AXWebArea" { embedded = true }
                guard let bounds = row.frame else { throw WindowOperationError.stale }
                clip = clip.intersection(bounds)
            }
            parent = row.parentID
        }
        guard parent == root.id, let window = root.frame else { throw WindowOperationError.stale }
        for row in elements where row.role == "AXToolbar" {
            guard let bar = row.frame, bar.width >= window.width / 2, bar.intersects(clip) else { continue }
            let top = bar.midY < window.midY ? bar.maxY : window.minY
            let bottom = bar.midY < window.midY ? window.maxY : bar.minY
            guard bottom > top else { throw WindowOperationError.stale }
            clip = clip.intersection(CGRect(x: window.minX, y: top, width: window.width, height: bottom - top))
        }
        guard !clip.isEmpty, let frame = area.frame else { throw WindowOperationError.stale }
        let viewport = clip.intersection(frame)
        guard viewport.width >= 40, viewport.height >= 40 else { throw WindowOperationError.stale }
        // A reveal in a clipped frame can scroll the surrounding page as well.
        if forScrolling && embedded && !clip.contains(frame) { throw PageSearchError.clipped }

        // Keep the window bounds, discard everything outside the chosen subtree.
        var rows = [ObservedElement(id: 0, role: root.role, label: "", value: "", enabled: root.enabled,
                                    actions: [], subrole: root.subrole, frame: clip)]
        var indices: [Int: Int] = [:]
        for row in elements {
            if row.role == "AXWebArea", row.id != area.id { continue }
            guard let parentID = row.id == area.id ? 0 : row.parentID.flatMap({ indices[$0] }) else { continue }
            indices[row.id] = rows.count
            rows.append(ObservedElement(id: rows.count, role: row.role, label: row.label, value: row.value,
                enabled: row.enabled, actions: row.actions, subrole: row.subrole, parentID: parentID,
                depth: rows[parentID].depth + 1, editable: row.editable, selected: row.selected,
                focused: row.focused, frame: row.frame, valueRedacted: row.valueRedacted,
                labelRedacted: row.labelRedacted, selectionRedacted: row.selectionRedacted, incompleteChildren: row.incompleteChildren))
        }
        // Keep only the geometry of overlays outside the chosen page. This
        // lets the passage reader reject covered text without importing any
        // label, value or selection from another document.
        for row in elements where indices[row.id] == nil && !seen.contains(row.id) {
            let overlay = ["AXDialog", "AXSheet", "AXDrawer", "AXPopover", "AXMenu", "AXWebArea"].contains(row.role)
                || ["AXApplicationDialog", "AXApplicationAlertDialog", "AXSystemDialog"].contains(row.subrole)
                || (["AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkContentInfo"].contains(row.subrole)
                    && (row.frame?.height ?? 0) < 160)
            guard overlay else { continue }
            guard let bounds = row.frame else { throw WindowOperationError.stale }
            let intersection = bounds.intersection(viewport)
            guard intersection.width > 2, intersection.height > 2 else { continue }
            rows.append(ObservedElement(id: rows.count, role: "AXPopover", label: "", value: "",
                                        enabled: false, actions: [], parentID: 0, depth: 1, frame: intersection))
        }
        return WindowReport(appName: appName, windowTitle: page.title, elements: rows,
                            truncated: truncated, capturedAt: capturedAt)
    }
}
