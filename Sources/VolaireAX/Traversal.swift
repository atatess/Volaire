import CoreGraphics

struct ReadLimits: Sendable {
    var maxElements = 500
    var maxVisited = 1500
    var maxDepth = 40
    var maxChildren = 100
    // Long documents frequently flatten every paragraph into one sibling
    // list. Retain the prefix (including labels above the viewport) without
    // expanding the budgets for native controls, rows or total reads.
    func childLimit(role: String, insidePage: Bool) -> Int {
        if role == "AXWebArea" || (insidePage && ["AXGroup", "AXSection", "AXArticle"].contains(role)) {
            return max(maxChildren, min(450, maxElements))
        }
        return maxChildren
    }
    var maxLabel = 200
    var maxValue = 500
    var maxSelection = 4000
    var maxActions = 8
    /// Stop after this many consecutive unanswered elements.
    var maxTimeouts = 3
    var messagingTimeout: Float = 0.5
    var deadline: Duration = .seconds(4)
}

/// Unredacted attributes. Never leaves the module.
struct RawElement: Sendable {
    var role = ""
    var subrole = ""
    var title = ""
    var description = ""
    var titleElementText = ""
    var placeholder = ""
    var help = ""
    var identifier = ""
    var value = ""
    var valueWasCut = false
    var hasChildren = false
    var selectedText = ""
    var enabled = true
    var selected = false
    var focused = false
    var editable = false
    var protected = false
    /// A descriptive or content attribute failed to read, as opposed to being absent.
    var readFailed = false
    var actions: [String] = []
    var frame: CGRect?
    var toolbarMetadataOnly = false
}

enum NodeReading<Node> {
    case element(RawElement, children: [Node], selectedChildren: [Node], omittedChildren: Bool)
    /// A secure or protected element. Its content was not read and its subtree is skipped.
    case secure
    case unreadable
    case timedOut
}

protocol TreeSource {
    associatedtype Node: Hashable
    func read(_ node: Node) -> NodeReading<Node>
    func read(_ node: Node, insidePage: Bool) -> NodeReading<Node>
}

extension TreeSource {
    func read(_ node: Node, insidePage: Bool) -> NodeReading<Node> { read(node) }
}

struct TraversalResult {
    var elements: [ObservedElement]
    var truncated: Bool
    var hasWebArea: Bool
    /// An outermost web area had nothing with text under it.
    var hasEmptyWebArea: Bool
    var hasProtectedContent = false

    func isWebContentMissing(browser: Bool) -> Bool {
        hasEmptyWebArea || (browser && !hasWebArea)
    }
}

enum Traversal {
    private struct Visited {
        var raw: RawElement
        var reported: Bool
        var children: [Int] = []
        var incomplete = false
        var viewport: CGRect?
    }

