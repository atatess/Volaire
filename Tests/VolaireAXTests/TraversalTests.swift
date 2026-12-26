import CoreGraphics
import Testing

@testable import VolaireAX

private struct SyntheticTree: TreeSource {
    var nodes: [Int: NodeReading<Int>]

    func read(_ node: Int) -> NodeReading<Int> { nodes[node] ?? .unreadable }
}

private func node(
    _ role: String = "AXButton", title: String = "", value: String = "", children: [Int] = [],
    selectedChildren: [Int] = [], omitted: Bool = false, configure: (inout RawElement) -> Void = { _ in }
) -> NodeReading<Int> {
    var raw = RawElement(role: role, title: title, value: value)
    configure(&raw)
    return .element(raw, children: children, selectedChildren: selectedChildren, omittedChildren: omitted)
}

private func run(
    _ nodes: [Int: NodeReading<Int>], limits: ReadLimits = ReadLimits(), shouldStop: () -> Bool = { false }
) -> TraversalResult {
    Traversal.run(root: 0, source: SyntheticTree(nodes: nodes), limits: limits, shouldStop: shouldStop)
}

@Suite struct TraversalTests {
    @Test func keepsContextAboveALongListOfParagraphs() throws {
        let frame = CGRect(x: 0, y: 0, width: 450, height: 340)
        var nodes = [
            0: node("AXWindow", children: [1]) { $0.frame = frame },
            1: node("AXWebArea", title: "Report", children: Array(2...401)) { $0.frame = frame }
        ]
        for index in 2...401 {
            let words = switch index {
            case 249: "Recovery code"
            case 250: "maple otter lantern"
            case 251: "Ferry departures begin at noon."
            default: "An ordinary note from yesterday."
            }
            nodes[index] = node("AXStaticText", value: words) {
                $0.frame = CGRect(x: 10, y: 4 + (index - 250) * 35, width: 350, height: 20)
            }
        }
        let result = run(nodes)
        #expect(result.elements.count == 402)
        let report = WindowReport(appName: "Reader", windowTitle: "Report",
                                  elements: result.elements, truncated: result.truncated)
        let passage = try VisiblePassage.extract(from: report, goal: "Ferry departures")
        #expect(passage.text.contains("noon") && !passage.text.contains("maple"))
    }

    @Test func visibleSectionsTakePriorityOnOrdinaryPages() {
        let frame = CGRect(x: 0, y: 0, width: 450, height: 340)
        var nodes = [
            0: node("AXWindow", children: [1]) { $0.frame = frame },
            1: node("AXWebArea", title: "Article", children: Array(2...41)) { $0.frame = frame }
        ]
        for section in 2...41 {
            let start = section * 100
            nodes[section] = node("AXGroup", children: Array(start..<(start + 20))) {
                $0.frame = frame.offsetBy(dx: 0, dy: CGFloat(section - 40) * 450)
            }
            for index in start..<(start + 20) {
                nodes[index] = node("AXStaticText", value: "Paragraph \(index)") {
                    $0.frame = CGRect(x: 10, y: (section - 40) * 450 + (index - start) * 20,
                                      width: 330, height: 18)
                }
            }
        }
        let result = run(nodes)
        #expect(result.truncated)
        #expect(result.elements.contains { $0.value == "Paragraph 4005" })
        #expect(result.elements.count <= ReadLimits().maxElements)
    }

    @Test func preserveFailedTextEvenWithoutGeometry() {
        let result = run([
            0: node("AXWindow", children: [1, 2, 3]),
            1: node("AXStaticText", value: "Prices did"),
            2: node("AXStaticText") { $0.readFailed = true },
            3: node("AXStaticText", value: "rise.")
        ])
        #expect(result.truncated)
        #expect(result.elements.filter(\.incompleteChildren).map(\.id) == [2])
    }

