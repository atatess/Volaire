import ApplicationServices
import Testing

@testable import VolaireAX

// Every string here is synthetic.
private struct SyntheticTree: TreeSource {
    var nodes: [Int: NodeReading<Int>]

    func read(_ node: Int) -> NodeReading<Int> { nodes[node] ?? .unreadable }
}

private func node(
    _ role: String = "AXButton", children: [Int] = [], configure: (inout RawElement) -> Void = { _ in }
) -> NodeReading<Int> {
    var raw = RawElement(role: role)
    configure(&raw)
    return .element(raw, children: children, selectedChildren: [], omittedChildren: false)
}

private func run(_ nodes: [Int: NodeReading<Int>]) -> TraversalResult {
    Traversal.run(root: 0, source: SyntheticTree(nodes: nodes), limits: ReadLimits(), shouldStop: { false })
}

private func observe(_ role: String, configure: (inout RawElement) -> Void) -> ObservedElement {
    var raw = RawElement(role: role)
    configure(&raw)
    return Traversal.observe(raw, id: 0, parentID: nil, depth: 0, limits: ReadLimits())
}

@Suite struct SelectionCandidateTests {
    @Test(arguments: ["AXTextArea", "AXWebArea", "AXStaticText"])
    func selectionIsOfferedFirstAndExactly(_ role: String) {
        let element = observe(role) {
            $0.value = "Whole synthetic document"
            $0.selectedText = "synthetic"
        }
        let candidates = InsertableText.candidates(for: element)
        #expect(candidates.first == InsertableText(field: .selection, text: "synthetic"))
    }

    @Test func redactedSelectionNeverFallsBackToTheDocument() {
        let element = observe("AXTextArea") {
            $0.value = "Whole synthetic document"
            $0.selectedText = "someone@example.test"
        }
        #expect(element.selectionRedacted && element.redacted && !element.valueRedacted)
        #expect(element.selectedText == "[email]")
        #expect(InsertableText.candidates(for: element).isEmpty)
    }

    @Test func onlyUnredactedFieldsAreOffered() {
        let element = observe("AXStaticText") {
            $0.title = "mail someone@example.test"
            $0.value = "Use [number] as a placeholder"
        }
        #expect(element.labelRedacted && !element.valueRedacted)
        #expect(InsertableText.candidates(for: element).map(\.field) == [.value])
    }

    @Test func longSelectionIsNotCutAtTheValueLimit() {
        let selection = String(repeating: "word ", count: 300) + "end"
        #expect(observe("AXTextArea") { $0.selectedText = selection }.selectedText == selection)
    }

    @Test func webAreaDoesNotRepeatASensitiveFieldsSelection() {
        let result = run([
            0: node("AXWindow", children: [1]),
            1: node("AXWebArea", children: [2]) { $0.selectedText = "hunter2" },
            2: node("AXTextField", children: [3]) {
                $0.description = "API key"
                $0.value = "hunter2"
                $0.focused = true
            },
            3: node("AXStaticText") { $0.value = "hunter2" },
        ])
        #expect(result.elements.map(\.role) == ["AXWindow", "AXWebArea", "AXTextField"])
        #expect(result.elements[1].selectedText.isEmpty)
        #expect(result.elements[1].selectionRedacted)
        #expect(result.elements.allSatisfy { !$0.value.contains("hunter2") })
    }
}

@Suite struct FailClosedTests {
    @Test func absentIsNotFailure() {
        for status in [AXError.noValue, .attributeUnsupported, .parameterizedAttributeUnsupported] {
            #expect(AXOutcome(status) == .absent)
        }
        for status in [AXError.failure, .illegalArgument, .invalidUIElement, .apiDisabled] {
            #expect(AXOutcome(status) == .failed)
        }
        #expect(AXOutcome(.cannotComplete) == .unanswered)
        #expect(AXOutcome(.success) == .value)
    }

    @Test func unreadMetadataWithholdsFieldsAndMarksTheReportIncomplete() {
        let result = run([
            0: node("AXWindow", children: [1, 2]),
            1: node("AXTextField", children: [3]) {
                $0.value = "hunter2"
                $0.selectedText = "hunter2"
                $0.readFailed = true
            },
            2: node("AXStaticText") {
                $0.value = "ordinary"
                $0.readFailed = true
            },
            3: node("AXStaticText") { $0.value = "hunter2" },
        ])
        #expect(result.truncated)
        #expect(result.elements.map(\.value) == ["", Redaction.withheld, "ordinary"])
        #expect(result.elements[1].selectedText.isEmpty)
        #expect(InsertableText.candidates(for: result.elements[1]).isEmpty)
    }

    @Test func browserTitlesMustBeReadable() {
        for (title, status) in [(nil, AXError.noValue), ("", .success), ("Page", .failure)] {
            #expect(throws: WindowReaderError.unverifiedWindow) {
                try WindowReader.vetTitle(title, status: status, browser: true)
            }
        }
        #expect(throws: WindowReaderError.unverifiedWindow) {
            try WindowReader.vetTitle(nil, status: .failure, browser: false)
        }
        #expect(throws: WindowReaderError.unresponsive) {
            try WindowReader.vetTitle(nil, status: .cannotComplete, browser: false)
        }
        #expect((try? WindowReader.vetTitle(nil, status: .noValue, browser: false)) == "")
    }

    @Test(arguments: [
        "Yeni Sekme - Google Chrome (Gizli)", "Neuer Tab - Google Chrome (Inkognito)",
        "Navigation privée — Mozilla Firefox", "Navigation prive\u{301}e", "Özel Dolaşma",
    ])
    func localizedPrivateTitles(_ title: String) {
        #expect(throws: WindowReaderError.privateWindow) {
            try WindowReader.vetTitle(title, status: .success, browser: true)
        }
    }

    @Test func looseWordsOnlyBlockBrowsers() {
        #expect(!Redaction.isPrivateWindow(title: "Gizli Bahçe.pages"))
        #expect(Redaction.isPrivateWindow(title: "Gizli Bahçe", browser: true))
    }

    @Test func managersAndBrowsersAreRecognized() {
        for id in ["com.nordpass.macos.NordPass", "com.markmcguill.strongbox.mac", "com.keepersecurity.passwordmanager"] {
            #expect(Redaction.isSensitiveApp(bundleID: id), "\(id)")
        }
        #expect(Redaction.isBrowser(bundleID: "com.google.Chrome"))
        #expect(!Redaction.isBrowser(bundleID: "com.apple.iWork.Keynote"))
    }
}

@Suite struct WebContentTests {
    @Test func browserWithoutAWebAreaIsIncomplete() {
        let result = run([0: node("AXWindow")])
        #expect(result.isWebContentMissing(browser: true))
        #expect(!result.isWebContentMissing(browser: false))
    }

    @Test func emptyWebAreaIsIncompleteInAnyApp() {
        let result = run([
            0: node("AXWindow", children: [1]),
            1: node("AXWebArea", children: [2]) { $0.title = "Page title" },
            2: node("AXGroup"),
        ])
        #expect(result.isWebContentMissing(browser: false))
    }

    @Test func filledPageWithAnEmptyFrameIsComplete() {
        let result = run([
            0: node("AXWindow", children: [1]),
            1: node("AXWebArea", children: [2, 3]),
            2: node("AXGroup", children: [4]),
            3: node("AXWebArea"),
            4: node("AXStaticText") { $0.value = "Body" },
        ])
        #expect(!result.isWebContentMissing(browser: true))
    }
}
