import CoreGraphics
import Foundation
import Testing
import VolaireAX
import VolaireCore
@testable import Volaire

/// Holds a read open until the test releases it.
@MainActor private final class Gate {
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var reads = 0
    var entered: Bool { waiting != nil }
    func wait() async {
        reads += 1
        await withCheckedContinuation { waiting = $0 }
    }
    func open() {
        waiting?.resume()
        waiting = nil
    }
}

@Suite @MainActor struct VisibleTextTests {
    private let app = AppChoice(id: 4242, name: "Reader", bundleID: "test.reader")
    private static let passage = "The library opened a second reading room in May. Visits rose 12% over the summer."

    private static func page(_ text: String = passage, selected: String = "", truncated: Bool = false) -> WindowReport {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        return WindowReport(appName: "Reader", windowTitle: "Private window title", elements: [
            ObservedElement(id: 0, role: "AXWindow", label: "Private window title", value: "", enabled: true,
                            actions: [], frame: frame),
            ObservedElement(id: 1, role: "AXStaticText", label: "", value: text, enabled: true, actions: [],
                            parentID: 0, depth: 1, selectedText: selected,
                            frame: CGRect(x: 40, y: 80, width: 600, height: 60))
        ], truncated: truncated)
    }

    private func settled(_ studio: Studio) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while studio.pending, ContinuousClock.now < deadline { await Task.yield() }
        try #require(!studio.pending)
    }

    @Test func readingFillsTheSourceButDraftsAndSendsNothing() async throws {
        let studio = Studio(readWindow: { _ in Self.page() })
        let before = studio.snapshot
        studio.readVisibleText(app)
        try await settled(studio)
        #expect(studio.error == nil)
        #expect(studio.source.contains("Visits rose 12%"))
        #expect(studio.reading?.app == "Reader")
        #expect(studio.reading?.passage.partial == false)
        #expect(studio.approval == nil && studio.snapshot == before)
        #expect(studio.draftedSource == Practice.source)
        #expect(studio.goal == ExtractiveSlide.command)
        #expect(!studio.events.contains { $0.label.contains("Private window title") })
        studio.run()
        try await settled(studio)
        #expect(studio.error == nil)
        #expect(studio.draftedSource == studio.source && studio.snapshot != before)
    }

    @Test func anIncompleteReadIsMarkedPartial() async throws {
        let studio = Studio(readWindow: { _ in Self.page(truncated: true) })
        studio.readVisibleText(app)
        try await settled(studio)
        #expect(studio.reading?.passage.partial == true)
    }

    @Test func provenanceFollowsTheTextItDescribes() async throws {
        let studio = Studio(readWindow: { _ in Self.page(selected: "Visits rose 12%.") })
        func read() async throws {
            studio.readVisibleText(app)
            try await settled(studio)
            try #require(studio.reading != nil)
        }
        try await read()
        #expect(!studio.editedSinceReading)
        studio.source += " Edited."
        #expect(studio.reading != nil && studio.editedSinceReading)
        studio.source = Practice.source
        #expect(studio.reading == nil && !studio.editedSinceReading)
        try await read()
        studio.source = " \n"
        #expect(studio.reading == nil)
        try await read()
        studio.useSource("From the inspector")
        #expect(studio.reading == nil)
        try await read()
        studio.importSelection(app)
        try await settled(studio)
        #expect(studio.source == "Visits rose 12%." && studio.reading == nil)
    }

    @Test func aFailedReadKeepsTheSourceAndRequest() async throws {
        let studio = Studio(readWindow: { _ in throw WindowReaderError.privateWindow })
        studio.useSource("My own text")
        studio.goal = "Compare visits"
        studio.readVisibleText(app)
        try await settled(studio)
        #expect(studio.error == WindowReaderError.privateWindow.localizedDescription)
        #expect(studio.source == "My own text" && studio.goal == "Compare visits" && studio.reading == nil)
    }

    @Test func theRequestFocusesTheReadAndAMissKeepsTheSource() async throws {
        let studio = Studio(readWindow: { _ in Self.page() })
        studio.goal = "Library visits"
        studio.readVisibleText(app)
        try await settled(studio)
        #expect(studio.error == nil && studio.goal == "Library visits")
        #expect(studio.source.contains("Visits rose 12%"))
        studio.useSource("My own text")
        studio.goal = "Volcano eruptions in Iceland"
        studio.readVisibleText(app)
        try await settled(studio)
        #expect(studio.error == VisiblePassageError.noMatch.localizedDescription)
        #expect(studio.source == "My own text" && studio.reading == nil)
    }

    @Test func stoppingDiscardsALateRead() async throws {
        let gate = Gate()
        let studio = Studio(readWindow: { _ in await gate.wait(); return Self.page() })
        studio.readVisibleText(app)
        while !gate.entered { await Task.yield() }
        studio.readVisibleText(app)
        studio.stop()
        gate.open()
        try await settled(studio)
        #expect(gate.reads == 1)
        #expect(studio.source == Practice.source && studio.reading == nil)
        #expect(studio.error == Failure.stopped.localizedDescription)
    }

    @Test func nothingIsReadWhileAReviewIsOpen() throws {
        let gate = Gate()
        let studio = Studio(readWindow: { _ in await gate.wait(); return Self.page() })
        let plan = try Proposal(before: studio.snapshot, edits: [Edit("title", "Under review")])
        studio.approval = Approval(content: .apply(plan))
        studio.readVisibleText(app)
        #expect(!studio.pending && gate.reads == 0)
    }

    @Test func onlyARealTopicFocusesTheReading() {
        let studio = Studio()
        #expect(studio.readingTopic.isEmpty)
        for command in [Practice.revision, ExtractiveSlide.command, "Title: Our next chapter", "layout: split", "  "] {
            studio.goal = command
            #expect(studio.readingTopic.isEmpty)
        }
        studio.goal = " Library visits "
        #expect(studio.readingTopic == "Library visits")
        studio.engine = .hosted
        studio.goal = "Title: keep it short"
        #expect(studio.readingTopic == "Title: keep it short")
    }
}
