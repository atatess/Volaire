import Foundation
import AppKit
import Observation
import VolaireAX
import VolaireAuth
import VolaireCore
import VolaireTransport

enum Page: String, CaseIterable { case apps = "Apps", studio = "Studio", inspector = "Inspector", account = "Account" }
enum Engine: String, CaseIterable { case local = "Offline", hosted = "ChatGPT" }

/// The operator's choice for this request only. ChatGPT enforces account settings.
/// Neither choice is a billing parameter, plan setting, or permission to buy credits.
enum PlanUsage: Equatable {
    case pending, includedOnly, allowCredits
    var confirmed: Bool { self != .pending }
}

struct Approval: Identifiable {
    enum Content {
        case probe(PlanProbe, model: String)
        case send(request: String, before: Snapshot, model: String)
        case apply(Proposal, redraft: Bool = false)
        case output(OutputPreview)
    }
    let id = UUID()
    let content: Content
    let source: String

    init(content: Content, source: String = Practice.source) {
        self.content = content
        self.source = source
    }
}

/// The page title can be added to the editable source only by explicit choice.
struct SourceReading: Equatable {
    let app: String
    let window: String
    let passage: VisiblePassage
    let capturedAt: Date
    let pageTitle: String?
}

struct PageSelection: Identifiable {
    let id = UUID()
    let report: WindowReport
    let topic: String
}

struct Event: Identifiable {
    let id = UUID()
    let label: String
    let milliseconds: Int?
    let verified: Bool
}

@MainActor @Observable
final class Studio {
    var page: Page = .apps
    let apps = AppSession()
    var engine: Engine = .local
    var source = Practice.source {
        didSet {
            // An emptied box or the restored sample no longer comes from the app.
            if source == Practice.source || source.allSatisfy(\.isWhitespace) { reading = nil }
        }
    }
    /// Set only while the source text started from another app's visible text.
    private(set) var reading: SourceReading?
    var pageSelection: PageSelection?
    var searchSheet: SearchSheet?
    var editedSinceReading: Bool { reading.map { $0.passage.text != source } ?? false }
    var goal = Practice.example
    var approval: Approval?
    var error: String?
    /// Why the sign-in failed or is not back yet. Unlike `error` it never concerns anything else.
    private(set) var signInIssue: String?
    /// Failed tries to pick up the last sign-in.
    /// How often a saved sign-in could not be picked up.
    @ObservationIgnored private(set) var failures = 0
    @ObservationIgnored private var nap: Task<Void, Never>?
    var model = "" {
        didSet { if model != oldValue { probeTime = nil } }
    }
    private(set) var models: [PlanModel] = []
    private(set) var probeTime: Duration?
    private(set) var catalogPending = false
    var sessionExpiry: Date? { signedIn ? connection.expiresAt : nil }
    /// Whether access is renewed without another sign-in.
    var staysConnected: Bool { signedIn && connection.renewable }
    var selectedModelName: String { models.first { $0.id == model }?.name ?? model }
    var hasSelectedModel: Bool { signedIn && models.contains { $0.id == model } }
    private(set) var active: String?
    private(set) var startedAt = Date()
    private(set) var snapshot: Snapshot
    private(set) var events: [Event] = []
    private(set) var pins: Set<String> = []
    private(set) var live = false
    private(set) var signedIn = false
    private(set) var needsRefresh = false
    private(set) var showAccessHelp = false
    private var outputs: [Destination: OutputConnection] = [:]
    private(set) var draftedSource = Practice.source
    private var manualDraft: Set<String> = []
    @ObservationIgnored private let connectOutput: @Sendable (Destination) async throws -> any Surface
    @ObservationIgnored private let readWindow: @MainActor @Sendable (AppChoice) async throws -> WindowReport

