import Foundation
import Testing
@testable import Volaire
@testable import VolaireCore

// Synthetic surfaces only. Always inject a fake connector before preparing output.

/// An in-memory destination that logs every dispatch.
private actor FakeDocument: Surface {
    /// What the next write leaves behind before reporting itself unverified.
    enum Fault: Sendable { case landed, partial(String), inFront }

    private(set) var current: Snapshot
    private(set) var writes: [Edit] = []
    private var fault: Fault?
    private var autoSave: (write: Int, url: URL)?

    init(_ initial: Snapshot) { current = initial }
    func read() -> Snapshot { current }
    func assignFile(_ url: URL?) {
        current = Snapshot(document: current.document, controls: current.controls, fileURL: url)
    }
    func assignDuringWrite(_ index: Int, to url: URL) { autoSave = (index, url) }
    func failNextWrite(_ next: Fault) { fault = next }

    /// A change made by the user, outside Volaire's validation.
    func userTypes(_ id: String, _ value: String) {
        guard let index = current.controls.firstIndex(where: { $0.id == id }) else { return }
        current.controls[index].value = value
    }

    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        try lease.check()
        guard current == expecting else { throw Failure.stale }
        switch fault {
        case nil:
            writes.append(edit)
            current = try current.applying(edit)
            if let autoSave, writes.count == autoSave.write { assignFile(autoSave.url) }
        case .inFront:
            fault = nil
            throw TextDocumentError.inFront
        case .landed:
            writes.append(edit)
            current = try current.applying(edit)
            fault = nil
            throw Failure.uncertain
        case .partial(let value):
            writes.append(edit)
            userTypes(edit.id, value)
            fault = nil
            throw Failure.uncertain
        }
    }
}

private actor Receipts {
    private(set) var all: [Receipt] = []
    func add(_ receipt: Receipt) { all.append(receipt) }
}

private func blankDeck() -> Snapshot {
    Snapshot(document: UUID(), controls: [
        Control("title", "Headline", "Presentation Title", limit: 72),
        Control("body", "Explanation", "Presentation Subtitle", limit: 160),
        Control("credit", "Source", "Author and Date", limit: 90),
        Control("spacing", "Body position", "stacked", limit: 7, choices: ["spaced", "stacked"])
    ])
}

private func blankText() -> Snapshot {
    Snapshot(document: UUID(), controls: [Control("text", "Text", "", limit: 900, multiline: true)])
}

private func draft(_ values: [String: String] = [:]) -> Snapshot {
    var result = Snapshot(document: UUID(), controls: Practice.initial)
    for (index, control) in result.controls.enumerated() {
        if let value = values[control.id] { result.controls[index].value = value }
    }
    return result
}

private let secondDraft = [
    "title": "A new headline", "metric": "+17 pts", "detail": "Retention rose.",
    "credit": "SYNTHETIC / Q3", "layout": "split"
]

private func connect(_ destination: Destination) -> (OutputConnection, FakeDocument) {
    let initial = destination == .keynote ? blankDeck() : blankText()
    let document = FakeDocument(initial)
    return (OutputConnection(destination: destination, surface: document, confirmed: initial), document)
}

/// Mirrors `Studio.writeOutput`: only verified receipts are recorded.
private func write(_ preview: OutputPreview, to document: FakeDocument,
                   recording connection: inout OutputConnection) async throws {
    let receipts = Receipts()
    let result: Result<Void, any Error>
    do {
        _ = try await Executor().run(preview.proposal, on: document, lease: Lease()) { await receipts.add($0) }
        result = .success(())
    } catch { result = .failure(error) }
    for receipt in await receipts.all { connection.record(receipt) }
    try result.get()
}

@Suite struct OutputTests {
    // MARK: - Preview derivation