    @Test func keepParagraphsUnderPartialPageWithinBudget() {
        let nodes = [
            0: node("AXWebArea", children: [1, 2], omitted: true),
            1: node("AXGroup", children: [3, 4]),
            2: node("AXGroup", children: [5]),
            3: node("AXStaticText", value: "See"),
            4: node("AXLink", title: "details"),
            5: node("AXStaticText", value: "Tomorrow.")
        ]
        let full = run(nodes)
        #expect(full.truncated && full.elements.first?.incompleteChildren == true)
        #expect(full.elements.map(\.parentID) == [nil, 0, 1, 1, 0, 4])
        let capped = run(nodes, limits: ReadLimits(maxElements: 5))
        #expect(capped.elements.count == 5)
        #expect(capped.elements.last?.value == "Tomorrow.")
    }

    @Test func keepMeaningfulUnlabelledGroupsAndMarkMissingWords() {
        let report = run([
            0: node("AXWindow", children: [1, 2, 3]),
            1: node("AXGroup", children: [4]) { $0.subrole = "AXDeleteStyleGroup" },
            2: node("AXGroup", children: [5]),
            3: node("AXGroup", children: [6]) { $0.subrole = "AXLandmarkNavigation" },
            4: node("AXStaticText", value: "Old price"),
            5: .timedOut, 6: node("AXStaticText", value: "Menu")
        ])
        #expect(report.truncated)
        #expect(report.elements.map(\.subrole) == ["", "AXDeleteStyleGroup", "", "", "AXLandmarkNavigation", ""])
        #expect(report.elements[3].incompleteChildren)
        #expect(report.elements[2].parentID == 1)
    }

    @Test func unfinishedParentsCarryTheGapAtTheReadLimit() {
        let result = run([0: node("AXWindow", children: [1]), 1: node("AXGroup", children: [2, 3]),
                          2: node("AXStaticText", value: "Prices did"), 3: node("AXStaticText", value: "not rise")],
                         limits: ReadLimits(maxElements: 2))
        #expect(result.elements.count == 2)
        #expect(result.truncated && result.elements[0].incompleteChildren)
    }

    @Test func offscreenFramesCannotDisplaceTheVisibleArticle() {
        let bounds = CGRect(x: 0, y: 0, width: 350, height: 350)
        let result = run([
            0: node("AXWindow", children: [1]) { $0.frame = bounds },
            1: node("AXWebArea", children: [2, 3]) { $0.frame = bounds },
            2: node("AXWebArea", children: Array(5...20)) { $0.frame = bounds.offsetBy(dx: 0, dy: 900) },
            3: node("AXStaticText", value: "Visible headline") { $0.frame = bounds }
        ], limits: ReadLimits(maxElements: 4, maxVisited: 4))
        #expect(result.elements.last?.value == "Visible headline")
        #expect(result.elements[2].incompleteChildren)
    }

    @Test func blankPlaceholderDoesNotHideGeometryHelp() {
        let result = run([0: node("AXTextField", title: " ", value: "95 pt") {
            $0.placeholder = " \u{00a0}"
            $0.help = "Set the horizontal position of the object"
        }])
        #expect(result.elements.first?.label == "Set the horizontal position of the object")
    }

    @Test func preorderWithParentsAndUniqueIDs() {
        let result = run([
            0: node("AXWindow", title: "w", children: [1, 2]),
            1: node(title: "a", children: [3]),
            2: node(title: "b"),
            3: node(title: "a1"),
        ])
        #expect(result.elements.map(\.label) == ["w", "a", "a1", "b"])
        #expect(result.elements.map(\.id) == [0, 1, 2, 3])
        #expect(result.elements.map(\.parentID) == [nil, 0, 1, 0])
        #expect(result.elements.map(\.depth) == [0, 1, 2, 1])
        #expect(!result.truncated)
    }

