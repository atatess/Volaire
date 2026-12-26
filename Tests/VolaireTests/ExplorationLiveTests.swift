import AppKit
import Testing
import VolaireAX
import VolaireCore
@testable import Volaire

/// Opt in only with the test apps compiled from Scripts. All expected values
/// and observations come from the fixture processes, independently of AX.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_EXPLORE_FIXTURES"] != nil))
struct ExplorationLiveTests {
    private final class Child {
        let process = Process()
        let output = Pipe()
        init(_ name: String, _ args: [String]) throws {
            let path = try #require(ProcessInfo.processInfo.environment["VOLAIRE_EXPLORE_FIXTURES"])
            process.executableURL = URL(fileURLWithPath: path).appendingPathComponent(name)
            process.arguments = args + ["--timeout", "45"]
            process.standardOutput = output
            try process.run()
        }
        @MainActor func choice() throws -> AppChoice {
            try #require(WindowReader.applications().first { $0.id == process.processIdentifier })
        }
        func stop() { if process.isRunning { process.terminate() } }
        func records() throws -> [[String: Any]] {
            stop()
            let bytes = try #require(try output.fileHandleForReading.readToEnd())
            return try bytes.split(separator: 10).map {
                try #require(try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func stopAndStaleReviewsCannotMoveThePage() async throws {
        let source = try Child("Atlas", ["--seed", "1357"])
        defer { source.stop() }
        try await Task.sleep(for: .milliseconds(1500))
        let choice = try source.choice()
        func review(_ driver: WindowDriver) async throws -> PageSearch {
            var frame = try await driver.read([choice])
            for delay in [120, 320] where frame.windows.first?.awaitingContent == true {
                try await Task.sleep(for: .milliseconds(delay))
                frame = try await driver.read([choice])
            }
            return try PageSearch(topic: "germination cellar jars", in: frame)
        }
        let driver = WindowDriver()
        let original = try await review(driver)
        let stopped = Task {
            try await driver.findPassage(original) { count in
                if count == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await stopped.value }
        await #expect(throws: WindowOperationError.stale) {
            try await driver.findPassage(original) { _ in }
        }
        let pending = try await review(driver)
        let peer = WindowDriver()
        let fresh = try await review(peer)
        let result = try await peer.findPassage(fresh) { _ in }
        try #require(result.scrolls == 1 && result.passage.text.contains("paper envelopes"))
        await #expect(throws: WindowOperationError.stale) {
            try await driver.findPassage(pending) { _ in }
        }
        try await Task.sleep(for: .milliseconds(175))
        let positions = try source.records().compactMap { $0["scrollY"] as? Int }
        #expect(positions.first == 0 && Set(positions).count == 2)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [42, 26471, 991213])
    func locateThenTransfer(seed: Int) async throws {
        let source = try Child("Atlas", ["--seed", String(seed)])
        defer { source.stop() }
        let desk = try Child("Desk", ["--native", "Trial\(Int.random(in: 1...9999))"])
        defer { desk.stop() }
        try await Task.sleep(for: .milliseconds(1500))
        let session = AppSession()
        defer { session.stop() }
        func idle() async throws {
            while session.busy { try await Task.sleep(for: .milliseconds(10)) }
            let problem = session.error
            try #require(problem == nil, "\(problem ?? "")")
        }
        session.setScope(try [source.choice(), desk.choice()])
        try await idle()
        session.goal = "Copy the germination cellar jars results into Tideglass caption"
        session.transfer(model: "", findOnPage: true)
        try await idle()
        let scroll = try #require(session.review)
        guard case .pageSearch = scroll.content else { throw WindowOperationError.unsupported }
        let start = ContinuousClock.now
        session.approve(scroll)
        try await idle()
        print("Trial search to transfer review", start.duration(to: .now))
        let edit = try #require(session.review)
        guard case let .action(step, false) = edit.content else { throw WindowOperationError.unsupported }
        try #require(step.target.app == desk.process.executableURL?.lastPathComponent &&
                     step.target.name == "Tideglass caption" && step.verb == .replace && step.target.value.isEmpty)
        try #require(step.text.contains("percent germination") && step.text.contains("paper envelopes"))
        #expect(!step.text.contains("fake-") && session.log.isEmpty && edit.request == nil)
        session.approve(scroll)
        #expect(!session.busy && session.review?.id == edit.id)
        let writing = ContinuousClock.now
        session.approve(edit)
        try await idle()
        print("Trial field write", writing.duration(to: .now))
        #expect(session.log.first?.verified == true)
        session.approve(edit)
        #expect(!session.busy)
        // Repeat from the revealed view in a separate workspace. A match
        // should require no further scroll and preserve both groups.
        let studio = Studio()
        defer { studio.stop() }
        studio.beginSearch()
        guard case let .setup(setup) = studio.searchSheet else { throw WindowOperationError.stale }
        studio.reviewSearch("germination cellar jars", in: try source.choice(), from: setup)
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        guard case let .review(review) = studio.searchSheet, let search = review.searches.first
        else { throw WindowOperationError.stale }
        studio.runSearch(search, in: review, draft: true)
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        let problem = studio.error
        try #require(problem == nil, "\(problem ?? "")")
        #expect(studio.events.contains { $0.label == "Passage found without scrolling" })
        let detail = studio.snapshot.value("detail")
        #expect(detail.contains("sealed jars") && detail.contains("paper envelopes") && !detail.contains("…"))
        try await Task.sleep(for: .milliseconds(175))
        let readings = try source.records()
        let ready = try #require(readings.first { $0["event"] as? String == "ready" })
        let fact = try #require(ready["fact"] as? String)
        #expect(detail.hasSuffix(String(fact.suffix(12))))
        #expect(ready["factVisible"] as? Bool == false && step.text.contains(fact))
        let states = readings.filter { $0["event"] as? String == "state" }
        #expect(states.first?["scrollY"] as? Int == 0 && states.last?["factVisible"] as? Bool == true)
        #expect(states.allSatisfy { $0["unexpected"] as? Bool == false })
        let edits = try desk.records().filter { $0["event"] as? String == "state" }
        #expect(edits.compactMap { $0["caption"] as? String } == ["", step.text])
        #expect(edits.allSatisfy { ($0["pinActions"] as? Int) == 0 && ($0["chimeActions"] as? Int) == 0 })
    }
}

/// A real, operator-selected public page. Start at the top. Only the
/// reviewed page may scroll. No writes, link presses or model calls.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_NEPTUNE_HOST"] != nil),
      .timeLimit(.minutes(1)))