    /// Used only by Find on page, so nothing else can replace the frame under review.
    @ObservationIgnored private let searchDriver: any PageSearching
    @ObservationIgnored private var lastSearch = SearchSetup()
    @ObservationIgnored private var clearing: Task<Void, Never>?

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var lease = Lease()
    @ObservationIgnored private var surface: any Surface
    @ObservationIgnored private var reconciling: Edit?
    @ObservationIgnored private var editing = false
    @ObservationIgnored let connection: any PlanConnecting
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    /// True while a saved sign-in is being picked up again.
    private(set) var resuming = false
    @ObservationIgnored private var resumption: Task<Void, Never>?
    /// Called when the user's ChatGPT session ends, whatever the reason.
    @ObservationIgnored var signedOut: (() -> Void)?
    /// Called when the last sign-in could not be picked up again, or the user starts another one instead.
    @ObservationIgnored var failedToResume: (() -> Void)?
    private let executor = Executor()

    init(first: Snapshot = Snapshot(document: UUID(), controls: Practice.initial), surface: (any Surface)? = nil,
         connection: any PlanConnecting = PlanConnection(),
         connectOutput: @escaping @Sendable (Destination) async throws -> any Surface = { try await $0.connect() },
         readWindow: @escaping @MainActor @Sendable (AppChoice) async throws -> WindowReport = Studio.readOpenWindow,
         searchDriver: any PageSearching = WindowDriver()) {
        snapshot = first
        self.surface = surface ?? Preview(first)
        self.connection = connection
        self.connectOutput = connectOutput
        self.readWindow = readWindow
        self.searchDriver = searchDriver
        connection.ended = { [weak self] in self?.expire() }
    }

    var locked: Bool { active != nil || approval != nil || apps.locked || pageSelection != nil || searchSheet != nil }
    var pending: Bool { active != nil }
    var targetName: String { live ? "Practice window" : "Local preview" }

    func pin(_ id: String) {
        guard !locked else { return }
        if !pins.insert(id).inserted { pins.remove(id) }
    }

