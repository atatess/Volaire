import AppKit
import Observation
import VolaireAX

struct AppReview: Identifiable {
    enum Content {
        case request(WindowPrompt, String)
        case sequenceRequest(SequencePrompt, String)
        case sequence(ControlSequence)
        case discoveryRequest(DiscoveryPrompt, String)
        case discovery(DiscoveryPlan)
        case pageSearch(PageSearch, model: String?)
        case action(WindowStep, followUp: Bool)
    }

    let id = UUID()
    let frameID: UUID
    let goal, evidence: String
    let selection: Set<UUID>
    let offered: [WindowTarget]
    var automatic: Bool { selection.isEmpty && !offered.isEmpty }
    let progressSelection: Set<UUID>
    let fromPlan: Bool
    let content: Content
    let transfer: PassageTransfer?

    var request: (text: String, model: String)? {
        switch content {
        case let .request(prompt, model): (prompt.text, model)
        case let .sequenceRequest(prompt, model): (prompt.text, model)
        case let .discoveryRequest(prompt, model): (prompt.text, model)
        case .action, .sequence, .discovery, .pageSearch: nil
        }
    }
}

struct ActionLog: Identifiable {
    let id: UUID
    let description: String
    let elapsed: Duration
    var verified: Bool
    var lostConfirmation = false
    var superseded = false
    let uncertain: Bool
    var progress: String?
    var status: String {
        if lostConfirmation { return "Final state unconfirmed · check the app" }
        if superseded { return "Replaced by a later selection" }
        if uncertain { return "May have run · check before repeating" }
        return verified ? "State verified" : "View changed · check the result"
    }
}

@MainActor @Observable
final class AppSession {
    private(set) var scope: [AppChoice] = []
    private(set) var frame: WorkspaceFrame?
    var selected = Set<UUID>()
    var goal = "" { didSet { if goal != oldValue { resetTask() } } }
    var evidence = "" { didSet { if evidence != oldValue { resetTask() } } }
    var followUp = true
    var hosted = false {
        didSet {
            if hosted != oldValue {
                if searchingPage { work?.cancel() }
                if review?.request != nil { review = nil }
                if case .pageSearch = review?.content { review = nil }
                clearProgress()
            }
        }
    }
    var progressSelection = Set<UUID>()
    var review: AppReview?
    private(set) var notice: String?
    private(set) var error: String?
    private(set) var needsPermission = false
    private(set) var activity: String?
    private(set) var log: [ActionLog] = []
    private(set) var runDuration: Duration?
    private(set) var found: WindowTarget?
    private var completed = 0
    @ObservationIgnored private var history: [WindowStep] = []
    @ObservationIgnored private var verified = Set<UUID>()
    // A possible side effect survives edits and scope changes. Retain
    // only the action identity, never the old or proposed field contents.
    private struct Attempt: Hashable {
        let app, role, name, verb: String
        init(_ step: WindowStep) {
            app = step.target.app
            role = step.target.role
            name = step.target.name
            verb = step.verb.rawValue
        }
    }
    @ObservationIgnored private var unconfirmed = Set<Attempt>()
    func mayHaveRun(_ step: WindowStep) -> Bool { unconfirmed.contains(Attempt(step)) }
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var searchingPage = false
    @ObservationIgnored private let driver: any WindowDriving
    @ObservationIgnored private let planner: any NextActionPlanning

    init(driver: any WindowDriving = WindowDriver(), planner: any NextActionPlanning = DevicePlanner()) {
        self.driver = driver
        self.planner = planner
    }

    var busy: Bool { activity != nil }
    var locked: Bool { busy || review != nil }
    var targets: [WindowTarget] { frame?.targets ?? [] }
    var choices: [WindowTarget] { targets.filter { selected.contains($0.id) } }

    private func clearProgress() {
        progressSelection.removeAll()
        for i in log.indices { log[i].progress = nil }
    }

    private func resetTask() {
        work?.cancel()
        found = nil
        review = nil
        clearProgress()
        history = []
        verified.removeAll()
        notice = nil
        error = nil
    }

