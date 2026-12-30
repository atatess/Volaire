import CoreGraphics
import Foundation
import Testing
import VolaireAX
import VolaireCore
@testable import Volaire

// Fictional pages only. Nothing here reads the screen, scrolls an app or uses the network.

private let bounds = CGRect(x: 0, y: 0, width: 950, height: 720)
private let intro = "This annual report describes the harbour and its piers."
private let ferries = "Ferry departures rose from 30 to 48 per week."
private let topic = "ferry departures"

private func window(_ text: String = intro, pages: [String] = ["Harbour report"], app: String = "Reader",
                    webContentMissing: Bool = false) -> WindowReport {
    func row(_ id: Int, _ parent: Int?, _ role: String, _ label: String = "", value: String = "",
             _ frame: CGRect) -> ObservedElement {
        ObservedElement(id: id, role: role, label: label, value: value, enabled: true, actions: [],
                        parentID: parent, depth: parent == nil ? 0 : 1, frame: frame)
    }
    var rows = [row(0, nil, "AXWindow", "Signed in as Robin", bounds)]
    let width = bounds.width / CGFloat(max(pages.count, 1))
    for (index, title) in pages.enumerated() {
        let area = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
        rows.append(row(rows.count, 0, "AXWebArea", title, area))
        rows.append(row(rows.count, rows.count - 1, "AXStaticText", value: text,
                        CGRect(x: area.minX + 20, y: 120, width: width - 40, height: 40)))
    }
    return WindowReport(appName: app, windowTitle: "Signed in as Robin", elements: rows, truncated: false,
                        webContentMissing: webContentMissing)
}

/// Like the real driver, it accepts a search only for its latest frame, and only once.
private actor FakeSearcher: PageSearching {
    enum Outcome { case found(String), foundElsewhere, fail(any Error & Sendable) }

    private let reports: [WindowReport]
    private let outcome: Outcome
    private let scrolls: Int
    private let holds: Bool
    private var frame: WorkspaceFrame?
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var reads: [[AppChoice]] = []
    private(set) var searches: [PageSearch] = []
    private(set) var performed = 0
    private(set) var clears = 0
    private(set) var report: (@Sendable (Int) async -> Void)?

    init(_ reports: WindowReport..., outcome: Outcome = .found(ferries), scrolls: Int = 2, holds: Bool = false) {
        self.reports = reports.isEmpty ? [window()] : reports
        self.outcome = outcome
        self.scrolls = scrolls
        self.holds = holds
    }

    var holding: Bool { waiting != nil }
    var hasFrame: Bool { frame != nil }
    func release() {
        waiting?.resume()
        waiting = nil
    }

    func read(_ apps: [AppChoice]) throws -> WorkspaceFrame {
        reads.append(apps)
        let next = WorkspaceFrame(windows: [reports[min(reads.count, reports.count) - 1]], targets: [])
        frame = next
        return next
    }

    func perform(_ step: WindowStep) throws -> WindowReceipt {
        performed += 1
        throw WindowOperationError.unsupported
    }

    func clear() {
        clears += 1
        frame = nil
    }

    func findPassage(_ search: PageSearch,
                     progress: @escaping @Sendable (Int) async -> Void) async throws -> PageSearchResult {
        searches.append(search)
        guard let current = frame, current.id == search.frameID else { throw WindowOperationError.stale }
        frame = nil
        report = progress
        for count in stride(from: 1, through: scrolls, by: 1) { await progress(count) }
        if holds { await withCheckedContinuation { waiting = $0 } }
        switch outcome {
        case .fail(let error): throw error
        case .found(let text): return try found(text, titled: search.page.title)
        case .foundElsewhere: return try found(ferries, titled: "Another page")
        }
    }

    private func found(_ text: String, titled title: String) throws -> PageSearchResult {
        let fresh = window(text, pages: [title])
        let page = try #require(fresh.readingPages.first)
        let passage = try VisiblePassage.extract(from: fresh.readingPage(page), goal: topic)
        return PageSearchResult(frame: WorkspaceFrame(windows: [fresh], targets: []), page: page,
                                passage: passage, scrolls: scrolls)
    }
}

@Suite @MainActor struct StudioSearchTests {
    private let app = AppChoice(id: 4242, name: "Reader", bundleID: "test.reader")

