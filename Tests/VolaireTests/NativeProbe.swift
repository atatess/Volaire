import Testing
import AppKit
import ApplicationServices
import VolaireCore
import VolaireAX
@testable import Volaire

@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_NEW_DECK"] == "1"))
func writeNativeDeck() async throws {
    let target = try await KeynoteDocument.connect()
    let before = try await target.read()
    let title = #"It's "10--12" riders"#
    let plan = try Proposal(before: before, edits: [Edit("title", title), Edit("body", "12,000 passes in Q3 rose to 15,000 in Q4."), Edit("credit", "Transit study · Q4")])
    try await target.bringForward(Lease(), proposal: plan)
    let after = try await Executor().run(plan, on: target, lease: Lease()) { print("Verified", $0.edit.id) }
    #expect(after.value("title") == title)
    let next = try Proposal(before: after, edits: [Edit("body","Passes rose by 3,000 during Q4."), Edit("spacing", "spaced")])
    try await target.bringForward(Lease(), proposal: next)
    _ = try await Executor().run(next, on: target, lease: Lease()) { print("Verified revision", $0.edit.id) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_NEW_TEXT"] == "1"))
func writeNewTextDocument() async throws {
    let target = try await TextDocument.connect()
    let before = try await target.read()
    try #require(before.value("text").isEmpty)
    let text = "Night bus service\n\nWeekend ridership grew from 32% to 48% in March.\n\nSource: City pilot report"
    let first = try Proposal(before: before, edits: [Edit("text", "Night bus service")])
    let written = try await Executor().run(first, on: target, lease: Lease()) { print("Verified", $0.edit.id) }
    let plan = try Proposal(before: written, edits: [Edit("text", text)])
    let after = try await Executor().run(plan, on: target, lease: Lease()) { print("Verified revision", $0.edit.id) }
    #expect(after.value("text") == text)
}

/// Opt-in only. From the exact synthetic selection in TextEdit to a new
/// one-slide presentation. Exercise Studio's real review and commit path.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_TRANSFER"] == "1"))
@MainActor func transferAcrossApps() async throws {
    let studio = Studio()
    func waitForOperation() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while studio.pending && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!studio.pending)
        if let error = studio.error { throw TestIssue(message: error) }
    }
    let app = try #require(WindowReader.applications().first { $0.bundleID == "com.apple.TextEdit" })
    studio.importSelection(app)
    try await waitForOperation()
    let fixture = "Night bus service\n\nWeekend ridership grew from 32% to 48% in March.\n\nSource: City pilot report"
    guard studio.source == fixture else { throw TestIssue(message: "Select only the exact test text.") }
    print("Verified source selection")
    studio.goal = ExtractiveSlide.command
    studio.run()
    try await waitForOperation()
    try #require(studio.snapshot.value("detail").contains("32%") && studio.snapshot.value("detail").contains("48%"))
    let manual = ProcessInfo.processInfo.environment["VOLAIRE_MANUAL_TITLE"] == "1"
    func transfer(revision: Bool = false) async throws {
        studio.prepareOutput(.keynote)
        try await waitForOperation()
        let item = try #require(studio.approval)
        guard case .output(let review) = item.content, review.destination == .keynote else { throw Failure.stale }
        let expected = revision ? ["body", "spacing"] : ["title", "body", "credit", "spacing"]
        try #require(review.proposal.edits.map(\.id) == expected)
        if revision && manual {
            try #require(review.protected == ["Headline"])
            try #require(review.proposal.before.value("title") == "A better night bus")
        }
        print("Reviewing", review.proposal.edits.map(\.id))
        studio.approve(item, usage: .pending)
        try await waitForOperation()
        try #require(studio.events.first?.verified == true)
        print("Verified Keynote output")
    }
    try await transfer()
    if manual {
        // Edit the same slide by hand, then leave text editing with Escape.
        let deadline = ContinuousClock.now + .seconds(90)
        let target = try #require(WindowReader.applications().first { $0.bundleID == "com.apple.iWork.Keynote" })
        var complete = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            // The general window inspector may withhold text on a canvas.
            // Wait for the committed, synthetic headline on this slide only.
            let root = NativeControl(AXUIElementCreateApplication(target.id))
            guard let window = root.element(kAXMainWindowAttribute),
                  let area = try window.matching([kAXLayoutAreaRole], depth: 9, limit: 320).first,
                  root.element(kAXFocusedUIElementAttribute) == area else { continue }
            if area.children.flatMap(\.children).contains(where: { $0.role == kAXTextAreaRole && $0.value == "A better night bus" }) {
                complete = true
                break
            }
        }
        try #require(complete)
    }
    let oldTitle = studio.snapshot.value("title")
    studio.pin("title")
    studio.goal = studio.snapshot.value("layout") == "split" ? "Layout: focus" : "Layout: split"
    studio.run()
    try await waitForOperation()
    studio.goal = "Detail: Weekend ridership increased by 16 percentage points in March."
    studio.run()
    try await waitForOperation()
    try await transfer(revision: true)
    #expect(studio.snapshot.value("title") == oldTitle)
}

private struct TestIssue: Error { let message: String }
