import CoreGraphics
import Testing

@testable import VolaireAX

private let windowFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

private func element(
    _ role: String = "AXTextArea", selection: String = "", id: Int = 1, configure: (inout RawElement) -> Void = { _ in }
) -> ObservedElement {
    var raw = RawElement(role: role)
    raw.selectedText = selection
    configure(&raw)
    return Traversal.observe(raw, id: id, parentID: 0, depth: 1, limits: ReadLimits())
}

private func report(_ elements: [ObservedElement], truncated: Bool = false, webContentMissing: Bool = false)
    -> WindowReport
{
    let window = ObservedElement(
        id: 0, role: "AXWindow", label: "Synthetic", value: "", enabled: true, actions: [], frame: windowFrame)
    return WindowReport(
        appName: "Synthetic", windowTitle: "Synthetic", elements: [window] + elements,
        truncated: truncated || webContentMissing, webContentMissing: webContentMissing)
}

private struct SelectionTree: TreeSource {
    var nodes: [Int: (raw: RawElement, children: [Int])]

    func read(_ node: Int) -> NodeReading<Int> {
        guard let found = nodes[node] else { return .unreadable }
        return .element(found.raw, children: found.children, selectedChildren: [], omittedChildren: false)
    }
}

@Suite struct WindowSelectionTests {
    @Test(arguments: ["AXTextArea", "AXTextField", "AXWebArea", "AXStaticText"])
    func returnsTheSelectionAndNotTheDocument(_ role: String) throws {
        let selected = element(role, selection: "first line\nsecond line") {
            $0.value = "before first line\nsecond line after"
        }
        #expect(try WindowSelection.selected(in: report([selected])) == "first line\nsecond line")
    }

    @Test func webAreaAndChildReportingTheSameTextCountOnce() throws {
        let elements = [
            element("AXWebArea", selection: "synthetic passage"),
            element("AXStaticText", selection: "synthetic passage\n", id: 2),
        ]
        #expect(try WindowSelection.selected(in: report(elements)) == "synthetic passage")
    }

    @Test(arguments: ["another passage", "synthetic", "Synthetic passage"])
    func differingSelectionsAreRefused(_ other: String) {
        let elements = [element("AXWebArea", selection: "synthetic passage"), element(selection: other, id: 2)]
        #expect(throws: WindowSelectionError.conflicting) { try WindowSelection.selected(in: report(elements)) }
    }

    @Test(arguments: ["", "   \n\t ", "\u{FFFC}", "\u{200B}\u{FFFC}\n"])
    func blankSelectionNeverFallsBackToValueOrLabel(_ selection: String) {
        let field = element(selection: selection) {
            $0.title = "Body"
            $0.value = "the whole document"
        }
        #expect(throws: WindowSelectionError.noSelection) { try WindowSelection.selected(in: report([field])) }
    }

    @Test func incompleteTreeStillYieldsAnExplicitSelection() throws {
        let selected = [element(selection: "synthetic")]
        #expect(try WindowSelection.selected(in: report(selected, truncated: true)) == "synthetic")
        #expect(try WindowSelection.selected(in: report(selected, webContentMissing: true)) == "synthetic")
    }

    @Test func missingSelectionExplainsAnIncompleteRead() {
        #expect(throws: WindowSelectionError.incompleteRead) {
            try WindowSelection.selected(in: report([], truncated: true))
        }
        #expect(throws: WindowSelectionError.webContentMissing) {
            try WindowSelection.selected(in: report([], webContentMissing: true))
        }
    }

    @Test(arguments: ["write to someone@example.test", "see https://example.test/a", "password: hunter2"])
    func redactedSelectionRefusesEvenBesideASafeOne(_ secret: String) {
        let elements = [element(selection: "synthetic"), element("AXWebArea", selection: secret, id: 2)]
        #expect(throws: WindowSelectionError.withheld) { try WindowSelection.selected(in: report(elements)) }
    }

    @Test func secureElementSelectionIsRefused() {
        // Built directly, because traversal never reports a secure element.
        let secure = ObservedElement(
            id: 1, role: "AXTextField", label: "", value: "", enabled: true, actions: [],
            subrole: "AXSecureTextField", parentID: 0, selectedText: "hunter2")
        #expect(throws: WindowSelectionError.withheld) { try WindowSelection.selected(in: report([secure])) }
    }

    @Test func webAreaRepeatOfASensitiveFieldIsRefused() {
        let tree = SelectionTree(nodes: [
            0: (RawElement(role: "AXWindow"), [1]),
            1: (RawElement(role: "AXWebArea", selectedText: "hunter2"), [2]),
            2: (RawElement(role: "AXTextField", title: "Password", selectedText: "hunter2"), []),
        ])
        let result = Traversal.run(root: 0, source: tree, limits: ReadLimits(), shouldStop: { false })
        let read = WindowReport(appName: "", windowTitle: "", elements: result.elements, truncated: result.truncated)
        #expect(throws: WindowSelectionError.withheld) { try WindowSelection.selected(in: read) }
    }

    @Test func clippedSelectionIsRefused() {
        let long = String(repeating: "word ", count: ReadLimits().maxSelection)
        for selection in [long, "trails off…"] {
            #expect(throws: WindowSelectionError.shortened) {
                try WindowSelection.selected(in: report([element(selection: selection)]))
            }
        }
    }

    @Test(arguments: [CGRect(x: 10, y: 10, width: 0, height: 0), CGRect(x: 2000, y: 10, width: 100, height: 20)])
    func hiddenSelectionIsIgnored(_ frame: CGRect) throws {
        let hidden = element(selection: "hidden", id: 2) { $0.frame = frame }
        #expect(throws: WindowSelectionError.noSelection) { try WindowSelection.selected(in: report([hidden])) }
        let shown = element(selection: "shown") { $0.frame = CGRect(x: 10, y: 10, width: 100, height: 20) }
        #expect(try WindowSelection.selected(in: report([shown, hidden])) == "shown")
    }

    @Test func partlyScrolledElementStaysVisible() throws {
        let page = element("AXWebArea", selection: "synthetic") {
            $0.frame = CGRect(x: 0, y: -900, width: 800, height: 3000)
        }
        #expect(try WindowSelection.selected(in: report([page])) == "synthetic")
    }

    @Test func everyFailureSaysWhatToDo() {
        let failures: [WindowSelectionError] = [
            .noSelection, .incompleteRead, .webContentMissing, .withheld, .shortened, .conflicting,
        ]
        for failure in failures {
            #expect(failure.localizedDescription.contains("try again"))
        }
    }
}