    func setScope(_ apps: [AppChoice]) {
        guard !locked else { return }
        frame = nil
        selected = []
        evidence = ""
        scope = apps
        usePageControls = true
        log.removeAll { !$0.uncertain }
        needsPermission = false
        resetTask()
        if !apps.isEmpty { refresh() }
        else { start("Clearing…") { [self] in await driver.clear() } }
    }

    func clear() {
        guard !locked else { return }
        goal = ""
        log = []
        unconfirmed.removeAll()
        setScope([])
    }

    func show(_ app: AppChoice) {
        guard scope.contains(app) else { return }
        start("Showing app…") { [self] in
            frame = nil
            selected = []
            await driver.clear()
            try Task.checkCancellation()
            try await WindowDriver.show(app)
            notice = "Return here and read the apps once the window is ready."
        }
    }

    func refresh() {
        guard !scope.isEmpty else { return }
        start("Reading apps…") { [self] in
            frame = nil
            selected = []
            var result = try await driver.read(scope)
            for delay in [120, 320] {
                guard result.windows.contains(where: \.awaitingContent) else { break }
                try await Task.sleep(for: .milliseconds(delay))
                result = try await driver.read(scope)
            }
            try Task.checkCancellation()
            frame = result
            if targets.isEmpty { notice = "The windows exposed no supported controls. You can still use visible text as evidence." }
        }
    }

    func stop() {
        review = nil
        work?.cancel()
        if busy { activity = "Stopping…" }
    }

    func manual(_ target: WindowTarget, verb: WindowVerb, text: String = "") {
        guard !locked, let frame, frame.targets.contains(target) else { return }
        error = nil
        notice = nil
        do {
            try offer(.act(target.id, verb, text), on: frame, follow: false, manual: true)
        } catch { self.error = error.localizedDescription }
    }

    var usePageControls = true
    var webCommand: Bool { usePageControls && hasWebArea }
    var hasWebArea: Bool {
        guard let frame, frame.windows.count == 1, selected.isEmpty else { return false }
        let window = frame.windows[0]
        return window.webContentMissing || window.elements.contains { $0.role == "AXWebArea" }
    }