    /// Visit visible branches first. Give embedded pages priority over
    /// their host's sidebars. Output is still in document order.
    static func run<Source: TreeSource>(
        root: Source.Node,
        source: Source,
        limits: ReadLimits,
        onReported: ((Source.Node, RawElement, ObservedElement) -> Void)? = nil,
        shouldStop: () -> Bool
    ) -> TraversalResult {
        typealias Request = (node: Source.Node, depth: Int, parent: Int?, webDepth: Int)
        var queue: [Request] = [(root, 0, nil, 0)]
        var embedded: [Request] = []
        var outside: [Request] = []
        var nextOutside = 0
        var nextEmbedded = 0
        var head = 0
        var seen: Set<Source.Node> = [root]
        var selected: Set<Source.Node> = []
        var tree: [Visited] = []
        var references: [Source.Node] = []
        var reportedCount = 0
        var visited = 0
        var timeouts = 0
        var truncated = false
        var protectedContent = false

        while head < queue.count || nextEmbedded < embedded.count || nextOutside < outside.count {
            if reportedCount >= limits.maxElements || visited >= limits.maxVisited || shouldStop() {
                truncated = true
                break
            }
            // Give a large embedded document at most three consecutive
            // reads while there are still items in the outer document.
            let request: Request
            if nextEmbedded < embedded.count && (head == queue.count || visited % 4 != 3) {
                request = embedded[nextEmbedded]
                nextEmbedded += 1
            } else if head < queue.count {
                request = queue[head]
                head += 1
            } else {
                request = outside[nextOutside]
                nextOutside += 1
            }
            let (node, depth, parent, webDepth) = request
            visited += 1

            switch source.read(node, insidePage: webDepth > 0) {
            case .secure:
                protectedContent = true
                timeouts = 0
            case .unreadable:
                if let parent { tree[parent].incomplete = true }
                truncated = true
                timeouts = 0
            case .timedOut:
                if let parent { tree[parent].incomplete = true }
                truncated = true
                timeouts += 1
            case .element(var raw, let children, let selectedChildren, let omittedChildren):
                timeouts = 0
                // Defense in depth: the source should already have refused these.
                if Redaction.isSecure(role: raw.role, subrole: raw.subrole, protected: raw.protected) { protectedContent = true; continue }
                if selected.contains(node) { raw.selected = true }
                selected.formUnion(selectedChildren)

                let index = tree.count
                let reported = parent == nil || !isStructuralNoise(raw)
                var viewport = parent.flatMap { tree[$0].viewport }
                if let frame = raw.frame, ["AXWindow", "AXScrollArea", "AXWebArea"].contains(raw.role) {
                    viewport = viewport?.intersection(frame) ?? frame
                }
                tree.append(Visited(raw: raw, reported: reported, viewport: viewport))
                if onReported != nil { references.append(node) }
                if let parent { tree[parent].children.append(index) }
                if reported { reportedCount += 1 }
                if raw.readFailed {
                    truncated = true
                    // A failed run may have no bounds. Preserve the gap even
                    // when a reader can't estimate how many words are missing.
                    if raw.role == "AXStaticText" && raw.value.isEmpty && raw.title.isEmpty
                        && raw.description.isEmpty && raw.titleElementText.isEmpty {
                        tree[index].incomplete = true
                    }
                }
                // A withheld field's children can repeat its content.
                if isWithheld(raw) { continue }

                let limit = limits.childLimit(role: raw.role, insidePage: webDepth > 0)
                if omittedChildren || children.count > limit {
                    truncated = true
                    tree[index].incomplete = true
                }
                if depth >= limits.maxDepth {
                    if !children.isEmpty { truncated = true; tree[index].incomplete = true }
                    continue
                }
                let nested = webDepth + (raw.role == "AXWebArea" ? 1 : 0)
                // Some web engines clamp scrolled-out descendants to a
                // one-point strip at the viewport edge.
                let visible = viewport?.isEmpty == false && raw.frame.map { rect in
                    let shown = viewport?.intersection(rect) ?? rect
                    return shown.height > 2 && shown.width > 2
                } != false
                for child in children.prefix(limit) where seen.insert(child).inserted {
                    let request: Request = (child, depth + 1, index, nested)
                    if nested > 1 && visible { embedded.append(request) }
                    else if nested == 1 && !visible && viewport != nil { outside.append(request) }
                    else { queue.append(request) }
                }
            }
            if timeouts >= limits.maxTimeouts { break }
        }

        for item in queue.dropFirst(head) + embedded.dropFirst(nextEmbedded) + outside.dropFirst(nextOutside) {
            if let parent = item.parent { tree[parent].incomplete = true }
        }
        // Do not collapse an unread inline span into its surrounding words.
        // When the report is full, flag the nearest reported ancestor instead.
        for index in tree.indices.reversed() {
            if tree[index].children.contains(where: { tree[$0].incomplete && !tree[$0].reported }) {
                tree[index].incomplete = true
            }
            if tree[index].incomplete && !tree[index].reported && reportedCount < limits.maxElements {
                tree[index].reported = true
                reportedCount += 1
            }
        }

        // With space left after marking missing runs, retain the boundaries of
        // complete paragraphs under a partial container. Otherwise an inline
        // link can end up attached to a different paragraph.
        for index in tree.indices where tree[index].incomplete && reportedCount < limits.maxElements {
            for child in tree[index].children where !tree[child].reported && !tree[child].children.isEmpty {
                tree[child].reported = true
                reportedCount += 1
                if reportedCount == limits.maxElements { break }
            }
        }

        // A web area repeats the selection of a field inside it, including one that must stay withheld.
        let sensitiveSelection = tree.contains {
            isWithheld($0.raw) && ($0.raw.focused || !$0.raw.selectedText.isEmpty)
        }

        // The root, if readable, is always the first node.
        var elements: [ObservedElement] = []
        elements.reserveCapacity(reportedCount)
        var stack: [(index: Int, parentID: Int?, depth: Int)] = tree.isEmpty ? [] : [(0, nil, 0)]
        while let next = stack.popLast() {
            var parentID = next.parentID
            var depth = next.depth
            if tree[next.index].reported {
                let id = elements.count
                let raw = tree[next.index].raw
                let observed = observe(
                    raw, id: id, parentID: parentID, depth: depth, limits: limits,
                    withholdSelection: sensitiveSelection && ["AXWebArea", "AXStaticText"].contains(raw.role),
                    incompleteChildren: tree[next.index].incomplete)
                elements.append(observed)
                onReported?(references[next.index], raw, observed)
                parentID = id
                depth += 1
            }
            for child in tree[next.index].children.reversed() {
                stack.append((child, parentID, depth))
            }
        }
        // Parents precede children, so one pass can assign each node its outermost web area.
        var webArea = [Int?](repeating: nil, count: tree.count)
        var webAreas: Set<Int> = []
        var filled: Set<Int> = []
        for (index, visited) in tree.enumerated() {
            let raw = visited.raw
            if let area = webArea[index],
                [raw.title, raw.description, raw.titleElementText, raw.value].contains(where: { !$0.isEmpty })
            {
                filled.insert(area)
            } else if webArea[index] == nil, raw.role == "AXWebArea" {
                webAreas.insert(index)
            }
            let area = webArea[index] ?? (raw.role == "AXWebArea" ? index : nil)
            for child in visited.children { webArea[child] = area }
        }
        return TraversalResult(
            elements: elements, truncated: truncated, hasWebArea: !webAreas.isEmpty,
            hasEmptyWebArea: !webAreas.isSubset(of: filled), hasProtectedContent: protectedContent)
    }

