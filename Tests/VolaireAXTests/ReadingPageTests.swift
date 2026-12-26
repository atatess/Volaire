import CoreGraphics
import Testing
@testable import VolaireAX

@Suite struct ReadingPageTests {
    private let bounds = CGRect(x: 0, y: 0, width: 950, height: 720)
    private let text = "Ferry departures rose from 30 to 48 per week."
    private func window(coveredBy overlay: String? = nil, secondTitle: String = "Report") -> WindowReport {
        func row(_ id: Int, _ parent: Int?, _ role: String, _ name: String = "", value: String = "",
                 frame: CGRect? = nil) -> ObservedElement {
            ObservedElement(id: id, role: role, label: name, value: value, enabled: true,
                            actions: [], parentID: parent, frame: frame ?? bounds)
        }
        let line = CGRect(x: 420, y: 200, width: 380, height: 20)
        var rows = [
            row(0, nil, "AXWindow", "Unrelated workspace"),
            row(1, 0, "AXWebArea", "Host"),
            row(2, 1, "AXStaticText", value: "Unrelated sidebar conversation.",
                frame: CGRect(x: 30, y: 60, width: 260, height: 24)),
            row(3, 1, "AXWebArea", secondTitle, frame: CGRect(x: 400, y: 50, width: 550, height: 600)),
            row(4, 3, "AXStaticText", value: text, frame: line),
            row(5, 3, "AXWebArea", "Player", frame: CGRect(x: 460, y: 380, width: 360, height: 190)),
            row(6, 5, "AXStaticText", value: "Unrelated advertisement.",
                frame: CGRect(x: 462, y: 400, width: 220, height: 30))
        ]
        if let overlay {
            rows.append(row(7, 0, overlay, "Other window text",
                            frame: CGRect(x: 0, y: 0, width: 950, height: 250)))
        }
        return WindowReport(appName: "Reader", windowTitle: "Workspace", elements: rows, truncated: true)
    }

    @Test func choosingAnEmbeddedArticleExcludesBothParentAndChild() throws {
        let report = window()
        #expect(throws: VisiblePassageError.ambiguousPage) { try report.readingPage(nil) }
        let article = try #require(report.readingPages.first { $0.title == "Report" })
        let scoped = try report.readingPage(article)
        #expect(scoped.truncated)
        #expect(scoped.elements.filter { $0.role == "AXWebArea" }.count == 1)
        #expect(!scoped.elements.contains { $0.value.contains("Unrelated") })
        #expect(try VisiblePassage.extract(from: scoped, goal: "Ferry").text == text)
    }

    @Test(arguments: ["AXDialog", "AXToolbar", "AXPopover", "AXWebArea"])
    func overlappingHostViewsMaskTheChosenText(_ role: String) throws {
        let report = window(coveredBy: role)
        let page = try #require(report.readingPages.first { $0.title == "Report" })
        let scoped = try report.readingPage(page)
        #expect(!scoped.elements.contains { $0.label == "Other window text" })
        #expect(throws: (any Error).self) { try VisiblePassage.extract(from: scoped, goal: "Ferry") }
    }

    @Test func duplicatePrivateAndStaleChoicesAreRejected() throws {
        let choice = try #require(window().readingPages.first { $0.title == "Report" })
        for name in ["Player", "Incognito", "Report (Private)", "Password", "Different title"] {
            let changed = window(secondTitle: name)
            #expect(throws: WindowOperationError.ambiguous) { try changed.readingPage(choice) }
            if name != "Different title" { #expect(!changed.readingPages.contains { $0.id == 3 }) }
        }
    }
}
