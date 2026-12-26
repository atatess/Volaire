import AppKit
import Testing
import VolaireAX

/// Manual precondition: a new, unsaved English Title slide. Select the title
/// box and show Arrange. Report counts and known template markers only.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_CHECK_KEYNOTE"] == "1"))
@MainActor func readDisposableKeynoteSlide() async throws {
    let apps = WindowReader.applications().filter { $0.bundleID == "com.apple.iWork.Keynote" }
    try #require(apps.count == 1)
    let start = ContinuousClock.now
    let report = try await WindowReader.read(pid: apps[0].id)
    guard report.windowTitle == "Untitled" else {
        Issue.record("Use a new Untitled deck only.")
        return
    }
    let fields = report.elements.filter { $0.role == "AXTextField" && $0.editable }
    let layout = report.elements.filter { $0.role == "AXLayoutItem" }
    let text = report.elements.filter { $0.role == "AXTextArea" && $0.editable }
    let selected = layout.filter { $0.selected && $0.frame != nil }.count
    let points = fields.filter { $0.value.hasSuffix(" pt") }.count
    let expected: Set<String> = ["Width", "Height", "X", "Y"]
    let named = Set(fields.filter { $0.value.hasSuffix(" pt") }.map(\.label)).intersection(expected)
    print("Keynote probe · controls \(report.elements.count), incomplete \(report.truncated), layout items \(layout.count), selected with frame \(selected), editable text areas \(text.count), editable fields \(fields.count), point fields \(points), named geometry fields \(named.count), elapsed \(start.duration(to: .now))")
    #expect(layout.count >= 3)
    #expect(selected == 1)
    #expect(text.count >= 2)
    #expect(points >= 4)
    #expect(named == expected)
}