    /// True for a field whose value and selection must not be shown.
    static func isWithheld(_ raw: RawElement) -> Bool {
        // Unread metadata could have named the field sensitive, so fail closed.
        if raw.readFailed, Redaction.fieldRoles.contains(raw.role) { return true }
        return (Redaction.textRoles.contains(raw.role) || raw.editable) && Redaction.shouldWithholdValue(context: [
            raw.title, raw.description, raw.titleElementText, raw.placeholder, raw.help, raw.identifier,
        ])
    }

    /// Anonymous layout containers are dropped and their children move up a level.
    static func isStructuralNoise(_ raw: RawElement) -> Bool {
        guard raw.role == "AXGroup" || raw.role == "AXUnknown" else { return false }
        let ambient: Set<String> = ["AXShowMenu", "AXScrollToVisible"]
        return raw.subrole.isEmpty && !raw.selected && !raw.focused && !raw.editable
            && raw.actions.allSatisfy(ambient.contains)
            && [raw.title, raw.description, raw.titleElementText, raw.value].allSatisfy(\.isEmpty)
    }

    static func observe(
        _ raw: RawElement, id: Int, parentID: Int?, depth: Int, limits: ReadLimits,
        withholdSelection: Bool = false, incompleteChildren: Bool = false
    ) -> ObservedElement {
        let withhold = isWithheld(raw)

        let labelSource = [raw.title, raw.description, raw.titleElementText, raw.placeholder, raw.help]
            .first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        let label = Redaction.clean(labelSource, limit: limits.maxLabel)

        let value: (text: String, redacted: Bool) =
            withhold
            ? (raw.value.isEmpty ? "" : Redaction.withheld, !raw.value.isEmpty)
            : Redaction.clean(raw.value, limit: limits.maxValue, inputWasCut: raw.valueWasCut)
        let selection: (text: String, redacted: Bool) =
            withhold || withholdSelection
            ? ("", !raw.selectedText.isEmpty)
            : Redaction.clean(raw.selectedText, limit: limits.maxSelection)

        return ObservedElement(
            id: id,
            role: raw.role,
            label: label.text,
            value: value.text,
            enabled: raw.enabled,
            // Custom actions carry free text, so only standard names are reported.
            actions: Array(raw.actions.filter { $0.hasPrefix("AX") }.prefix(limits.maxActions)),
            subrole: raw.subrole,
            parentID: parentID,
            depth: depth,
            editable: raw.editable,
            selected: raw.selected,
            focused: raw.focused,
            selectedText: selection.text,
            frame: raw.frame,
            valueRedacted: value.redacted,
            labelRedacted: label.redacted,
            selectionRedacted: selection.redacted, incompleteChildren: incompleteChildren
        )
    }
}