@MainActor func publicSearchToDraft() async throws {
    let name = ProcessInfo.processInfo.environment["VOLAIRE_NEPTUNE_HOST"]
    let host = try #require(WindowReader.applications().first { $0.name == name })
    let studio = Studio()
    defer { studio.stop() }
    func idle() async throws {
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        let error = studio.error
        try #require(error == nil, "\(error ?? "")")
    }
    studio.beginSearch()
    guard case let .setup(setup) = studio.searchSheet else { throw WindowOperationError.stale }
    studio.reviewSearch("Neptune rotation in hours", in: host, from: setup)
    try await idle()
    guard case let .review(review) = studio.searchSheet,
          let search = review.searches.first(where: { $0.page.title == "Neptune: Facts - NASA Science" })
    else { throw WindowOperationError.stale }
    let start = ContinuousClock.now
    studio.runSearch(search, in: review, draft: true)
    try await idle()
    print("Trial public article search and offline draft", start.duration(to: .now))
    let title = studio.reading?.pageTitle
    let found = studio.source.contains("16 hours")
    let drafted = studio.snapshot.value("detail").contains("16 hours")
        || studio.snapshot.value("metric").contains("16 hours")
    #expect(title == search.page.title && found && drafted)
    let scrolled = studio.events.contains { $0.label.hasPrefix("Passage found after") }
    #expect(scrolled)
}