    private func until(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while await !condition(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(await condition())
    }

    private func settled(_ studio: Studio) async throws { try await until { !studio.pending } }

    private func read(_ studio: Studio, topic text: String = topic) async throws {
        studio.beginSearch()
        guard case .setup(let setup) = studio.searchSheet else {
            Issue.record("Setup did not open")
            return
        }
        studio.reviewSearch(text, in: app, from: setup)
        try await settled(studio)
    }

    private func review(_ studio: Studio) async throws -> SearchReview {
        try await read(studio)
        guard case .review(let review) = studio.searchSheet else {
            throw studio.error.map { Unexpected(message: $0) } ?? Unexpected(message: "No review")
        }
        return review
    }

    private struct Unexpected: Error { let message: String }

    @Test func aReviewNamesThePageBeforeAnythingScrolls() async throws {
        let driver = FakeSearcher()
        let studio = Studio(searchDriver: driver)
        studio.beginSearch()
        #expect(studio.locked && !studio.pending)
        #expect(await driver.reads.isEmpty)
        studio.cancelSearch()

        let review = try await review(studio)
        #expect(!review.mustChoose && review.searches.map(\.page.title) == ["Harbour report"])
        #expect(review.app == app && review.topic == topic)
        #expect(await driver.reads == [[app]])
        #expect(await driver.searches.isEmpty)
        #expect(studio.source == Practice.source && studio.locked)
    }

    @Test func aFoundPassageFillsTheSourceAndNothingElse() async throws {
        let driver = FakeSearcher()
        let studio = Studio(searchDriver: driver)
        let before = studio.snapshot
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: false)
        try await settled(studio)
        #expect(studio.error == nil)
        #expect(studio.source == ferries)
        #expect(studio.reading?.pageTitle == "Harbour report" && studio.reading?.window == "Harbour report")
        #expect(studio.snapshot == before && studio.draftedSource == Practice.source)
        #expect(studio.approval == nil && studio.searchSheet == nil && !studio.locked)
        #expect(studio.events.first?.label == "Passage found after 2 scrolls")
        #expect(await driver.performed == 0)
        #expect(await !driver.hasFrame)
        // The credit is added only when asked for.
        #expect(!studio.source.contains("Harbour report"))
        studio.addPageCredit()
        #expect(studio.source == ferries + "\n\nSource: Harbour report")
    }

