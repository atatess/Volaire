import Foundation
import Testing
@testable import VolaireAX

@Suite struct PageSearchTests {
    private let topic = "ferry departures"
    private let fact = "Ferry departures from the lighthouse begin at noon."
    private let bounds = CGRect(x: 0, y: 0, width: 700, height: 480)

    private func row(_ id: Int, _ parent: Int?, _ role: String, _ text: String = "", y: CGFloat = 0,
                     height: CGFloat = 22, width: CGFloat = 480, subrole: String = "",
                     actions: [String] = ["AXScrollToVisible"]) -> ObservedElement {
        ObservedElement(id: id, role: role, label: role == "AXStaticText" ? "" : text,
                        value: role == "AXStaticText" ? text : "", enabled: true, actions: actions,
                        subrole: subrole, parentID: parent,
                        frame: CGRect(x: 0, y: y, width: width, height: height))
    }

    private func report(_ rows: [ObservedElement], truncated: Bool = false) -> WindowReport {
        WindowReport(appName: "Reader", windowTitle: "Workspace", elements: [
            row(0, nil, "AXWindow", height: bounds.height, width: bounds.width),
            row(1, 0, "AXWebArea", "Timetable", height: bounds.height, width: bounds.width)
        ] + rows, truncated: truncated)
    }

    private func view(_ report: WindowReport) throws -> PageSearchView {
        let page = try #require(report.readingPages.first { $0.title == "Timetable" })
        return try PageSearchView(report, page: page, query: topic, matcher: PageTopic(topic))
    }

    @Test func embeddedContentIsNeverADefaultChoiceOrHint() throws {
        let host = report([
            row(2, 1, "AXStaticText", fact, y: 60),
            row(3, 1, "AXWebArea", "Player", y: 200, height: 90),
            row(4, 3, "AXStaticText", fact, y: 600),
            row(5, 1, "AXGroup", y: 200, height: 1, subrole: "AXApplicationAlert"),
            row(6, 1, "AXGroup", y: 500, height: 90, subrole: "AXApplicationAlertDialog"),
            row(7, 1, "AXPopover", y: 435, height: 45)
        ])
        let frame = WorkspaceFrame(windows: [host], targets: [])
        #expect(throws: PageSearchError.choosePage) { try PageSearch(topic: topic, in: frame) }
        let page = try view(host)
        #expect(page.hints.map(\.id) == [2])
        #expect(try page.match()?.text == fact)
        #expect(throws: WindowOperationError.busy) {
            try view(report([row(2, 1, "AXGroup", height: 430, subrole: "AXApplicationDialog")]))
        }
    }

    @Test func longHintsCannotSupplyInvisibleEvidenceOrDriveControls() throws {
        let text = fact + String(repeating: " More details.", count: 30) + "…"
        let page = try view(report([
            row(2, 1, "AXStaticText", fact, y: 80, height: 1),
            row(3, 1, "AXStaticText", fact, y: 900, actions: ["AXScrollToVisible", "AXPress"]),
            row(4, 1, "AXLink"), row(5, 4, "AXStaticText", fact, y: 820),
            row(6, 1, "AXTextArea"), row(7, 6, "AXStaticText", fact, y: 720),
            row(8, 1, "AXGroup", height: 1400, subrole: "AXLandmarkMain"),
            row(9, 8, "AXGroup", width: 95, subrole: "AXLandmarkComplementary"),
            row(10, 9, "AXStaticText", fact, y: 520),
            row(11, 8, "AXStaticText", fact, y: 260, height: 1),
            row(12, 8, "AXStaticText", text, y: 940),
            row(13, 8, "AXStaticText", text, y: 1400)
        ]))
        #expect(try page.match() == nil)
        #expect(page.next(excluding: [])?.id == 12)
        #expect(page.next(excluding: [12])?.id == 13)
        #expect(page.next(excluding: [12, 13]) == nil)
    }

    @Test func clippedChildPagesCannotScrollTheirHost() throws {
        let host = report([row(2, 1, "AXWebArea", "Embedded", y: 350, height: 200)])
        let child = try #require(host.readingPages.first { $0.id == 2 })
        let frame = WorkspaceFrame(windows: [host], targets: [])
        _ = try host.readingPage(child)
        #expect(throws: PageSearchError.clipped) { try PageSearch(topic: topic, in: frame, page: child) }
    }

    @Test func clippedTextAtTheEdgeAndUnloadedTables() throws {
        let page = try view(report([
            row(2, 1, "AXStaticText", "Other paragraph.", y: 480, height: 1),
            row(3, 1, "AXStaticText", "Schedules", y: 480, height: 1),
            row(4, 1, "AXTable", y: 500)
        ], truncated: true))
        #expect(page.next(excluding: [])?.id == 3)
        #expect(try page.match() == nil)
    }

    @Test func manualMovementAndChangesToVisibleEvidenceInvalidateTheReview() throws {
        func sample(_ count: Int, _ text: String, _ y: CGFloat) throws -> PageSearchView {
            try view(report([row(2, 1, "AXStaticText", "Countdown \(count)", y: -60),
                             row(3, 1, "AXStaticText", text, y: y)]))
        }
        let before = try sample(4, fact, 60)
        #expect(try before.sameView(as: sample(3, fact, 60)))
        #expect(try !before.sameView(as: sample(3, fact, 61)))
        #expect(try !before.sameView(as: sample(3, "Ferry departures are cancelled.", 60)))
    }
}
