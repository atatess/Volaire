import AppKit
import Observation
import VolaireAX

/// A correction supersedes all future work from an older revision, but a
/// dispatched write must settle before the next request can start.
@MainActor @Observable
final class DesktopSession {
    typealias Runner = @Sendable (DesktopGoal, RouteChooser?, @escaping JourneyProgress) async throws -> JourneyResult
    private let studio: Studio
    private let execute: Runner?
    @ObservationIgnored private var driver = WindowDriver()
    @ObservationIgnored private var source: AppChoice?
    private let apps: @MainActor () -> [AppChoice]
    private(set) var running = false
    private(set) var status = ""
    private(set) var result = ""
    private(set) var error: String?
    private(set) var shared: [[String]] = []
    private(set) var screenActivity: ScreenActivity?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var work: Task<Void, Never>?

    init(studio: Studio, apps: @escaping @MainActor () -> [AppChoice] = WindowReader.applications,
         execute: Runner? = nil) {
        self.studio = studio
        self.apps = apps
        self.execute = execute
    }

    func submit(_ text: String, front: AppChoice?, hosted: Bool, screen: Bool = false) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["stop", "cancel", "never mind", "nevermind"].contains(input.lowercased()) { stop(); return }
        let previous = work
        let originalSource = previous == nil ? front : source ?? front
        let driver = driver
        previous?.cancel()
        let token = UUID()
        revision = token
        status = previous == nil ? "Finding apps…" : "Changing course…"
        running = true
        shared = []
        screenActivity = nil
        error = nil
        result = ""
        let runningApps = apps()
        work = Task {
            await previous?.value
            defer {
                if token == revision { work = nil; running = false }
            }
            do {
                try check(token)
                let progress: JourneyProgress = { [weak self = self] message in
                    await self?.update(message, token: token)
                }
                let observer: ScreenObserver = { [weak self = self] activity in
                    await self?.updateScreen(activity, token: token)
                }
                let active = originalSource.flatMap { runningApps.contains($0) ? $0 : nil }
                guard !studio.locked else { throw WindowOperationError.busy }
                if let request = try VisualRequest.parse(input, apps: runningApps, front: active) {
                    source = request.source
                    guard screen else { throw DesktopIssue.screen }
                    let evidence = try await driver.reveal(request, screen: observer, progress: progress)
                    try check(token)
                    result = evidence
                    status = "After “\(request.label)” in \(request.source.name) · New text on screen"
                    return
                }
                let goal = try DesktopGoal(input, apps: runningApps, front: active)
                source = goal.source
                if goal.slide && !studio.canAcceptDesktopDraft { throw DesktopIssue.draft }
                var chooser: RouteChooser?
                if hosted {
                    guard studio.hasSelectedModel else { throw DesktopIssue.signIn }
                    chooser = { [weak self = self] topic, labels in
                        guard let self else { throw CancellationError() }
                        return try await self.choose(topic, labels, token: token)
                    }
                }
                let answer: JourneyResult
                if let execute { answer = try await execute(goal, chooser, progress) }
                else { answer = try await driver.pursue(goal, chooser: chooser, screen: screen ? observer : nil, progress: progress) }
                guard token == revision else { return }
                if answer.writtenField == nil { try check(token) }
                let pages = "\(answer.pages) " + (answer.pages == 1 ? "page" : "pages")
                let context = (answer.optical ? "Read from screen · " : "") + answer.pageTitle + (answer.passage.isWeb ? " · " + pages : " · Visible text") + (answer.passage.partial ? " · Partial excerpt" : "")
                result = answer.passage.text
                if goal.slide {
                    try await studio.desktopDraft(answer, from: goal.source.name)
                    try check(token)
                    result = ["title", "metric", "detail"].map { studio.snapshot.value($0) }.joined(separator: "\n")
                    status = "Slide ready in Workspace · " + context
                } else if let name = answer.writtenField, let destination = goal.destination {
                    let window = answer.destinationWindow.flatMap { $0.isEmpty ? nil : " · " + $0 } ?? ""
                    status = "Verified \(name) in \(destination.name)" + window + " · " + context
                } else {
                    status = context
                }
            } catch {
                guard token == revision else { return }
                if Task.isCancelled {
                    status = "Stopped. Any action already sent may still take effect."
                } else {
                    status = ""
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == revision else { throw CancellationError() }
    }

    private func updateScreen(_ activity: ScreenActivity, token: UUID) {
        if token == revision && !Task.isCancelled { screenActivity = activity }
    }

    private func update(_ message: String, token: UUID) {
        if token == revision && !Task.isCancelled { status = message }
    }

    private func choose(_ topic: String, _ labels: [String], token: UUID) async throws -> Int? {
        try check(token)
        guard shared.count < 3 else { throw DesktopIssue.limit }
        shared.append([topic] + labels)
        let choice = try await studio.chooseRoute(topic: topic, labels: labels)
        try check(token)
        return choice
    }

    // Drop any authority to revise the previous field when leaving the panel.
    func leave() {
        stop()
        driver = WindowDriver()
        source = nil
        shared = []
        screenActivity = nil
    }

    func stop() {
        guard let work else { return }
        status = "Stopping…"
        work.cancel()
    }
}

private enum DesktopIssue: LocalizedError {
    case limit, signIn, draft, screen
    var errorDescription: String? {
        switch self {
        case .screen: "Enable Screen Recording to match a button by its visible label."
        case .draft: "Your current source or slide has edits. Open Workspace to review it first."
        case .limit: "Reached the three-request limit for this goal."
        case .signIn: "Connect ChatGPT in Workspace or run locally."
        }
    }
}