    @Test func anonymousGroupsCollapseButSelectedOnesStay() {
        let result = run([
            0: node("AXWindow", children: [1, 3], selectedChildren: [3]),
            1: node("AXGroup", children: [2]) { $0.actions = ["AXShowMenu"] },
            2: node(title: "inner"),
            3: node("AXGroup"),
        ])
        #expect(result.elements.map(\.role) == ["AXWindow", "AXButton", "AXGroup"])
        #expect(result.elements[1].parentID == 0)
        #expect(result.elements[2].selected)
        #expect(!result.truncated)
    }

    @Test func elementLimitKeepsBreadthFirst() {
        var limits = ReadLimits()
        limits.maxElements = 3
        let result = run([
            0: node("AXWindow", title: "w", children: [1, 2]),
            1: node(title: "a", children: [3]),
            2: node(title: "b"),
            3: node(title: "deep"),
        ], limits: limits)
        #expect(result.elements.map(\.label) == ["w", "a", "b"])
        #expect(result.truncated)
    }

    @Test func depthChildAndVisitLimits() {
        let nodes: [Int: NodeReading<Int>] = [
            0: node("AXWindow", children: [1, 2]), 1: node(children: [3]), 2: node(), 3: node(),
        ]
        var depth = ReadLimits()
        depth.maxDepth = 1
        var children = ReadLimits()
        children.maxChildren = 1
        var visits = ReadLimits()
        visits.maxVisited = 2
        for (limits, count) in [(depth, 3), (children, 3), (visits, 2)] {
            let result = run(nodes, limits: limits)
            #expect(result.elements.count == count)
            #expect(result.truncated)
        }
        #expect(run([0: node("AXWindow", omitted: true)]).truncated)
    }

    @Test func cyclesAreVisitedOnce() {
        let result = run([0: node("AXWindow", children: [1]), 1: node(children: [0, 1])])
        #expect(result.elements.count == 2)
    }

    @Test func stopRequestEndsTraversal() {
        let result = run([0: node("AXWindow")], shouldStop: { true })
        #expect(result.elements.isEmpty)
        #expect(result.truncated)
    }

    @Test func repeatedTimeoutsAbort() {
        let result = run([
            0: node("AXWindow", children: [1, 2, 3, 4]),
            1: .timedOut, 2: .timedOut, 3: .timedOut, 4: node(title: "never"),
        ])
        #expect(result.elements.count == 1)
        #expect(result.truncated)
    }

    @Test func secureSubtreesNeverAppear() {
        let result = run([
            0: node("AXWindow", children: [1, 2, 3]),
            1: .secure,
            2: node("AXTextField", value: "hunter2", children: [4]) { $0.subrole = "AXSecureTextField" },
            3: node("AXGroup", value: "private", children: [4]) { $0.protected = true },
            4: node(title: "child of secure"),
        ])
        #expect(result.elements.map(\.role) == ["AXWindow"])
    }

    @Test func sensitiveFieldsWithholdValueAndSelection() {
        let result = run([
            0: node("AXWindow", children: [1, 2, 3]),
            1: node("AXTextField", value: "hunter2") {
                $0.titleElementText = "Password"
                $0.selectedText = "hunter2"
            },
            2: node("AXTextField", value: "example.test/inbox") { $0.description = "Address and search bar" },
            3: node("AXTextField", value: "640") {
                $0.description = "Width"
                $0.editable = true
            },
        ])
        #expect(result.elements[1].value == Redaction.withheld)
        #expect(result.elements[1].selectedText.isEmpty)
        #expect(result.elements[1].redacted)
        #expect(result.elements[2].value == Redaction.withheld)
        #expect(result.elements[3].value == "640")
        #expect(result.elements[3].editable)
    }

    @Test func customActionTextIsDropped() {
        let result = run([
            0: node("AXWindow") { $0.actions = ["AXPress", "Name:Email someone@example.test\nTarget:0x0"] }
        ])
        #expect(result.elements[0].actions == ["AXPress"])
    }
}
