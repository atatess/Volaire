import AppKit
import Testing
import VolaireCore
import VolaireAX
@testable import Volaire

/// Opt in with the example concert table in the W3C tables tutorial on screen.
/// Set VOLAIRE_FIND_TABLE=1 to start at the top and allow a reviewed page search.
/// Reads the named host and writes only to a fresh native fixture. No network.
/// Keep live hosts out of assertion dumps. Swift Testing can expand the
/// entire session including unrelated controls in the surrounding window.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_PUBLIC_PAGE_HOST"] != nil),
      .timeLimit(.minutes(1)))
@MainActor func publicTableToNativeField() async throws {
    let env = ProcessInfo.processInfo.environment
    let host = try #require(WindowReader.applications().first { $0.name == env["VOLAIRE_PUBLIC_PAGE_HOST"] })
    let binary = try #require(env["VOLAIRE_PASSAGE_FIXTURES"])
    let child = Process()
    let pipe = Pipe()
    child.executableURL = URL(fileURLWithPath: binary).appendingPathComponent("Desk")
    child.arguments = ["--native", String(Int.random(in: 100000...999999)), "--timeout", "45"]
    child.standardOutput = pipe
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    try await Task.sleep(for: .seconds(1))
    let desk = try #require(WindowReader.applications().first { $0.id == child.processIdentifier })
    let session = AppSession()
    defer { session.stop() }
    func settle() async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        let error = session.error
        try #require(error == nil, "\(error ?? "Window unavailable")")
    }
    session.setScope([host, desk])
    try await settle()
    guard let report = session.frame?.windows.first else { throw WindowOperationError.unsupported }
    let page = report.readingPages.first { $0.title.hasPrefix("Tables with One Header") }
    let matches = page != nil || (!report.needsPageChoice && report.windowTitle.contains("Tables with One Header"))
    try #require(matches, "Show the public concert table in the selected host.")
    session.goal = "Copy The Obelisks into Tideglass caption"
    let finding = env["VOLAIRE_FIND_TABLE"] == "1"
    let searchStart = ContinuousClock.now
    session.transfer(model: "", page: page, findOnPage: finding)
    if finding {
        guard let review = session.review, case .pageSearch = review.content else {
            throw WindowOperationError.unsupported
        }
        let alreadyVisible = try? VisiblePassage.extract(from: report.readingPage(page), goal: "The Obelisks")
        try #require(alreadyVisible?.text.contains("The Obelisks") != true)
        session.approve(review)
        try await settle()
        print("Trial search to table review", searchStart.duration(to: .now))
    }
    let proposed = session.review
    let item = try #require(proposed, "\(session.error ?? "No proposal")")
    guard case let .action(step, false) = item.content else { throw WindowOperationError.unsupported }
    let expected = "Date | Event | Venue · 24 March | The Obelisks | West Wing"
    let correct = item.selection.isEmpty && step.target.app == desk.name && step.target.value.isEmpty &&
        step.target.name == "Tideglass caption" && step.verb == .replace && step.text == expected
    try #require(correct, "The visible header and exact row must agree before writing.")
    let start = ContinuousClock.now
    session.approve(item)
    try await settle()
    print("Public website to native field", start.duration(to: .now))
    let verified = session.log.first?.verified
    #expect(verified == true)
    try await Task.sleep(for: .milliseconds(110))
    child.terminate()
    let records = try #require(try pipe.fileHandleForReading.readToEnd())
    let captions = try records.split(separator: 10).compactMap { line in
        (try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])?["caption"] as? String
    }
    #expect(captions == ["", expected])
}

/// With the NASA Mars article in view, check that Studio can extract and
/// draft a real comparison. A separate opt-in requires a new, blank deck.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_MARS_HOST"] != nil),
      .timeLimit(.minutes(1)))
@MainActor func publicComparisonToSlide() async throws {
    let env = ProcessInfo.processInfo.environment
    let host = try #require(WindowReader.applications().first { $0.name == env["VOLAIRE_MARS_HOST"] })
    let studio = Studio()
    func settled() async throws {
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        let error = studio.error
        try #require(error == nil, "\(error ?? "Draft failed")")
    }
    if env["VOLAIRE_FIND_MARS"] == "1" {
        studio.beginSearch()
        guard case let .setup(setup) = studio.searchSheet else { throw WindowOperationError.stale }
        studio.reviewSearch("Mars rotation in hours", in: host, from: setup)
        try await settled()
        guard case let .review(review) = studio.searchSheet,
              let search = review.searches.first(where: { $0.page.title == "Mars: Facts - NASA Science" })
        else { throw WindowOperationError.stale }
        let start = ContinuousClock.now
        studio.runSearch(search, in: review, draft: false)
        try await settled()
        let moved = studio.events.contains { $0.label.hasPrefix("Passage found after") }
        try #require(moved)
        print("Trial search to comparison", start.duration(to: .now))
    } else {
        studio.goal = "Compare rotation in hours"
        studio.readVisibleText(host)
        try await settled()
        if let selection = studio.pageSelection {
            let selected = selection.report.readingPages.first { $0.title == "Mars: Facts - NASA Science" }
            let page = try #require(selected)
            studio.choosePage(page, in: selection)
        }
    }
    let matches = studio.reading?.pageTitle == "Mars: Facts - NASA Science" &&
        studio.source.contains("24.6 hours") && studio.source.contains("23.9 hours")
    try #require(matches, "Show the complete NASA rotation comparison.")
    studio.addPageCredit()
    studio.goal = ExtractiveSlide.command
    studio.run()
    try await settled()
    let draft = studio.snapshot
    try #require(draft.value("title") == "Orbit and Rotation")
    try #require(draft.value("metric") == "24.6 hours")
    try #require(draft.value("detail").contains("24.6 hours") && draft.value("detail").contains("23.9 hours"))
    try #require(draft.value("credit") == "Source: Mars: Facts - NASA Science")
    guard env["VOLAIRE_MARS_NEW_DECK"] == "1" else { return }

    func write(revision: Bool) async throws {
        studio.prepareOutput(.keynote)
        try await settled()
        let review = try #require(studio.approval)
        guard case .output(let preview) = review.content, preview.destination == .keynote else {
            throw WindowOperationError.unsupported
        }
        if revision {
            try #require(preview.proposal.edits.map(\.id) == ["spacing"])
            try #require(preview.proposal.before.value("title") == draft.value("title"))
        } else {
            let edits = Dictionary(uniqueKeysWithValues: preview.proposal.edits.map { ($0.id, $0.value) })
            try #require(edits["title"] == draft.value("title") && edits["credit"] == draft.value("credit"))
            try #require(edits["body"] == draft.value("detail"))
        }
        let start = ContinuousClock.now
        studio.approve(review, usage: .pending)
        try await settled()
        try #require(studio.events.first?.verified == true)
        print(revision ? "Layout revision" : "Keynote output", start.duration(to: .now))
    }
    try await write(revision: false)
    studio.pin("title")
    studio.goal = draft.value("layout") == "focus" ? "Layout: split" : "Layout: focus"
    studio.run()
    try await settled()
    try await write(revision: true)
}