    @Test func draftingStaysInTheLocalPreview() async throws {
        let studio = Studio(searchDriver: FakeSearcher())
        // Even with ChatGPT chosen, no request is prepared.
        studio.engine = .hosted
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: true)
        try await settled(studio)
        #expect(studio.error == nil && studio.approval == nil)
        #expect(studio.source == ferries && studio.draftedSource == ferries)
        #expect(studio.snapshot.controls.contains { $0.value.contains("48") })
    }

    @Test func draftingKeepsPinnedFieldsAndAsksBeforeReplacingManualEdits() async throws {
        let studio = Studio(searchDriver: FakeSearcher())
        studio.goal = "Title: My own headline"
        studio.run()
        try await settled(studio)
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: true)
        try await settled(studio)
        guard case .apply(_, redraft: true) = studio.approval?.content else {
            Issue.record("Manual edits were not reviewed")
            return
        }
        #expect(studio.snapshot.value("title") == "My own headline" && studio.source == ferries)

        let pinned = Studio(searchDriver: FakeSearcher())
        let title = pinned.snapshot.value("title")
        pinned.pin("title")
        let second = try await self.review(pinned)
        pinned.runSearch(second.searches[0], in: second, draft: true)
        try await settled(pinned)
        #expect(pinned.error == nil && pinned.snapshot.value("title") == title)
        #expect(pinned.draftedSource == ferries)
    }

    @Test func aFailedSearchKeepsTheSourceAndTheDraft() async throws {
        let errors: [any Error & Sendable] = [VisiblePassageError.noMatch, WindowOperationError.uncertain]
        for error in errors {
            let driver = FakeSearcher(outcome: .fail(error))
            let studio = Studio(searchDriver: driver)
            studio.useSource("My own text")
            studio.goal = "Compare the piers"
            let before = studio.snapshot
            let review = try await review(studio)
            studio.runSearch(review.searches[0], in: review, draft: true)
            try await settled(studio)
            #expect(studio.error == error.localizedDescription)
            #expect(studio.source == "My own text" && studio.goal == "Compare the piers" && studio.reading == nil)
            #expect(studio.snapshot == before && studio.draftedSource == Practice.source)
            #expect(await !driver.hasFrame)
            // The topic is still there for another try.
            studio.beginSearch()
            guard case .setup(let setup) = studio.searchSheet else {
                Issue.record("Setup did not reopen")
                return
            }
            #expect(setup.topic == topic && setup.app == app)
        }
    }

    @Test func aPassageTooHardToDraftKeepsThePreviousSlide() async throws {
        let long = "Ferry departures " + String(repeating: "changed across the northern and southern piers ", count: 12)
            + "in May."
        let studio = Studio(searchDriver: FakeSearcher(outcome: .found(long)))
        let before = studio.snapshot
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: true)
        try await settled(studio)
        #expect(studio.error != nil && studio.reading != nil)
        #expect(studio.snapshot == before)
        // The old slide can't be sent as if it came from the new passage.
        #expect(studio.draftedSource != studio.source)
    }

    @Test func aResultFromAnotherPageIsRejected() async throws {
        let studio = Studio(searchDriver: FakeSearcher(outcome: .foundElsewhere))
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: true)
        try await settled(studio)
        #expect(studio.error == WindowOperationError.stale.localizedDescription)
        #expect(studio.source == Practice.source && studio.reading == nil)
    }

    @Test func severalPagesNeedAnExplicitChoice() async throws {
        let driver = FakeSearcher(window(pages: ["Workspace", "Harbour report"]))
        let studio = Studio(searchDriver: driver)
        let review = try await review(studio)
        #expect(review.mustChoose)
        #expect(review.searches.map(\.page.title) == ["Workspace", "Harbour report"])
        studio.runSearch(review.searches[1], in: review, draft: false)
        try await settled(studio)
        #expect(studio.error == nil && studio.reading?.pageTitle == "Harbour report")
        #expect(await driver.searches.map(\.page.title) == ["Harbour report"])
    }

    @Test func anApprovalWorksOnceAndOnlyForItsOwnReview() async throws {
        let driver = FakeSearcher(holds: true)
        let studio = Studio(searchDriver: driver)
        let old = try await review(studio)
        studio.cancelSearch()
        #expect(!studio.locked)
        try await until { await driver.clears == 1 }

        let current = try await review(studio)
        studio.runSearch(old.searches[0], in: old, draft: false)
        studio.runSearch(old.searches[0], in: current, draft: false)
        #expect(!studio.pending && studio.searchSheet?.id == current.id)
        studio.runSearch(current.searches[0], in: current, draft: false)
        studio.runSearch(current.searches[0], in: current, draft: false)
        try await until { await driver.holding }
        await driver.release()
        try await settled(studio)
        studio.runSearch(current.searches[0], in: current, draft: false)
        #expect(!studio.pending)
        #expect(await driver.searches.count == 1)
        #expect(studio.source == ferries)
    }

    @Test func aSourceChangedDuringReviewIsNotReplaced() async throws {
        let driver = FakeSearcher()
        let studio = Studio(searchDriver: driver)
        let review = try await review(studio)
        studio.source = "Typed meanwhile"
        studio.runSearch(review.searches[0], in: review, draft: true)
        #expect(!studio.pending && !studio.locked)
        #expect(studio.error == WindowOperationError.stale.localizedDescription)
        #expect(studio.source == "Typed meanwhile")
        #expect(await driver.searches.isEmpty)
    }

    @Test func stoppingDiscardsALateMatchAndLateProgress() async throws {
        let driver = FakeSearcher(holds: true)
        let studio = Studio(searchDriver: driver)
        let before = studio.snapshot
        let review = try await review(studio)
        studio.runSearch(review.searches[0], in: review, draft: true)
        try await until { await driver.holding }
        #expect(studio.active == "Searching page · scroll 2 of \(PageSearch.maxScrolls)")
        studio.stop()
        let progress = try #require(await driver.report)
        await progress(3)
        #expect(studio.active == "Stopping…")
        await driver.release()
        try await settled(studio)
        await progress(4)
        #expect(studio.active == nil && !studio.locked)
        #expect(studio.error == Failure.stopped.localizedDescription)
        #expect(studio.source == Practice.source && studio.snapshot == before)
        #expect(await !driver.hasFrame)
    }

    @Test func stoppingDuringAReviewClosesItWithoutScrolling() async throws {
        let driver = FakeSearcher()
        let studio = Studio(searchDriver: driver)
        let review = try await review(studio)
        studio.stop()
        #expect(studio.searchSheet == nil && !studio.locked)
        studio.runSearch(review.searches[0], in: review, draft: false)
        #expect(!studio.pending)
        try await until { await !driver.hasFrame }
        #expect(await driver.searches.isEmpty)
    }

    @Test func pagesThatCannotBeSearchedNeverReachAReview() async throws {
        for report in [window(webContentMissing: true), window(pages: []), window(pages: [""]),
                       window(pages: ["Report", "Report"])] {
            let driver = FakeSearcher(report)
            let studio = Studio(searchDriver: driver)
            try await read(studio)
            #expect(studio.searchSheet == nil && studio.error != nil)
            #expect(await driver.searches.isEmpty)
            #expect(await !driver.hasFrame)
        }
    }

    @Test func aPageThatIsStillLoadingGetsAnotherRead() async throws {
        let driver = FakeSearcher(window(webContentMissing: true), window())
        let studio = Studio(searchDriver: driver)
        _ = try await review(studio)
        #expect(await driver.reads.count == 2)
    }

    @Test func aBlankTopicOrAnotherReviewReadsNothing() async throws {
        let driver = FakeSearcher()
        let studio = Studio(searchDriver: driver)
        try await read(studio, topic: " \n")
        #expect(!studio.pending && studio.searchSheet != nil)
        studio.cancelSearch()
        studio.approval = Approval(content: .apply(try Proposal(before: studio.snapshot,
                                                                edits: [Edit("title", "Under review")])))
        studio.beginSearch()
        #expect(studio.searchSheet == nil)
        #expect(await driver.reads.isEmpty)
    }

    @Test func theRequestSuggestsATopic() {
        let studio = Studio(searchDriver: FakeSearcher())
        studio.goal = "Ferry departures"
        studio.beginSearch()
        guard case .setup(let setup) = studio.searchSheet else {
            Issue.record("Setup did not open")
            return
        }
        #expect(setup.topic == "Ferry departures" && setup.app == nil)
    }
}