    @Test func keynotePreviewDerivesExactEditsAndWritesNothing() async throws {
        let (connection, document) = connect(.keynote)
        let source = draft(["layout": "split"])
        let preview = try connection.preview(draft: source, current: await document.read())
        #expect(preview.destination == .keynote)
        #expect(preview.draft == source)
        #expect(preview.protected.isEmpty)
        #expect(preview.proposal.edits == [
            Edit("title", "Rider retention"),
            Edit("body", "41% of new riders returned within 30 days in Q2."),
            Edit("credit", "NORTHLINE  /  Q2"),
            Edit("spacing", "spaced")
        ])
        #expect(await document.writes.isEmpty)
    }

    @Test(arguments: [
        ("Key point", "a plain statement.", "a plain statement."),
        ("58%", "58% of riders returned.", "58% of riders returned."),
        ("58%", "of riders returned.", "58% of riders returned."),
        ("24.6 hours", "Rotation takes 24.6 hours.", "Rotation takes 24.6 hours."),
        ("58%", "Retention reached 158%.", "58%  ·  Retention reached 158%."),
        ("58%", "Retention rose.", "58%  ·  Retention rose.")
    ])
    func keynoteExplanationStatesTheMetricOnce(metric: String, detail: String, expected: String) throws {
        let (connection, _) = connect(.keynote)
        let preview = try connection.preview(draft: draft(["metric": metric, "detail": detail]),
                                             current: connection.confirmed)
        #expect(preview.proposal.edits.first { $0.id == "body" }?.value == expected)
    }

    @Test(arguments: [
        ("41%", "Rider retention\n\n41%\n\nDetail.\n\nCredit"),
        ("Key point", "Rider retention\n\nDetail.\n\nCredit")
    ])
    func textEditPreviewIsOneLFSeparatedField(metric: String, expected: String) throws {
        let (connection, _) = connect(.textEdit)
        let preview = try connection.preview(
            draft: draft(["metric": metric, "detail": "Detail.", "credit": "Credit"]),
            current: connection.confirmed)
        #expect(preview.proposal.edits == [Edit("text", expected)])
    }

    // MARK: - Malformed input

    @Test(arguments: Destination.allCases, Practice.initial.map(\.id))
    func incompleteDraftIsRefused(destination: Destination, missing: String) {
        let (connection, _) = connect(destination)
        var removed = draft()
        removed.controls.removeAll { $0.id == missing }
        for broken in [removed, draft([missing: ""])] {
            #expect(throws: OutputError.incomplete) {
                try connection.preview(draft: broken, current: connection.confirmed)
            }
        }
    }

    @Test(arguments: Destination.allCases,
          ["a\rb", "a\r\nb", "a\u{2028}b", "a\u{2029}b", "a\tb", "a\0b", "a\u{202E}b", "a\u{2066}b"])
    func unsupportedCharactersNeverReachAPreview(destination: Destination, title: String) {
        let (connection, _) = connect(destination)
        let label = destination == .keynote ? "Headline" : "Text"
        #expect(throws: Failure.invalidValue(label)) {
            try connection.preview(draft: draft(["title": title]), current: connection.confirmed)
        }
    }

    @Test func keynotePreviewRefusesMultilineAndOversizedHeadlines() {
        let (connection, _) = connect(.keynote)
        for title in ["two\nlines", String(repeating: "a", count: 73), "   "] {
            #expect(throws: Failure.invalidValue("Headline")) {
                try connection.preview(draft: draft(["title": title]), current: connection.confirmed)
            }
        }
    }

    @Test(arguments: Destination.allCases)
    func aDifferentOrReshapedDocumentIsDisconnected(destination: Destination) {
        let (connection, _) = connect(destination)
        let other = Snapshot(document: UUID(), controls: connection.confirmed.controls)
        var missing = connection.confirmed
        missing.controls.removeLast()
        var extra = connection.confirmed
        extra.controls.append(Control("surprise", "Surprise", "x", limit: 1))
        for current in [other, missing, extra] {
            #expect(throws: OutputError.disconnected) {
                try connection.preview(draft: draft(), current: current)
            }
        }
    }

    // MARK: - Manual changes stay protected

    @Test func headlinePinSurvivesLaterRevisionsAndRefreshes() async throws {
        var (connection, document) = connect(.keynote)
        let first = try connection.preview(draft: draft(), current: await document.read())
        try await write(first, to: document, recording: &connection)
        await document.userTypes("title", "My headline")

        let second = try connection.preview(draft: draft(secondDraft), current: await document.read())
        #expect(second.protected == ["Headline"])
        #expect(!second.proposal.edits.contains { $0.id == "title" })
        try await write(second, to: document, recording: &connection)

        // Refresh again after a successful write: the headline must not have
        // been adopted as Volaire's own value.
        var third = secondDraft
        third["title"] = "Yet another headline"
        third["credit"] = "SYNTHETIC / Q4"
        for _ in 0..<2 {
            let preview = try connection.preview(draft: draft(third), current: await document.read())
            #expect(preview.protected == ["Headline"])
            #expect(preview.proposal.edits == [Edit("credit", "SYNTHETIC / Q4")])
        }
        #expect(await document.current.value("title") == "My headline")
        #expect(await document.writes.filter { $0.id == "title" } == [Edit("title", "Rider retention")])
    }

    @Test(arguments: ["My own notes", "", "Rider retention\r\n"])
    func anyUserChangeToTheTextEditDocumentBlocksTheRewrite(typed: String) async throws {
        var (connection, document) = connect(.textEdit)
        let first = try connection.preview(draft: draft(), current: await document.read())
        try await write(first, to: document, recording: &connection)
        await document.userTypes("text", typed)
        let current = await document.read()
        #expect(throws: OutputError.manual) {
            try connection.preview(draft: draft(secondDraft), current: current)
        }
        #expect(await document.writes.count == 1)
    }

    @Test func nothingLeftToWriteIsReportedByCause() async throws {
        var (connection, document) = connect(.keynote)
        let first = try connection.preview(draft: draft(), current: await document.read())
        try await write(first, to: document, recording: &connection)
        let written = await document.read()
        #expect(throws: OutputError.unchanged) {
            try connection.preview(draft: draft(), current: written)
        }
        await document.userTypes("title", "My headline")
        let edited = await document.read()
        #expect(throws: OutputError.manual) {
            try connection.preview(draft: draft(), current: edited)
        }
    }

    @Test func recordAdoptsOnlyTheReceiptedFieldOfTheSameDocument() throws {
        var (connection, _) = connect(.keynote)
        let confirmed = connection.confirmed
        let foreign = Snapshot(document: UUID(), controls: confirmed.controls)
        connection.record(Receipt(edit: Edit("title", "Foreign"), snapshot: foreign, elapsed: .zero))
        connection.record(Receipt(edit: Edit("unknown", "x"), snapshot: confirmed, elapsed: .zero))
        #expect(connection.confirmed == confirmed)

        var observed = confirmed
        observed.controls[0].value = "Typed by user"
        observed.controls[1].value = "Written by Volaire"
        connection.record(Receipt(edit: Edit("body", "Written by Volaire"), snapshot: observed, elapsed: .zero))
        #expect(connection.confirmed.value("body") == "Written by Volaire")
        #expect(connection.confirmed.value("title") == "Presentation Title")
    }

    // MARK: - Exact consent, stale and unconfirmed writes

    @Test(arguments: Destination.allCases)
    func onlyThePreviewedEditsAreDispatchedInOrder(destination: Destination) async throws {
        var (connection, document) = connect(destination)
        let preview = try connection.preview(draft: draft(), current: await document.read())
        try await write(preview, to: document, recording: &connection)
        #expect(await document.writes == preview.proposal.edits)
        #expect(connection.confirmed == (await document.current))
    }

    @Test(arguments: ["title", "body", "credit", "spacing"])
    func aChangeAfterPreviewStopsEveryWrite(field: String) async throws {
        var (connection, document) = connect(.keynote)
        // "focus" leaves spacing out of the edits, so that case is an untouched field.
        let preview = try connection.preview(draft: draft(), current: await document.read())
        await document.userTypes(field, field == "spacing" ? "custom" : "Changed after review")
        await #expect(throws: Failure.stale) {
            try await write(preview, to: document, recording: &connection)
        }
        #expect(await document.writes.isEmpty)
    }

    @Test(arguments: Destination.allCases)
    func anUnconfirmedWriteThatLandedIsNeverSentAgain(destination: Destination) async throws {
        var (connection, document) = connect(destination)
        let confirmed = connection.confirmed
        let preview = try connection.preview(draft: draft(), current: await document.read())
        let attempted = try #require(preview.proposal.edits.first)
        await document.failNextWrite(.landed)
        await #expect(throws: Failure.uncertain) {
            try await write(preview, to: document, recording: &connection)
        }
        #expect(await document.writes == [attempted])
        #expect(connection.confirmed == confirmed)

        let current = await document.read()
        do {
            let retry = try connection.preview(draft: draft(), current: current)
            #expect(!retry.proposal.edits.contains { $0.id == attempted.id })
        } catch {
            #expect(error is OutputError)
        }
    }

    @Test(arguments: Destination.allCases)
    func aPartiallyTypedUnconfirmedValueIsLeftInPlace(destination: Destination) async throws {
        var (connection, document) = connect(destination)
        let preview = try connection.preview(draft: draft(), current: await document.read())
        let attempted = try #require(preview.proposal.edits.first)
        await document.failNextWrite(.partial("Rider ret"))
        await #expect(throws: Failure.uncertain) {
            try await write(preview, to: document, recording: &connection)
        }
        let current = await document.read()
        if destination == .textEdit {
            #expect(throws: OutputError.manual) { try connection.preview(draft: draft(), current: current) }
        } else {
            let retry = try connection.preview(draft: draft(), current: current)
            #expect(!retry.proposal.edits.contains { $0.id == attempted.id })
        }
        #expect(await document.current.value(attempted.id) == "Rider ret")
    }

    // MARK: - Multiline controls

    @Test func onlyAMultilineControlAcceptsLineFeeds() throws {
        let value = "one\n\ntwo\n"
        #expect(try blankText().applying(Edit("text", value)).value("text") == value)
        #expect(throws: Failure.invalidValue("Headline")) {
            try blankDeck().applying(Edit("title", value))
        }
    }

    @Test(arguments: ["\r", "\r\n", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}",
                      "\t", "\0", "\u{7F}", "\u{202A}", "\u{202E}", "\u{2066}", "\u{2069}"])
    func multilineAllowsNoOtherControlOrSeparator(character: String) {
        #expect(throws: Failure.invalidValue("Text")) {
            try blankText().applying(Edit("text", "one\n" + character + "two"))
        }
    }

    @Test func multilineKeepsTheEmptyAndSizeLimits() throws {
        let fits = String(repeating: "a\n", count: 450)
        #expect(try blankText().applying(Edit("text", fits)).value("text") == fits)
        for value in ["\n\n", fits + "a", String(repeating: "界", count: 342)] {
            #expect(throws: Failure.invalidValue("Text")) {
                try blankText().applying(Edit("text", value))
            }
        }
    }

    // MARK: - Keynote keystroke chunks

    @Test(arguments: [
        "", "a", String(repeating: "a", count: 16), String(repeating: "a", count: 17),
        String(repeating: "😀", count: 17), String(repeating: "a", count: 15) + "😀z",
        String(repeating: "👨‍👩‍👧‍👦", count: 4), String(repeating: "🇹🇷", count: 9),
        String(repeating: "e\u{301}", count: 23), String(repeating: "界面テキスト", count: 8),
        "e" + String(repeating: "\u{301}", count: 15)
    ])
    func chunksAreLosslessBoundedAndKeepGraphemesWhole(value: String) throws {
        let chunks = try KeynoteDocument.chunks(value)
        #expect(Array(chunks.joined().unicodeScalars) == Array(value.unicodeScalars))
        #expect(chunks.allSatisfy { !$0.isEmpty && $0.utf16.count <= 16 })
        #expect(chunks.flatMap { Array($0) } == Array(value))
        // Greedy: the next character never fit in the chunk before it.
        for (chunk, next) in zip(chunks, chunks.dropFirst()) {
            #expect(chunk.utf16.count + String(next.prefix(1)).utf16.count > 16)
        }
    }

    @Test func aSurrogatePairAtTheBoundaryMovesWhole() throws {
        let head = String(repeating: "a", count: 15)
        #expect(try KeynoteDocument.chunks(head + "😀z") == [head, "😀z"])
    }

    @Test(arguments: ["", "valid text before "])
    func aGraphemeThatCannotFitOneEventIsRefused(prefix: String) {
        let oversized = "e" + String(repeating: "\u{301}", count: 16)
        #expect(throws: Failure.invalidValue("Keynote text")) {
            try KeynoteDocument.chunks(prefix + oversized)
        }
    }
}