    func transfer(model: String, page: ReadingPage? = nil, findOnPage: Bool = false) {
        guard !locked, let frame else { return }
        error = nil
        notice = nil
        do {
            guard selected.isEmpty, evidence.isEmpty, progressSelection.isEmpty else {
                throw PassageTransfer.Problem.pair
            }
            if findOnPage {
                let search = try PassageTransfer.search(goal: goal, in: frame, page: page, local: !hosted)
                review = makeReview(.pageSearch(search, model: hosted ? model : nil), frame)
            } else {
                try reviewTransfer(PassageTransfer(goal: goal, in: frame, page: page), in: frame,
                                   model: hosted ? model : nil)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func reviewTransfer(_ transfer: PassageTransfer, in frame: WorkspaceFrame, model: String?) throws {
        if let model {
            review = makeReview(.request(try transfer.prompt(), model), frame,
                                offered: [transfer.destination], transfer: transfer)
        } else {
            try offer(transfer.localDecision(), on: frame, follow: false, transfer: transfer)
        }
    }

    private func searchForTransfer(_ search: PageSearch, goal original: String, model: String?) async throws {
        guard let runner = driver as? any PageSearching, let reviewed = frame else {
            throw WindowOperationError.unsupported
        }
        searchingPage = true
        defer { searchingPage = false }
        frame = nil
        clearProgress()
        let result = try await runner.findPassage(search) { [weak self] count in
            await self?.showSearchProgress(count)
        }
        try Task.checkCancellation()
        guard goal == original, hosted == (model != nil), selected.isEmpty, evidence.isEmpty,
              result.frame.windows.map(\.appName) == reviewed.windows.map(\.appName),
              result.frame.windows.map(\.windowTitle) == reviewed.windows.map(\.windowTitle),
              result.page.title == search.page.title, result.frame.id != search.frameID
        else { throw WindowOperationError.stale }
        let transfer = try PassageTransfer(goal: original, in: result.frame, page: result.page,
                                           compact: model == nil, expectedPassage: result.passage)
        frame = result.frame
        try reviewTransfer(transfer, in: result.frame, model: model)
        if review != nil {
            notice = "Found the passage · \(result.scrolls) of \(PageSearch.maxScrolls) scrolls used."
        }
    }

    private func showSearchProgress(_ count: Int) {
        guard searchingPage, !Task.isCancelled else { return }
        activity = "Checking view \(count + 1)…"
    }

    func suggest(model: String) {
        guard !locked, let frame else { return }
        if webCommand {
            error = nil
            notice = nil
            guard evidence.isEmpty, progressSelection.isEmpty else {
                error = "Clear evidence and activity selections to match one exact website command."
                return
            }
            do {
                try offer(WebCommand.resolve(goal: goal, in: frame), on: frame, follow: false)
            } catch { self.error = error.localizedDescription }
            return
        }
        if DiscoveryGoal.asksToFind(goal) {
            planDiscovery(model: model)
            return
        }
        if hosted {
            notice = nil
            error = nil
            guard !ProposalPolicy.needsClarification(goal) else {
                notice = "This request may cancel or negate an action. Describe only the change you want. Nothing was sent."
                return
            }
            do {
                // Progress is a one-request opt-in, independent of the control marks.
                // Never serialize the local planner's history or field contents.
                let progress = log.reversed().compactMap { progressSelection.contains($0.id) ? $0.progress : nil }
                let offered = try candidates(.single, in: frame)
                if selected.isEmpty, let target = offered.first, offered.count == 1,
                   let verb = target.verbs.first, target.verbs.count == 1, verb != .replace {
                    let decision = WindowDecision.act(target.id, verb, "")
                    if case let .stop(reason) = ProposalPolicy.check(decision, goal: goal, targets: offered) {
                        notice = reason + " Nothing was sent."
                        return
                    }
                    guard canOffer(try WindowStep(decision, in: frame)) else { return }
                }
                let prompt = try WindowPrompt(goal: goal, targets: offered, evidence: evidence, progress: progress)
                review = makeReview(.request(prompt, model), frame, offered: offered)
            } catch { self.error = error.localizedDescription }
        } else {
            start("Thinking on this Mac…") { [self] in try await think(frame) }
        }
    }

    /// An exact, fully verified menu command at the beginning of an ordered
    /// request can be recorded as done. Substring matches, relative changes,
    /// arbitrary prose, manual actions and mere view changes never qualify.
    static func outstanding(_ goal: String, after steps: [WindowStep]) -> String {
        var remaining = goal
        for step in steps {
            guard step.verb == .select || step.verb == .toggle,
                  !step.target.label.isEmpty,
                  !step.target.label.contains(","), !step.target.app.contains(",") else { break }
            let command = "\(step.target.actionLabel(step.verb)) \(step.target.label) in \(step.target.app)"
            if [command, command + "."].contains(where: { remaining.caseInsensitiveCompare($0) == .orderedSame }) {
                return ""
            }
            guard let prefix = remaining.range(of: command + ", then ", options: [.anchored, .caseInsensitive]) else { break }
            remaining = String(remaining[prefix.upperBound...])
        }
        return remaining
    }

    private func think(_ current: WorkspaceFrame) async throws {
        // A native action may expose a page on the next read. Recompute
        // for every window, including follow-ups and mixed workspaces.
        let webApps = Set(current.windows.filter { window in
            window.webContentMissing || window.elements.contains { $0.role == "AXWebArea" }
        }.map(\.appName))
        let automatic = current.targets.filter {
            !webApps.contains($0.app) || ($0.allowsSequence && $0.allowsAutomatic)
        }
        let allowed = selected.isEmpty ? automatic : choices
        let original = (goal, evidence, selected)
        let confirmed = history.prefix { verified.contains($0.id) }
        let request = selected.isEmpty ? Self.outstanding(goal, after: Array(confirmed)) : goal
        if request.isEmpty && !goal.isEmpty {
            notice = "No more named changes in this request. Check the result in the apps."
            return
        }
        let decision = try await planner.choose(goal: request, targets: allowed, evidence: evidence,
            progress: selected.isEmpty ? history.suffix(8).map { step in
                (mayHaveRun(step) ? "Possibly performed · " : "") + "\(step.target.app) • \(step.verb.rawValue) \(step.target.name)" +
                (step.verb == .replace ? " = \(step.text)" : "")
            } : [])
        try Task.checkCancellation()
        guard frame?.id == current.id, original == (goal, evidence, selected) else { throw WindowOperationError.stale }
        if case let .act(id, _, _) = decision, !allowed.contains(where: { $0.id == id }) {
            throw WindowOperationError.unsupported
        }
        try offer(decision, on: current, follow: followUp && selected.isEmpty)
    }

    private func candidates(_ purpose: AutomaticControls.Purpose, in frame: WorkspaceFrame) throws -> [WindowTarget] {
        guard !selected.isEmpty else {
            return try AutomaticControls.propose(purpose, goal: goal, in: frame, hosted: hosted)
        }
        let marked = choices
        guard Set(marked.map(\.id)) == selected else { throw WindowOperationError.stale }
        return marked
    }

    private func makeReview(_ content: AppReview.Content, _ frame: WorkspaceFrame, fromPlan: Bool = false,
                            offered: [WindowTarget] = [], transfer: PassageTransfer? = nil) -> AppReview {
        AppReview(frameID: frame.id, goal: goal, evidence: evidence, selection: selected, offered: offered,
                  progressSelection: progressSelection, fromPlan: fromPlan, content: content, transfer: transfer)
    }

    private func offer(_ decision: WindowDecision, on frame: WorkspaceFrame, follow: Bool, manual: Bool = false,
                       fromPlan: Bool = false, transfer: PassageTransfer? = nil) throws {
        switch decision {
        case .stop(let message):
            notice = "Planner paused · \(message)"
        case .act:
            let step = try WindowStep(decision, in: frame)
            if let transfer {
                guard transfer.frameID == frame.id, step.verb == .replace, step.target == transfer.destination
                else { throw WindowOperationError.stale }
            }
            if !manual, mayHaveRun(step) {
                notice = "This repeated action may already have run. Check the app before choosing the control manually."
                return
            }
            if !manual, transfer == nil, !webCommand, history.contains(where: {
                $0.target.app == step.target.app &&
                $0.target.role == step.target.role && $0.target.label == step.target.label &&
                $0.verb == step.verb && $0.text == step.text &&
                (![WindowVerb.increment, .decrement].contains(step.verb) || $0.target.value == step.target.value)
            }) {
                notice = "The planner repeated a step. Inspect the updated controls before continuing."
                return
            }
            review = makeReview(.action(step, followUp: follow), frame, fromPlan: fromPlan, transfer: transfer)
        }
    }

    private func consume(_ item: AppReview) -> WorkspaceFrame? {
        guard !busy, let shown = review, shown.id == item.id else { return nil }
        review = nil
        guard let frame, frame.id == item.frameID, goal == item.goal, evidence == item.evidence,
              selected == item.selection, progressSelection == item.progressSelection,
              item.offered.allSatisfy(frame.targets.contains),
              item.request == nil || selected.isEmpty || Set(item.offered.map(\.id)) == selected else {
            error = WindowOperationError.stale.localizedDescription
            return nil
        }
        return frame
    }

    func planSequence(model: String) {
        guard !locked, let frame else { return }
        notice = nil
        error = nil
        runDuration = nil
        do {
            let match = DirectSequence.match(goal: goal, targets: frame.controls)
            switch match {
            case let .matched(changes, satisfied):
                guard evidence.isEmpty else {
                    notice = "This exact command doesn’t use evidence. Clear the text to review it on this Mac."
                    return
                }
                guard !changes.isEmpty else {
                    notice = "The last read already showed those states. Read again to check."
                    return
                }
                try offerSequence(changes, in: frame, satisfied: satisfied)
            case .refused:
                notice = "The named changes conflict or are ambiguous. Check the controls and include each app name."
            case .unread:
                if DiscoveryGoal.asksToFind(goal) {
                    planDiscovery(model: model)
                    return
                }
                guard hosted else {
                    notice = "Use full control names joined by “then”. Try Discover for hidden controls or ChatGPT for other phrasing."
                    return
                }
                guard !ProposalPolicy.needsClarification(goal) else {
                    notice = "Describe only the changes you want. Nothing was sent."
                    return
                }
                let namedApps = Set(frame.windows.map(\.appName).filter { AutomaticControls.mentions($0, in: goal) })
                let active = selected.isEmpty ? frame.targets : choices
                if let done = frame.selectedRadios.first(where: { radio in
                    (namedApps.isEmpty || namedApps.contains(radio.app)) &&
                    AutomaticControls.mentions(radio.label, in: goal) &&
                    !active.contains(where: { (namedApps.isEmpty || namedApps.contains($0.app)) &&
                        $0.label.localizedCaseInsensitiveCompare(radio.label) == .orderedSame })
                }) {
                    notice = "\(done.label) is already selected in \(done.app). Ask for the remaining changes. Nothing was sent."
                    return
                }
                let offered = try candidates(.sequence, in: frame)
                guard offered.contains(where: {
                    !DirectSequence.contradicts($0, goal: goal, choices: offered)
                }) else {
                    notice = "Those switches already match that direction. Nothing was sent."
                    return
                }
                for target in offered {
                    try ControlSequence.validate(target, in: frame)
                    let step = try WindowStep(.act(target.id, target.verbs[0], ""), in: frame)
                    guard canOffer(step) else { return }
                }
                let prompt = try SequencePrompt(goal: goal, targets: offered, evidence: evidence)
                review = makeReview(.sequenceRequest(prompt, model), frame, offered: offered)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func canOffer(_ step: WindowStep) -> Bool {
        if mayHaveRun(step) {
            notice = "A step may already have run. Inspect the app before using that control manually."
            return false
        }
        if history.contains(where: { Attempt($0) == Attempt(step) && $0.target.value == step.target.value }) {
            notice = "This would repeat a previous change. Check the app and update the goal."
            return false
        }
        return true
    }

    private func offerSequence(_ decisions: [WindowDecision], in frame: WorkspaceFrame,
                               satisfied: [WindowTarget] = [], fromPlan: Bool = false, offered: [WindowTarget] = []) throws {
        if case let .stop(message) = decisions.first {
            notice = "Planner paused · \(message)"
            return
        }
        let allowed = fromPlan ? Set(offered.map(\.id)) : (selected.isEmpty ? Set(frame.targets.map(\.id)) : selected)
        let sequence = try ControlSequence(decisions, in: frame, allowed: allowed, satisfied: satisfied)
        for step in sequence.steps {
            guard canOffer(step) else { return }
            if fromPlan && DirectSequence.contradicts(step.target, goal: goal, choices: offered) {
                notice = "The switch direction conflicts with the goal. Check the current state."
                return
            }
        }
        review = makeReview(.sequence(sequence), frame, fromPlan: fromPlan, offered: offered)
    }

    func planDiscovery(model: String) {
        guard !locked, let frame else { return }
        notice = nil
        error = nil
        runDuration = nil
        do {
            guard evidence.isEmpty else {
                notice = "Discovery uses only the goal and the controls you approve. Clear the evidence first."
                return
            }
            guard !ProposalPolicy.needsClarification(goal) else {
                notice = "Name one control and describe only the change you want. Nothing was sent."
                return
            }
            if selected.isEmpty {
                let window = try AutomaticControls.searchWindow(goal: goal, in: frame)
                if let destination = try? DiscoveryGoal.parse(goal, app: window.appName),
                   let visible = try DiscoveryPlan.visible(destination, in: window, frame: frame) {
                    found = visible
                    notice = "Last read showed “\(visible.label)” in \(visible.app). Nothing changed or sent."
                    return
                }
            }
            var offered = try candidates(.discover, in: frame)
            if selected.isEmpty {
                offered = try offered.filter { target in
                    let step = try WindowStep(.act(target.id, target.verbs[0], ""), in: frame)
                    return !mayHaveRun(step) || AutomaticControls.mentions(target.label, in: goal)
                }
                guard !offered.isEmpty else {
                    notice = "These controls may have run already. Inspect the app before continuing."
                    return
                }
            }
            try DiscoveryPlan.validate(offered, in: frame)
            for target in offered {
                guard canOffer(try WindowStep(.act(target.id, target.verbs[0], ""), in: frame)) else { return }
            }
            if hosted {
                if let goal = try? DiscoveryGoal.parse(goal, app: offered.first?.app) {
                    // A model may choose a subset of up to twelve controls. Only
                    // one is needed to check the destination in this window.
                    let check = try DiscoveryPlan(goal: goal, candidates: Array(offered.prefix(1)), in: frame)
                    guard canSearch(check) else { return }
                }
                let prompt = try DiscoveryPrompt(goal: goal, targets: offered)
                review = makeReview(.discoveryRequest(prompt, model), frame, offered: offered)
            } else {
                let destination = try DiscoveryGoal.parse(goal, app: offered.first?.app)
                let plan = try DiscoveryPlan(goal: destination, candidates: offered, in: frame)
                guard canSearch(plan) else { return }
                review = makeReview(.discovery(plan), frame, offered: offered)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func offerDiscovery(_ reply: DiscoveryReply, in current: WorkspaceFrame, offered: [WindowTarget]) throws {
        switch reply {
        case let .stop(reason):
            notice = "Planner paused · \(reason)"
        case let .search(destination, order):
            guard !DiscoveryGoal.asksToFind(goal) || destination.intent == .find else {
                notice = "This request only asked to locate a control. No changes were approved."
                return
            }
            let candidates = try order.map { id in
                guard let target = offered.first(where: { $0.id == id }) else { throw WindowOperationError.stale }
                return target
            }
            let plan = try DiscoveryPlan(goal: destination, candidates: candidates, in: current)
            guard canSearch(plan) else { return }
            review = makeReview(.discovery(plan), current, fromPlan: true, offered: offered)
        }
    }

    private func canSearch(_ plan: DiscoveryPlan) -> Bool {
        guard plan.goal.intent != .find else { return true }
        let role = plan.goal.intent == .select ? "AXRadioButton" : "AXCheckBox"
        if unconfirmed.contains(where: {
            $0.app == plan.app && $0.role == role &&
                $0.name.caseInsensitiveCompare(plan.goal.label) == .orderedSame
        }) {
            notice = "The destination may already have changed. Check the app before using that control manually."
            return false
        }
        return true
    }

    private func discover(_ plan: DiscoveryPlan) async throws {
        guard let runner = driver as? any DiscoveryDriving else { throw WindowOperationError.unsupported }
        let start = ContinuousClock.now
        frame = nil
        selected = []
        clearProgress()
        var checking: WindowStep?
        var stepStart = start
        var checked = [WindowStep]()
        defer { runDuration = start.duration(to: .now) }
        do {
            let result = try await runner.discover(plan) { [self] event in
                switch event {
                case let .checking(step):
                    try Task.checkCancellation()
                    guard canOffer(step) else { throw WindowOperationError.stale }
                    checking = step
                    stepStart = .now
                    activity = "Checking \(step.target.name)…"
                case let .superseded(id):
                    if let i = log.firstIndex(where: { $0.id == id }) {
                        log[i].verified = false
                        log[i].superseded = true
                    }
                case let .verified(step, elapsed):
                    checking = nil
                    checked.append(step)
                    record(step, elapsed: elapsed, verified: true)
                    if !Task.isCancelled { activity = "Looking for \(plan.goal.label)…" }
                }
            }
            try Task.checkCancellation()
            frame = result.frame
            let elapsed = start.duration(to: .now).formatted(.units(allowed: [.milliseconds]))
            let changes = checked.count == 1 ? "1 change" : "\(checked.count) changes"
            let refresh = result.frame == nil ? " Read the workspace again." : ""
            found = result.found
            if let target = result.found {
                let state = plan.goal.intent == .find ? "Found" : "Verified"
                notice = "\(state) \(target.label) in \(plan.app) · \(changes) · \(elapsed)\(refresh)"
            } else {
                notice = "Didn’t find \(plan.goal.label) after \(changes) in \(plan.app). Check the current view.\(refresh)"
            }
        } catch {
            if let step = checking, error as? WindowOperationError == .uncertain {
                unconfirmed.insert(Attempt(step))
                record(step, elapsed: stepStart.duration(to: .now), verified: false, uncertain: true)
            }
            invalidate(checked[...])
            if notice == nil { notice = "Search stopped. Inspect the app before continuing." }
            throw error
        }
    }

    func send(_ item: AppReview, usage: PlanUsage, via studio: Studio) {
        guard let request = item.request, hosted, usage.confirmed,
              let current = consume(item) else { return }
        progressSelection.removeAll()
        start("Asking ChatGPT…") { [self] in
            do {
                switch item.content {
                case .discoveryRequest:
                    guard let runner = driver as? any DiscoveryDriving else { throw WindowOperationError.unsupported }
                    try await runner.checkDiscovery(item.offered, frameID: current.id)
                case .sequenceRequest, .request:
                    if let transfer = item.transfer {
                        guard let runner = driver as? any TransferChecking else { throw WindowOperationError.unsupported }
                        try await runner.checkTransfer(transfer)
                    } else if item.automatic {
                        guard let runner = driver as? any AutomaticRequestChecking else { throw WindowOperationError.unsupported }
                        try await runner.checkAutomatic(item.offered, frameID: current.id)
                    } else if case .sequenceRequest = item.content {
                        guard let runner = driver as? any SequenceDriving else { throw WindowOperationError.unsupported }
                        try await runner.check(item.offered, frameID: current.id)
                    }
                default: throw WindowOperationError.unsupported
                }
            } catch {
                notice = "The controls couldn’t be confirmed. Nothing was sent."
                throw error
            }
            try Task.checkCancellation()
            guard hosted, goal == item.goal, evidence == item.evidence, selected == item.selection,
                  frame?.id == current.id else { throw WindowOperationError.stale }
            let reply = try await studio.windowResponse(request.text, model: request.model)
            try Task.checkCancellation()
            guard hosted, goal == item.goal, evidence == item.evidence, selected == item.selection,
                  frame?.id == current.id else { throw WindowOperationError.stale }
            switch item.content {
            case let .request(prompt, _):
                let decision = ProposalPolicy.check(try prompt.decode(reply), goal: item.goal, targets: item.offered)
                try offer(decision, on: current, follow: false, fromPlan: true, transfer: item.transfer)
            case let .discoveryRequest(prompt, _):
                try offerDiscovery(prompt.decode(reply), in: current, offered: item.offered)
            case let .sequenceRequest(prompt, _):
                try offerSequence(prompt.decode(reply), in: current, fromPlan: true, offered: item.offered)
            default: throw WindowOperationError.unsupported
            }
        }
    }

    private func invalidate(_ steps: ArraySlice<WindowStep>) {
        for step in steps {
            if let i = log.firstIndex(where: { $0.id == step.id }) {
                log[i].verified = false
                log[i].lostConfirmation = true
            }
        }
    }

    private func run(_ sequence: ControlSequence) async throws {
        guard let runner = driver as? any SequenceDriving else { throw WindowOperationError.unsupported }
        let start = ContinuousClock.now
        let count = sequence.steps.count
        completed = 0
        runDuration = nil
        frame = nil
        selected = []
        clearProgress()
        var stepStart = start
        do {
            try await runner.execute(sequence) { [self] step, elapsed in
                completed += 1
                stepStart = .now
                record(step, elapsed: elapsed, verified: true)
                if !Task.isCancelled { activity = "Checked \(completed) of \(count)…" }
            }
            guard completed == count else { throw WindowOperationError.stale }
        } catch {
            if error as? WindowOperationError == .uncertain, completed < count {
                let step = sequence.steps[completed]
                unconfirmed.insert(Attempt(step))
                record(step, elapsed: stepStart.duration(to: .now), verified: false, uncertain: true)
            }
            invalidate(sequence.steps.prefix(completed))
            notice = "Stopped after \(completed) of \(count) initial checks. Inspect the apps before continuing."
            throw error
        }
        runDuration = start.duration(to: .now)
        activity = "Checking final states…"
        let result: WorkspaceFrame
        do {
            try Task.checkCancellation()
            result = try await driver.read(scope)
            try Task.checkCancellation()
        } catch {
            invalidate(sequence.steps[...])
            notice = "The changes ran, but the final read didn’t finish. Inspect the apps."
            throw error
        }
        frame = result
        let missing = sequence.unconfirmed(in: result)
        guard missing.isEmpty else {
            invalidate(sequence.steps.filter { missing.contains($0.target.id) }[...])
            notice = "The final read couldn’t confirm every requested state. Inspect the apps."
            return
        }
        let elapsed = start.duration(to: .now)
        notice = "Verified \(count) reviewed change\(count == 1 ? "" : "s") in \(elapsed.formatted(.units(allowed: [.milliseconds]))). Check the goal."
    }

    func approve(_ item: AppReview) {
        if case let .pageSearch(search, model) = item.content {
            guard hosted == (model != nil), consume(item) != nil else { return }
            start("Searching page…") { [self] in
                try await searchForTransfer(search, goal: item.goal, model: model)
            }
            return
        }
        if case let .discovery(plan) = item.content {
            guard consume(item) != nil else { return }
            start("Checking the search…") { [self] in try await discover(plan) }
            return
        }
        if case let .sequence(sequence) = item.content {
            guard consume(item) != nil else { return }
            start("Checking \(sequence.steps.count) changes…") { [self] in try await run(sequence) }
            return
        }
        guard case let .action(step, follow) = item.content, consume(item) != nil else { return }
        start("Checking \(step.target.app)…") { [self] in
            let start = ContinuousClock.now
            frame = nil
            selected = []
            // Manual changes can reverse a verified step. Keep them out of
            // the model's context and retire the earlier shareable summaries.
            if item.fromPlan { progressSelection.removeAll() }
            else { clearProgress() }
            let receipt: WindowReceipt
            do {
                if let transfer = item.transfer {
                    guard let runner = driver as? any TransferChecking else { throw WindowOperationError.unsupported }
                    receipt = try await runner.performTransfer(step, transfer: transfer)
                } else {
                    receipt = try await driver.perform(step)
                }
            } catch WindowOperationError.uncertain {
                unconfirmed.insert(Attempt(step))
                record(step, elapsed: start.duration(to: .now), verified: false, uncertain: true)
                throw WindowOperationError.uncertain
            }
            frame = receipt.frame
            if case .verified = receipt.effect {
                if follow { verified.insert(step.id) }
                record(step, elapsed: start.duration(to: .now), verified: true, fromPlan: item.fromPlan && hosted &&
                       goal == item.goal && evidence == item.evidence && !Task.isCancelled)
            } else {
                record(step, elapsed: start.duration(to: .now), verified: false)
                if item.fromPlan && hosted {
                    notice = "The view changed. Check the result and describe the remaining task before your next request."
                }
            }
            try Task.checkCancellation()
            guard follow, goal == item.goal, evidence == item.evidence else { return }
            guard history.count < 8 else { notice = "Eight actions reviewed. Check your progress before continuing."; return }
            activity = "Planning the next step…"
            try await think(receipt.frame)
        }
    }

    private func record(_ step: WindowStep, elapsed: Duration, verified: Bool,
                        uncertain: Bool = false, fromPlan: Bool = false) {
        history.append(step)
        let action = "\(step.target.actionLabel(step.verb)) \(step.target.name) · \(step.target.app)"
        let verb = step.verb == .toggle ? step.target.actionLabel(.toggle).lowercased() : step.verb.rawValue
        let summary = "\(step.target.app) • \(verb) \(step.target.name)"
        log.insert(ActionLog(id: step.id, description: action, elapsed: elapsed,
                             verified: verified, uncertain: uncertain,
                             progress: fromPlan && verified && summary.utf8.count <= 500 ? summary : nil), at: 0)
        log = Array(log.prefix(16))
    }

    private func start(_ title: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard !locked else { return }
        activity = title
        found = nil
        error = nil
        notice = nil
        needsPermission = false
        work = Task {
            defer { self.activity = nil; self.work = nil }
            do {
                try Task.checkCancellation()
                try await body()
            } catch {
                self.needsPermission = error as? WindowReaderError == .notTrusted
                self.error = error is CancellationError ? "Stopped. Check any input already sent." : error.localizedDescription
            }
        }
    }
}