    private func record(_ label: String, _ duration: Duration? = nil, verified: Bool = false) {
        let ms = duration.map { d in Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
        events.insert(Event(label: label, milliseconds: ms, verified: verified), at: 0)
        events = Array(events.prefix(30))
    }

    private func start(_ label: String, _ operation: @MainActor @escaping (Lease) async throws -> Void) {
        guard !locked else { return }
        let current = Lease()
        lease = current
        startedAt = Date()
        active = label
        error = nil
        showAccessHelp = false
        work = Task {
            defer { active = nil; work = nil }
            do {
                try current.check()
                try await operation(current)
            } catch {
                showAccessHelp = error as? Failure == .noPermission || error as? WindowReaderError == .notTrusted
                    || error as? DeckError == .permission || error as? TextDocumentError == .noPermission
                if signedIn, case PlanError.rejected(let rejection) = error, rejection.status == 401 {
                    let expired = connection.expiresAt.map { $0 <= Date() } ?? false
                    endSession()
                    self.error = expired ? ConnectionError.expired.localizedDescription : error.localizedDescription
                } else if Task.isCancelled {
                    self.error = Failure.stopped.localizedDescription
                } else {
                    self.error = error.localizedDescription
                }
                record("Paused")
            }
        }
    }

    func stop() {
        pageSelection = nil
        cancelSearch()
        apps.stop()
        lease.cancel()
        if !editing { work?.cancel() }
        approval = nil
        if pending { active = "Stopping…" }
    }

    private func response(_ request: String, model selected: String) async throws -> String {
        guard hasSelectedModel, model == selected else { throw PlanSignInError.planNotGranted }
        do {
            // The Mac may have slept through the renewal.
            if (connection.expiresAt ?? .distantPast) <= Date(), connection.renewable { _ = try await connection.renew() }
            guard let expiry = connection.expiresAt, expiry > Date() else { throw ConnectionError.expired }
            try Task.checkCancellation()
            let reply = try await connection.complete(model: selected, input: request)
            try Task.checkCancellation()
            // Access may have been renewed meanwhile. That is still the same session.
            guard signedIn else { throw ConnectionError.expired }
            guard model == selected else { throw PlanSignInError.planNotGranted }
            return reply
        } catch ConnectionError.expired {
            endSession()
            throw ConnectionError.expired
        }
    }

    func windowResponse(_ request: String, model selected: String) async throws -> String {
        guard active == nil, approval == nil else { throw PlanSignInError.alreadyInProgress }
        do {
            return try await response(request, model: selected)
        } catch {
            if case PlanError.rejected(let rejection) = error, rejection.status == 401 { endSession() }
            throw error
        }
    }

    /// Asks the selected model once which label to follow. Returns its zero-based index, or nil to stop.
    ///
    /// The caller must already have the user's consent for this goal, including credit use, and must limit how
    /// many requests it makes. Pass only text that is safe to share. Every failure throws, with no retry.
    func chooseRoute(topic: String, labels: [String]) async throws -> Int? {
        let planner = try RoutePlanner(topic: topic, labels: labels)
        let session = connection.session
        let reply = try await windowResponse(planner.text, model: model)
        // The same model can be selected again after signing out and back in.
        guard connection.session == session else { throw WindowOperationError.stale }
        return try planner.decode(reply)
    }

    /// Picks up the last sign-in without the browser. Keeps trying while the Mac is offline.
    /// `ready` may delay it, such as until an older copy of Volaire has quit. `keeping` leaves the last
    /// error in place, such as why another sign-in failed.
    func resume(keeping: Bool = false, when ready: (@MainActor () async -> Void)? = nil) {
        guard !signedIn, !resuming, connection.renewable else { return }
        resuming = true
        resumption = Task { [weak self] in
            await ready?()
            var pause = 2.0
            while !Task.isCancelled, let self, !signedIn {
                do {
                    let choices = try await connection.resume()
                    guard !Task.isCancelled else { break }
                    if let choices {
                        try adopt(choices)
                        if !keeping { error = nil; signInIssue = nil }
                    } else { trouble(ConnectionError.expired) }
                    break
                } catch {
                    guard !Task.isCancelled else { break }
                    if !keeping || signInIssue == nil { trouble(error) }
                    failures += 1
                    guard PlanConnection.canRetry(error) else { break }
                    let nap = Task { [pause] () -> Void in try? await Task.sleep(for: .seconds(pause)) }
                    self.nap = nap
                    await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
                    pause = min(60, pause * 2)
                }
            }
            guard !Task.isCancelled, let self else { return }
            resuming = false
            if !signedIn { failedToResume?() }
        }
    }

    /// Waits for a sign-in that is being picked up again, or for the reason why it is not back yet.
    /// Between two tries this starts the next one at once.
    func resumed() async {
        let before = failures
        nap?.cancel()
        while resuming, failures == before, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Whether the sign-in that is being picked up again comes back in so many seconds. One try can fail, or take for ever.
    /// Somebody waits, so the next one comes after a second, or at once if the last has failed before.
    func isBack(within seconds: Double) async -> Bool {
        let end = Date() + seconds
        var known = failures, next = Date()
        while !signedIn, resuming, Date() < end, !Task.isCancelled {
            if failures != known { (known, next) = (failures, Date() + 1) }
            if Date() >= next { nap?.cancel() }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return signedIn
    }

    private func trouble(_ error: any Error) {
        self.error = error.localizedDescription
        signInIssue = self.error
    }

    func dismissSignInIssue() {
        if error == signInIssue { error = nil }
        signInIssue = nil
    }

    private func stopResuming() {
        resumption?.cancel()
        resumption = nil
        resuming = false
    }

    private func adopt(_ choices: [PlanModel]) throws {
        guard let first = choices.first else { throw ConnectionError.noModels }
        guard let expiry = connection.expiresAt, expiry > Date() else { throw PlanSignInError.exchangeFailed }
        models = choices
        model = choices.first { $0.id == "gpt-6.3-astra" }?.id ?? first.id
        signedIn = true
        catalogPending = false
        engine = .hosted
        apps.hosted = true
        scheduleExpiry(expiry)
    }

    func signIn() {
        guard !signedIn, !locked else { return }
        stopResuming()
        if catalogPending, (connection.expiresAt ?? .distantPast) <= Date() {
            guard connection.renewable else { return expire() }
            // The Mac slept past the end of this access. The sign-in itself lasts much longer.
            catalogPending = false
            expiryTask?.cancel()
            return resume()
        }
        failedToResume?()
        // Without an earlier sign-in, Cancel leaves nothing behind.
        let earlier = connection.renewable
        signInIssue = nil
        start(catalogPending ? "Loading models…" : "Connecting…") { [self] current in
            do {
                let choices = try await connection.connect()
                try current.check()
                try adopt(choices)
            } catch {
                catalogPending = PlanConnection.canRetryCatalog(error) && !Task.isCancelled &&
                    (connection.expiresAt ?? .distantPast) > Date()
                if catalogPending, let expiry = connection.expiresAt { scheduleExpiry(expiry) }
                else if connection.renewable, earlier || !Task.isCancelled {
                    // The earlier sign-in still counts, but asking again right away only helps if nothing refused it.
                    if !Task.isCancelled { signInIssue = error.localizedDescription }
                    if Task.isCancelled || PlanConnection.canRetry(error) { resume(keeping: true) }
                } else { endSession() }
                throw error
            }
        }
    }

    /// Renews access five minutes before it ends. The session closes only when OpenAI wants a new sign-in.
    private func scheduleExpiry(_ first: Date) {
        expiryTask?.cancel()
        expiryTask = Task { [weak self, connection] in
            var expiry = first
            var refused = false
            var pause = 5.0
            func lead() -> TimeInterval { min(300, max(0, expiry.timeIntervalSinceNow) / 2) }
            var early = lead()
            var told = false
            do {
                while true {
                    let renews = !refused && connection.renewable
                    let wait = expiry.timeIntervalSinceNow - (renews ? early : 0)
                    if wait > 0 {
                        if await !connection.save(), !told {
                            told = true
                            self?.signInIssue = "macOS did not let Volaire save its sign-in. It works until you quit, then you have to connect again."
                        }
                        // Sleep can stop with the Mac, so check the clock at least every minute.
                        try await Task.sleep(for: .seconds(min(60, wait)))
                        continue
                    }
                    guard renews else { break }
                    do {
                        if let next = try await connection.renew() {
                            expiry = next
                            early = lead()
                            pause = 5
                        } else { refused = true }
                    } catch {
                        // Only a refusal ends the session. Being offline for a while does not.
                        try Task.checkCancellation()
                        try await Task.sleep(for: .seconds(pause))
                        pause = min(60, pause * 2)
                    }
                }
            } catch { return }
            self?.expire()
        }
    }

    func reviewConnectionTest() {
        guard !locked, hasSelectedModel else { return }
        error = nil
        probeTime = nil
        do { approval = Approval(content: .probe(try PlanProbe(), model: model), source: "") }
        catch { self.error = error.localizedDescription }
    }

    private func endSession() {
        stopResuming()
        expiryTask?.cancel()
        expiryTask = nil
        probeTime = nil
        signedIn = false
        catalogPending = false
        models = []
        model = ""
        do { try connection.disconnect() } catch {
            self.error = "Volaire signed out, but could not delete the saved sign-in. It will not be used again."
        }
        apps.hosted = false
        engine = .local
        if apps.review?.request != nil { apps.review = nil }
        signedOut?()
    }

    private func expire() {
        endSession()
        if case .send = approval?.content { approval = nil }
        if case .probe = approval?.content { approval = nil }
        trouble(ConnectionError.expired)
    }

    func disconnect() {
        guard !locked else { return }
        error = nil
        endSession()
    }

    /// Signs out whatever else is going on. Running work stops first.
    func signOut() {
        if locked { stop() }
        error = nil
        signInIssue = nil
        endSession()
    }

    func forgetRegistration() {
        guard !locked else { return }
        disconnect()
        do { try connection.forget() } catch { self.error = error.localizedDescription }
    }

    func toggleTarget() {
        if let window = surface as? PracticeAX {
            start("Closing practice…") { [self] _ in
                await window.close()
                let first = Snapshot(document: UUID(), controls: Practice.initial)
                surface = Preview(first)
                reset(first, live: false)
            }
        } else {
            start("Opening practice…") { [self] current in
                let (window, first) = try await PracticeAX.launch()
                do { try current.check() } catch { await window.close(); throw error }
                surface = window
                reset(first, live: true)
            }
        }
    }

    private func reset(_ first: Snapshot, live: Bool) {
        manualDraft.removeAll()
        draftedSource = Practice.source
        self.live = live
        pins = []
        events = []
        snapshot = first
        reconciling = nil
        needsRefresh = false
        record(live ? "Practice connected" : "Fresh preview")
    }

    func resetPreview() {
        guard !locked, !live else { return }
        let first = Snapshot(document: UUID(), controls: Practice.initial)
        surface = Preview(first)
        reset(first, live: false)
        error = nil
    }

    func useSource(_ text: String) {
        guard !locked else { return }
        setSource(text)
    }

    private func setSource(_ text: String, from reading: SourceReading? = nil) {
        source = text
        self.reading = reading
        if goal == Practice.example || goal == Practice.revision { goal = "" }
        error = nil
        page = .studio
    }

    func importSelection(_ app: AppChoice) {
        start("Reading selection…") { [self] current in
            let report = try await readWindow(app)
            let text = try WindowSelection.selected(in: report)
            try current.check()
            setSource(text)
            if engine == .local && goal.isEmpty { goal = ExtractiveSlide.command }
            record("Selection imported")
        }
    }

    /// Fills the source box from the chosen app's current window. This only
    /// reads. Drafting, sending and writing remain separate, reviewed steps.
    func readVisibleText(_ app: AppChoice) {
        start("Reading visible text…") { [self] current in
            let topic = readingTopic
            let report = try await readWindow(app)
            try current.check()
            if report.needsPageChoice {
                guard !report.readingPages.isEmpty else { throw VisiblePassageError.ambiguousPage }
                pageSelection = PageSelection(report: report, topic: topic)
            } else {
                try useReading(report, topic: topic)
            }
        }
    }

    func choosePage(_ page: ReadingPage, in selection: PageSelection) {
        guard pageSelection?.id == selection.id else { return }
        pageSelection = nil
        do {
            guard !locked, !WindowReader.screenLocked, selection.topic == readingTopic else {
                throw WindowOperationError.stale
            }
            try useReading(selection.report.readingPage(page), topic: selection.topic)
        } catch { self.error = error.localizedDescription }
    }

    private func useReading(_ report: WindowReport, topic: String) throws {
        let passage = try VisiblePassage.extract(from: report, goal: topic)
        setSource(passage.text, from: SourceReading(app: report.appName, window: report.windowTitle,
                                                    passage: passage, capturedAt: report.capturedAt,
                                                    pageTitle: passage.isWeb ? report.readingPages.first?.title : nil))
        if engine == .local && goal.isEmpty { goal = ExtractiveSlide.command }
        record("Visible text read")
    }

    /// An immediate draft may change only the local preview.
    var canDraftFromSearch: Bool { !live && !needsRefresh }

    func beginSearch() {
        guard !locked else { return }
        error = nil
        let topic = lastSearch.topic.isEmpty ? readingTopic : lastSearch.topic
        searchSheet = .setup(SearchSetup(topic: topic, app: lastSearch.app))
    }

    func cancelSearch() {
        guard let sheet = searchSheet else { return }
        searchSheet = nil
        guard case .review = sheet else { return }
        // Let go of the observed window. The next read waits for this.
        clearing = Task { [searchDriver] in await searchDriver.clear() }
    }

    /// Reads the chosen app once to name its page. Nothing scrolls until the review is approved.
    func reviewSearch(_ topic: String, in app: AppChoice, from setup: SearchSetup) {
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchSheet?.id == setup.id, !topic.isEmpty else { return }
        searchSheet = nil
        lastSearch = SearchSetup(topic: topic, app: app)
        start("Reading page…") { [self] current in
            await clearing?.value
            do {
                var frame = try await searchDriver.read([app])
                // A browser may need a moment to expose its page after the first read.
                for delay in [120, 320] {
                    guard frame.windows.contains(where: \.awaitingContent) else { break }
                    try await Task.sleep(for: .milliseconds(delay))
                    frame = try await searchDriver.read([app])
                }
                try current.check()
                searchSheet = .review(try SearchReview(app: app, topic: topic, frame: frame, source: source))
            } catch {
                await searchDriver.clear()
                throw error
            }
        }
    }

    /// Each review allows one search. The source changes only when a passage is found.
    func runSearch(_ search: PageSearch, in review: SearchReview, draft: Bool) {
        guard searchSheet?.id == review.id, review.contains(search) else { return }
        guard review.source == source else {
            cancelSearch()
            error = WindowOperationError.stale.localizedDescription
            return
        }
        searchSheet = nil
        let draft = draft && canDraftFromSearch
        start("Searching page…") { [self] current in
            let result: PageSearchResult
            do {
                result = try await searchDriver.findPassage(search) { [weak self] scrolls in
                    await self?.searched(scrolls, current)
                }
            } catch {
                await searchDriver.clear()
                throw error
            }
            await searchDriver.clear()
            try current.check()
            guard source == review.source, result.page.title == search.page.title,
                  let window = result.frame.windows.first, window.appName == search.app
            else { throw WindowOperationError.stale }
            setSource(result.passage.text, from: SourceReading(
                app: window.appName, window: result.page.title, passage: result.passage,
                capturedAt: window.capturedAt, pageTitle: result.page.title))
            if engine == .local && goal.isEmpty { goal = ExtractiveSlide.command }
            lastSearch = SearchSetup()
            record(result.scrolls == 0 ? "Passage found without scrolling"
                   : "Passage found after \(result.scrolls) \(result.scrolls == 1 ? "scroll" : "scrolls")")
            guard draft else { return }
            active = "Drafting…"
            if try await sync(current) { throw Failure.stale }
            try await draftOffline(ExtractiveSlide.command, source: source, current)
        }
    }

    private func searched(_ scrolls: Int, _ current: Lease) {
        // A late report must not revive a search that ended or was stopped.
        guard lease === current, active != nil, scrolls > 0, (try? current.check()) != nil else { return }
        active = "Searching page · scroll \(min(scrolls, PageSearch.maxScrolls)) of \(PageSearch.maxScrolls)"
    }

    func addPageCredit() {
        guard !locked, let title = reading?.pageTitle, !editedSinceReading else { return }
        source += "\n\nSource: \(title)"
    }

    /// The request can focus a reading, but sample requests and offline
    /// commands say nothing about the page.
    var readingTopic: String {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ![Practice.example, Practice.revision, ExtractiveSlide.command].contains(text) else { return "" }
        if engine == .local, let colon = text.firstIndex(of: ":"),
           snapshot.controls.contains(where: { $0.label.caseInsensitiveCompare(String(text[..<colon])) == .orderedSame }) {
            return ""
        }
        return text
    }

    static func readOpenWindow(_ app: AppChoice) async throws -> WindowReport {
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        guard WindowReader.applications().contains(app) else { throw WindowReaderError.appNotFound }
        let report = try await WindowReader.read(pid: app.id)
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        guard WindowReader.applications().contains(app) else { throw WindowReaderError.appNotFound }
        return report
    }

    func connected(_ destination: Destination) -> Bool { outputs[destination] != nil }

    func forgetOutput(_ destination: Destination) {
        guard !locked else { return }
        outputs.removeValue(forKey: destination)
        error = nil
        record("\(destination.label) disconnected")
    }

    func prepareOutput(_ destination: Destination) {
        guard !live, !needsRefresh else { return }
        start("Reading \(destination.label)…") { [self] current in
            guard draftedSource == source else { throw OutputError.changedSource }
            if outputs[destination] == nil {
                let writer = try await connectOutput(destination)
                let state = try await writer.read()
                try current.check()
                guard state.fileURL == nil else { throw OutputError.disconnected }
                guard (destination == .keynote && state.controls.prefix(3).map(\.value) ==
                       ["Presentation Title", "Presentation Subtitle", "Author and Date"])
                    || (destination == .textEdit && state.value("text").isEmpty) else { throw Failure.stale }
                outputs[destination] = OutputConnection(destination: destination, surface: writer, confirmed: state)
            }
            guard let connection = outputs[destination] else { throw OutputError.disconnected }
            guard !connection.interrupted else { throw OutputError.partial }
            let liveState = try await connection.surface.read()
            try current.check()
            let preview = try connection.preview(draft: snapshot, current: liveState, source: source)
            approval = Approval(content: .output(preview), source: source)
        }
    }

    private func writeOutput(_ output: OutputPreview, lease: Lease) async throws {
        let destination = output.destination
        guard !live, !needsRefresh, snapshot == output.draft, draftedSource == source,
              let connection = outputs[destination] else { throw OutputError.disconnected }
        let before = try await connection.surface.read()
        guard before == output.proposal.before,
              try connection.preview(draft: snapshot, current: before, source: source).proposal == output.proposal
        else { throw Failure.stale }
        try lease.check()
        if let keynote = connection.surface as? KeynoteDocument {
            try await keynote.bringForward(lease, proposal: output.proposal)
        }
        try lease.check()
        editing = true
        defer { editing = false }
        do {
            let final = try await executor.run(output.proposal, on: connection.surface, lease: lease) { [self] receipt in
                await recordOutput(receipt, in: destination)
            }
            outputs[destination]?.recordLocation(final)
            record(output.protected.isEmpty ? "\(destination.label) verified" : "Checked edits · kept \(output.protected.count) fields", verified: true)
        } catch {
            // Each adapter distinguishes a precondition failure from a
            // dispatch with an unknown outcome. Prior receipts remain valid.
            guard error as? Failure == .uncertain else { throw error }
            // A native write can stop between chunks or movement steps. Until
            // the user inspects it, no diff can establish who made a change.
            outputs[destination]?.interrupted = true
            record("Check \(destination.label) for partial edits")
            throw OutputError.partial
        }
    }

    private func recordOutput(_ receipt: Receipt, in destination: Destination) {
        outputs[destination]?.record(receipt)
        outputs[destination]?.writtenSource = source
        record("\(destination.label) · \(receipt.edit.id)", receipt.elapsed, verified: true)
    }

    private func sync(_ current: Lease) async throws -> Bool {
        let fresh = try await surface.read()
        try current.check()
        guard fresh.document == snapshot.document else { throw Failure.stale }
        let changed = fresh != snapshot
        if changed {
            for field in fresh.controls where field.value != snapshot.value(field.id) {
                if reconciling == Edit(field.id, field.value) {
                    record("\(field.label) matches last attempt")
                    continue
                }
                pins.insert(field.id)
                record("Protected \(field.label.lowercased())")
            }
            snapshot = fresh
        }
        reconciling = nil
        needsRefresh = false
        return changed
    }

    func refresh() {
        start("Reading fields…") { [self] current in
            if try await !sync(current) { record("Fields unchanged") }
        }
    }

    func run() {
        guard !needsRefresh else { return }
        if engine == .hosted && !signedIn { page = .account; return }
        let chosen = engine, command = goal.trimmingCharacters(in: .whitespacesAndNewlines), text = source
        start("Reading fields…") { [self] current in
            if try await sync(current) { throw Failure.stale }
            if chosen == .local {
                try await draftOffline(command, source: text, current)
            } else {
                let request = try Planner.request(goal: command, source: text, before: snapshot, pins: pins,
                                                  newSource: draftedSource != text)
                approval = Approval(content: .send(request: request, before: snapshot, model: model), source: text)
            }
        }
    }

    /// Uses no model and no network. Replacing fields edited by hand still needs a review.
    private func draftOffline(_ command: String, source text: String, _ current: Lease) async throws {
        let extract = command == ExtractiveSlide.command
        let plan = try extract ? ExtractiveSlide.proposal(source: text, before: snapshot, pins: pins)
            : Practice.offline(command, source: text, before: snapshot, pins: pins, newSource: draftedSource != text)
        let newDraft = extract || command == Practice.example || command == Practice.revision
        if newDraft && plan.edits.contains(where: { manualDraft.contains($0.id) }) {
            approval = Approval(content: .apply(plan, redraft: true), source: text)
            return
        }
        record(extract ? "Drafted from selected text" : "Offline example or field edit")
        try await apply(plan, current)
        if newDraft { draftedSource = text }
        else { manualDraft.formUnion(plan.edits.map(\.id)) }
    }

    func approve(_ item: Approval, usage: PlanUsage) {
        guard approval?.id == item.id, !pending else { return }
        approval = nil
        if case .probe = item.content {
            // The test uses no Studio document or source text.
        } else if item.source != source {
            error = OutputError.changedSource.localizedDescription
            return
        }
        switch item.content {
        case let .probe(probe, selected):
            guard usage.confirmed, hasSelectedModel, selected == model else { return }
            start("Testing ChatGPT…") { [self] current in
                let start = ContinuousClock.now
                let reply = try await response(probe.prompt.text, model: selected)
                try current.check()
                try probe.validate(reply)
                probeTime = start.duration(to: .now)
            }
        case .output(let preview):
            start("Writing to \(preview.destination.label)…") { [self] current in
                try await writeOutput(preview, lease: current)
            }
        case let .send(request, before, selected):
            guard usage.confirmed, hasSelectedModel, selected == model else { return }
            start("Planning…") { [self] current in
                guard try await !sync(current), snapshot == before else { throw Failure.stale }
                try current.check()
                let start = ContinuousClock.now
                let response = try await self.response(request, model: selected)
                try current.check()
                record("Plan received", start.duration(to: .now))
                let plan = try Planner.decode(response, before: before, pins: pins)
                guard try await !sync(current) else { throw Failure.stale }
                try reviewHosted(plan, source: item.source)
            }
        case let .apply(plan, redraft):
            start("Applying…") { [self] current in
                guard try await !sync(current), snapshot == plan.before else { throw Failure.stale }
                guard source == item.source else { throw OutputError.changedSource }
                if !redraft { try checkCoverage(plan, source: item.source) }
                try await apply(plan, current)
                if redraft { manualDraft.subtract(plan.edits.map(\.id)) }
                else { manualDraft.formUnion(plan.edits.map(\.id)) }
                draftedSource = item.source
            }
        }
    }

    private func checkCoverage(_ plan: Proposal, source text: String) throws {
        guard source == text else { throw OutputError.changedSource }
        guard draftedSource != text else { return }
        var required: Set<String> = ["metric", "detail", "credit"]
        if !pins.contains("title") { required.insert("title") }
        guard plan.suppliedIDs.isSuperset(of: required) else { throw OutputError.changedSource }
    }

    func reviewHosted(_ plan: Proposal, source text: String) throws {
        guard plan.before == snapshot else { throw Failure.stale }
        try checkCoverage(plan, source: text)
        if plan.edits.isEmpty {
            draftedSource = text
            record("No changes needed")
            return
        }
        approval = Approval(content: .apply(plan), source: text)
    }

    private func apply(_ plan: Proposal, _ current: Lease) async throws {
        guard !plan.edits.isEmpty else { record("No changes needed"); return }
        active = "Editing…"
        editing = true
        defer { editing = false }
        do {
            snapshot = try await executor.run(plan, on: surface, unconfirmed: { [self] edit in
                await remember(edit)
            }, lease: current) { [self] receipt in
                await didVerify(receipt)
            }
            record(plan.edits.count == 1 ? "1 field checked" : "\(plan.edits.count) fields checked", verified: true)
        } catch {
            needsRefresh = true
            throw error
        }
    }

    private func remember(_ edit: Edit) { reconciling = edit }

    private func didVerify(_ receipt: Receipt) {
        snapshot = receipt.snapshot
        let name = snapshot.controls.first(where: { $0.id == receipt.edit.id })?.label ?? "Field"
        record("\(name) updated", receipt.elapsed, verified: true)
    }
}

extension Studio {
    var canAcceptDesktopDraft: Bool {
        !locked && !live && !needsRefresh && manualDraft.isEmpty
            && (source.isEmpty || source == Practice.source || (reading != nil && !editedSinceReading))
    }

    /// A panel draft stays inside the local preview. Existing manual edits
    /// or a live document require the full workspace.
    func desktopDraft(_ answer: JourneyResult, from app: String) async throws {
        guard canAcceptDesktopDraft else { throw WindowOperationError.busy }
        let current = Lease()
        lease = current
        active = "Drafting…"
        defer { active = nil }
        try Task.checkCancellation()
        if try await sync(current) { throw Failure.stale }
        try Task.checkCancellation()
        guard manualDraft.isEmpty else { throw WindowOperationError.busy }
        let text = answer.passage.text
        setSource(text, from: SourceReading(app: app, window: answer.pageTitle, passage: answer.passage,
                    capturedAt: answer.capturedAt, pageTitle: answer.pageTitle))
        try await draftOffline(ExtractiveSlide.command, source: text, current)
    }
}