// MARK: - Studio consent, protection and source tracking

extension OutputTests {
    private static let otherSource = """
    Night buses
    Weekend ridership grew from 32% to 48% in March.
    Source: Synthetic pilot report
    """

    @MainActor private func studio() -> (Studio, FakeDocument) {
        let first = draft()
        let document = FakeDocument(first)
        return (Studio(first: first, surface: document), document)
    }

    @MainActor private func settle(_ studio: Studio) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while studio.pending, ContinuousClock.now < deadline { await Task.yield() }
        try #require(!studio.pending)
    }

    @MainActor private func run(_ studio: Studio, _ goal: String) async throws {
        studio.goal = goal
        studio.run()
        try await settle(studio)
    }

    @MainActor private func outputApproval(for studio: Studio) throws -> Approval {
        let (connection, _) = connect(.textEdit)
        return Approval(content: .output(
            try connection.preview(draft: studio.snapshot, current: connection.confirmed)))
    }

    @Test @MainActor func onlyTheApprovalOnScreenCanBeApproved() async throws {
        let (studio, document) = studio()
        let shown = Approval(content: .apply(
            try Proposal(before: studio.snapshot, edits: [Edit("title", "Shown")])))
        let other = Approval(content: .apply(
            try Proposal(before: studio.snapshot, edits: [Edit("title", "Never shown")])))
        studio.approval = shown
        studio.approve(other, usage: .includedOnly)
        studio.approve(try outputApproval(for: studio), usage: .includedOnly)
        #expect(!studio.pending && studio.approval?.id == shown.id)
        #expect(await document.writes.isEmpty)

        studio.approve(shown, usage: .includedOnly)
        try await settle(studio)
        studio.approve(shown, usage: .includedOnly)
        #expect(!studio.pending)
        #expect(await document.writes == [Edit("title", "Shown")])
    }

    @Test @MainActor func stopRevokesAnOutputApproval() throws {
        let (studio, _) = studio()
        let item = try outputApproval(for: studio)
        studio.approval = item
        studio.stop()
        studio.approve(item, usage: .includedOnly)
        #expect(!studio.pending && studio.approval == nil && studio.error == nil)
    }

    @Test @MainActor func outputApprovalWithoutAConnectionFailsClosed() async throws {
        let (studio, document) = studio()
        let item = try outputApproval(for: studio)
        studio.approval = item
        studio.approve(item, usage: .includedOnly)
        try await settle(studio)
        #expect(studio.error == OutputError.disconnected.localizedDescription)
        #expect(!studio.connected(.textEdit) && studio.approval == nil)
        #expect(await document.writes.isEmpty)
    }

    @Test @MainActor func manualHeadlineStaysPinnedThroughSecondRefreshAndDrafts() async throws {
        let (studio, document) = studio()
        await document.userTypes("title", "My headline")

        try await run(studio, Practice.example)
        #expect(studio.error == Failure.stale.localizedDescription)
        #expect(await document.writes.isEmpty)
        #expect(studio.pins == ["title"])

        for _ in 0..<2 {
            studio.refresh()
            try await settle(studio)
            #expect(studio.pins == ["title"])
        }
        try await run(studio, Practice.example)
        #expect(studio.error == nil)
        try await run(studio, Practice.revision)
        #expect(studio.error == nil)
        #expect(studio.snapshot.value("title") == "My headline")
        #expect(await document.writes.allSatisfy { $0.id != "title" })
    }

    @Test @MainActor func onlyASuccessfulDraftAdoptsTheNewSource() async throws {
        let (studio, document) = studio()
        #expect(studio.draftedSource == studio.source)
        studio.useSource(Self.otherSource)
        #expect(studio.draftedSource != studio.source)

        // A direct field edit is not a draft from the new text.
        try await run(studio, "Title: Typed by hand")
        #expect(studio.error == nil)
        #expect(studio.draftedSource != studio.source)

        // Neither is an attempt that found the fields stale.
        await document.userTypes("credit", "Mine")
        try await run(studio, ExtractiveSlide.command)
        #expect(studio.error == Failure.stale.localizedDescription)
        #expect(studio.draftedSource != studio.source)

        // Nor one rejected by a pin.
        try await run(studio, ExtractiveSlide.command)
        #expect(studio.error == Failure.pinned("Credit").localizedDescription)
        #expect(studio.draftedSource != studio.source)

        studio.pin("credit")
        studio.pin("credit")
        #expect(studio.pins == ["credit"])
        studio.pin("credit")
        try await run(studio, ExtractiveSlide.command)
        #expect(studio.error == nil)
        #expect(studio.snapshot.value("title") == "Typed by hand")
        #expect(studio.draftedSource != studio.source)
        let review = try #require(studio.approval)
        studio.approve(review, usage: .pending)
        try await settle(studio)
        #expect(studio.error == nil)
        #expect(studio.draftedSource == Self.otherSource)
    }

    @Test @MainActor func hostedTitleAloneCannotReattributeOldClaims() async throws {
        let (studio, document) = studio()
        studio.useSource(Self.otherSource)
        let plan = try Proposal(before: studio.snapshot, edits: [Edit("title", "Faster travel")])
        let review = Approval(content: .apply(plan), source: studio.source)
        studio.approval = review
        studio.approve(review, usage: .includedOnly)
        try await settle(studio)
        #expect(studio.error == OutputError.changedSource.localizedDescription)
        #expect(studio.draftedSource == Practice.source)
        #expect(await document.writes.isEmpty)
    }

    @Test @MainActor func approvedHostedDraftRetainsExplicitUnchangedClaimsAndProtectsTheTitle() async throws {
        let (studio, _) = studio()
        studio.useSource("Northline Q2: 41% of new riders returned within 30 days.")
        let plan = try Proposal(before: studio.snapshot, edits: [
            Edit("title", "Returning riders"), Edit("metric", "41%"),
            Edit("detail", studio.snapshot.value("detail")), Edit("credit", "Northline Q2")
        ])
        #expect(plan.edits.map(\.id) == ["title", "credit"])
        let review = Approval(content: .apply(plan), source: studio.source)
        studio.approval = review
        studio.approve(review, usage: .includedOnly)
        try await settle(studio)
        #expect(studio.error == nil && studio.draftedSource == studio.source)
        studio.useSource(Self.otherSource)
        try await run(studio, ExtractiveSlide.command)
        #expect(studio.approval != nil)
        #expect(studio.snapshot.value("title") == "Returning riders")
    }

    @Test @MainActor func freshSourceRevokesPendingOutput() async throws {
        let document = FakeDocument(blankDeck())
        let studio = Studio(connectOutput: { _ in document })
        studio.prepareOutput(.keynote)
        try await settle(studio)
        let review = try #require(studio.approval)
        studio.source = Self.otherSource
        studio.approve(review, usage: .pending)
        try await settle(studio)
        #expect(studio.error == OutputError.changedSource.localizedDescription)
        #expect(await document.writes.isEmpty)
    }

    @Test @MainActor func hostedRedraftRequiresHeadlineAndAcceptsUnchangedCoveredFields() throws {
        let (studio, _) = studio()
        studio.useSource(Practice.source + "\n")
        let controls = studio.snapshot.controls
        let values = controls.filter { $0.id != "layout" }.map { Edit($0.id, $0.value) }
        let missing = try Proposal(before: studio.snapshot, edits: values.filter { $0.id != "title" })
        #expect(throws: OutputError.changedSource) {
            try studio.reviewHosted(missing, source: studio.source)
        }
        #expect(studio.draftedSource == Practice.source)
        let complete = try Proposal(before: studio.snapshot, edits: values)
        try studio.reviewHosted(complete, source: studio.source)
        #expect(studio.approval == nil && studio.draftedSource == studio.source)
    }

    @Test(arguments: [1, 2, 3])
    @MainActor func autosaveAtAnyFieldVerifiesItAndPausesBeforeFurtherWrites(index: Int) async throws {
        let document = FakeDocument(blankDeck())
        let studio = Studio(connectOutput: { _ in document })
        let url = URL(fileURLWithPath: "/synthetic/night.key")
        await document.assignDuringWrite(index, to: url)
        studio.prepareOutput(.keynote)
        try await settle(studio)
        let item = try #require(studio.approval)
        studio.approve(item, usage: .pending)
        try await settle(studio)
        #expect(await document.writes.count == index)
        if index < 3 {
            #expect(studio.error == Failure.fileAssigned.localizedDescription)
            await document.userTypes("title", "I changed this")
            studio.prepareOutput(.keynote)
            try await settle(studio)
            let remainder = try #require(studio.approval)
            guard case .output(let review) = remainder.content else { throw Failure.invalidPlan }
            #expect(review.proposal.before.fileURL == url)
            #expect(review.protected == ["Headline"])
            #expect(review.proposal.edits.map(\.id) == Array(["title", "body", "credit"].dropFirst(index)))
            studio.approve(remainder, usage: .pending)
            try await settle(studio)
            #expect(await document.current.value("title") == "I changed this")
        }
        #expect(studio.error == nil && studio.events.first?.verified == true)
        #expect(await document.writes.map(\.id) == ["title", "body", "credit"])
        for replacement in [URL(fileURLWithPath: "/synthetic/different.key"), nil] {
            await document.assignFile(replacement)
            studio.prepareOutput(.keynote)
            try await settle(studio)
            #expect(studio.error == OutputError.disconnected.localizedDescription)
            #expect(studio.approval == nil)
        }
        #expect(await document.writes.count == 3)
    }

    @Test @MainActor func locationAssignedWhileReviewingRequiresNewApproval() async throws {
        let document = FakeDocument(blankText())
        let studio = Studio(connectOutput: { _ in document })
        studio.prepareOutput(.textEdit)
        try await settle(studio)
        let old = try #require(studio.approval)
        let url = URL(fileURLWithPath: "/synthetic/unique-private-filename.rtf")
        await document.assignFile(url)
        studio.approve(old, usage: .pending)
        try await settle(studio)
        #expect(studio.error == Failure.stale.localizedDescription)
        #expect(await document.writes.isEmpty)
        studio.prepareOutput(.textEdit)
        try await settle(studio)
        let replacement = try #require(studio.approval)
        guard case .output(let review) = replacement.content else { throw Failure.invalidPlan }
        #expect(review.proposal.before.fileURL == url)
        let request = try Planner.request(goal: "Change", source: "Example", before: review.proposal.before, pins: [])
        #expect(!request.contains("unique-private-filename"))
        studio.approve(replacement, usage: .pending)
        try await settle(studio)
        #expect(studio.error == nil)
        studio.resetPreview()
        #expect(studio.connected(.textEdit))
        #expect(await document.writes.count == 1)
    }

    @Test @MainActor func initialEnrollmentNeverAcceptsASavedFile() async throws {
        let document = FakeDocument(blankDeck())
        let studio = Studio(connectOutput: { _ in document })
        await document.assignFile(URL(fileURLWithPath: "/synthetic/existing.key"))
        studio.prepareOutput(.keynote)
        try await settle(studio)
        #expect(studio.error == OutputError.disconnected.localizedDescription)
        #expect(!studio.connected(.keynote))
        #expect(studio.approval == nil)
        #expect(await document.writes.isEmpty)
    }

    @Test @MainActor func uncertainWriteBlocksFurtherSendsEvenWhenPartialLooksManual() async throws {
        let document = FakeDocument(blankDeck())
        let studio = Studio(connectOutput: { _ in document })
        await document.failNextWrite(.partial("Rider ret"))
        studio.prepareOutput(.keynote)
        try await settle(studio)
        let review = try #require(studio.approval)
        studio.approve(review, usage: .pending)
        try await settle(studio)
        #expect(studio.error == OutputError.partial.localizedDescription)
        studio.prepareOutput(.keynote)
        try await settle(studio)
        #expect(studio.error == OutputError.partial.localizedDescription)
        #expect(studio.approval == nil)
        #expect(await document.writes.count == 1)
        #expect(await document.current.value("title") == "Rider ret")
    }

    @Test @MainActor func preflightRefusalAllowsAFreshReview() async throws {
        let document = FakeDocument(blankText())
        let studio = Studio(connectOutput: { _ in document })
        await document.failNextWrite(.inFront)
        studio.prepareOutput(.textEdit)
        try await settle(studio)
        let review = try #require(studio.approval)
        studio.approve(review, usage: .pending)
        try await settle(studio)
        #expect(studio.error == TextDocumentError.inFront.localizedDescription)
        #expect(await document.writes.isEmpty)
        studio.prepareOutput(.textEdit)
        try await settle(studio)
        let retry = try #require(studio.approval)
        #expect(retry.id != review.id)
        studio.approve(retry, usage: .pending)
        try await settle(studio)
        #expect(studio.error == nil && studio.events.first?.verified == true)
        #expect(await document.writes.count == 1)
    }

    @Test func manualFactAndSourceConflictsRefuseACombinedWrite() async throws {
        var (connection, document) = connect(.keynote)
        let first = try connection.preview(draft: draft(), current: await document.read())
        try await write(first, to: document, recording: &connection)
        connection.writtenSource = Practice.source
        await document.userTypes("credit", "Edited credit")
        let current = await document.read()
        #expect(throws: OutputError.mixedClaim) {
            try connection.preview(draft: draft(secondDraft), current: current, source: Practice.source)
        }
        #expect(throws: OutputError.newSource) {
            try connection.preview(draft: draft(secondDraft), current: current, source: Self.otherSource)
        }
    }

    @Test @MainActor func resettingThePreviewDoesNotClaimTheCustomSource() async throws {
        let (studio, _) = studio()
        studio.useSource(Self.otherSource)
        try await run(studio, ExtractiveSlide.command)
        studio.resetPreview()
        #expect(studio.source == Self.otherSource)
        #expect(studio.draftedSource == Practice.source)
    }

    @Test(arguments: [Practice.example, Practice.example + " ", Practice.revision + "\n"])
    @MainActor func acceptedSampleCommandAdoptsItsSource(goal: String) async throws {
        let (studio, _) = studio()
        studio.useSource(Self.otherSource)
        try await run(studio, ExtractiveSlide.command)
        studio.useSource(Practice.source)
        try await run(studio, goal)
        #expect(studio.error == nil)
        #expect(studio.draftedSource == Practice.source)
        #expect(studio.snapshot.value("title") == (goal.hasPrefix(Practice.revision) ? "Rider retention" : "More riders are coming back"))
    }
}
