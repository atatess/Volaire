import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import VolaireAX
import VolaireLive
import VolaireVoice

/// The regular app the user was in before Volaire. Background helpers and
/// Volaire itself never replace it.
struct RecentApp {
    private(set) var choice: AppChoice?

    mutating func activated(_ pid: Int32, among running: [AppChoice]) {
        if let app = running.first(where: { $0.id == pid }) { choice = app }
    }

    func current(among running: [AppChoice]) -> AppChoice? {
        choice.flatMap { running.contains($0) ? $0 : nil }
    }
}

/// Owns the quick panel and the workspace window. Only one is open at a time,
/// and leaving either one stops its work, so there is never a second writer.
/// The global summon stays in a busy workspace.
@MainActor @Observable
final class Desktop: NSObject, NSWindowDelegate {
    var goal = ""
    private(set) var recent = RecentApp()
    private(set) var workspaceOpen = false
    private(set) var trusted = true
    private(set) var screenAllowed = false
    private(set) var requestedScreen = false
    private(set) var requestedHands = false
    /// Changes whenever the text field should take focus.
    private(set) var summons = 0
    /// Whether the panel has the keyboard.
    private(set) var writing = false
    /// Volaire's pointer is somewhere on the screen.
    private(set) var pointerIsAway = false
    /// The user has stopped it a moment ago. That deserves an answer even while the microphone is on.
    private(set) var justStopped = false
    let studio: Studio
    /// Works without ChatGPT, on this Mac only.
    let session: DesktopSession
    /// Works on the whole desktop with ChatGPT.
    let live: LiveSession
    let voice: Voice
    let keys: HotKeys
    /// What was asked lately and what came of it, on this Mac only. Only the real app has one.
    @ObservationIgnored let diary: Diary?
    private(set) var keepsRequests: Bool
    /// Nil when this copy cannot replace itself.
    @ObservationIgnored let updater: Updater?
    /// When the user last had anything to do with Volaire.
    @ObservationIgnored var used = Date()
    /// Opened after an update that nobody was to notice.
    static let quietly = "--after-update"
    @ObservationIgnored private let place: PanelPlace
    @ObservationIgnored private let presence: Presence
    @ObservationIgnored private var panel: QuickPanel?
    /// Hides the pill soon, because nobody needs it now.
    @ObservationIgnored private var tucking: Task<Void, Never>?
    @ObservationIgnored private var workspace: NSWindow?
    /// The first launch. Until it is through there is no panel, and nothing listens.
    @ObservationIgnored private var welcome: (steps: Welcome, window: NSWindow?)?

    init(studio: Studio = Studio(), keys: HotKeys = HotKeys(), voice: Voice = Voice(), mind: Mind? = nil, diary: Diary? = nil, updater: Updater? = nil) {
        self.studio = studio
        (self.diary, keepsRequests) = (diary, diary?.isOn == true)
        self.keys = keys
        self.voice = voice
        self.updater = updater
        session = DesktopSession(studio: studio)
        let place = PanelPlace(), door = PanelDoor(), stage = Stage()
        self.place = place
        self.door = door
        live = LiveSession(studio: studio, world: PanelDesk(place: place, stage: stage) { door.letThrough($0) }, place: place, mind: mind)
        presence = Presence(live: live, stage: stage, place: place)
        super.init()
        door.bubble = presence.bubble
        presence.pill = { [weak self] in self?.panel.flatMap { $0.isVisible ? Bubble.flipped($0.frame) : nil } }
        presence.field = { [weak self] in self?.panel?.field(at: $0) }
        presence.away = { [weak self] in self?.pointerIsAway = $0 }
        presence.yesKey = { [weak self] in self?.keys.label(.allow) }
        presence.bubble.decide = { [weak self] in self?.decide($0, id: $1) }
        presence.bubble.reply = { [weak self] in self?.summon() }
        // It comes out of the sign in the pill.
        stage.home = { [weak self] in self?.panel.flatMap { $0.isVisible ? Bubble.flipped($0.frame) : nil }.map { CGPoint(x: $0.minX + 10, y: $0.minY + 8) } }
        live.confirming = { [weak self] on in
            guard let self else { return }
            keys.enableAllow(on)
            // A question can wait for hours. The microphone does not.
            if on { voice.rest(after: 60) } else if live.running { voice.stay() }
        }
        live.stepAside = { [weak self] in await self?.stepAside() }
        live.returned = { [weak self] words in
            guard let self else { return }
            // Whatever was typed meanwhile stays, after the words that came back.
            goal = goal.isEmpty ? words : words + " " + goal
        }
        live.missed = { [weak self] in self?.summon() }
        live.yesKey = { [weak self] in self?.keys.name(.allow) }
        live.room = { [weak self] in self?.voice.room ?? .quiet }
        live.hears = { [weak self] in self?.voice.isOpen == true }
        // Speech goes to the app underneath as well as to Volaire, so that is where the keyboard belongs.
        // Words out of a video, or for somebody else, must not take it away from someone who types here.
        live.spoken = { [weak self] sure in
            if let self, mayTakeKeys(sure) { panel?.giveBackKeys() }
        }
        live.changed = { [weak self] in
            self?.presence.worked($0)
            self?.worked($0)
        }
        live.diary = diary
        voice.wentOff = { [diary] in diary?.remark($0) }
        voice.heard = { [weak self] in self?.hear($0) }
        voice.meant = { [weak self] in self?.live.meant() }
        voice.left = { [weak self] in self?.keep($0) }
        voice.expect = { [weak self] in self?.live.expectWords() }
        voice.look = { [weak self] in self?.live.look(at: $0, sound: $1, before: $2, isWhole: $3) ?? Task { nil } }
        voice.judge = { [weak self] in self?.live.isAimed($0, sound: $1, before: $2) ?? Task { nil } }
        studio.signedOut = { [weak self] in
            // Without an account there is nobody to listen for, and nothing that would show it.
            self?.voice.drop()
            self?.voice.close()
            self?.live.signedOut()
            self?.presence.forget()
            self?.attend()
        }
        studio.failedToResume = { [weak self] in self?.attend() }
        updater?.isFree = { [weak self] in self?.isFree == true }
        updater?.isWorking = { [weak self] in self?.working == true }
    }

    /// Nobody would notice if Volaire was gone for a moment: nothing runs, waits, is being said or written, also not to others or in a call, and the last time is a while ago.
    /// A new copy could not tell that the Mac is locked, so it waits for that to end.
    var isFree: Bool {
        guard used.timeIntervalSinceNow < -Updater.calm, !working, !writing, goal.isEmpty, !workspaceOpen, welcome == nil, absences.isEmpty, voice.isSilent, !voice.isTalkedOver, !voice.isCall, !presence.bubble.isOpen, !studio.locked else { return false }
        return switch live.phase {
        case .idle, .finished, .stopped, .failed: true
        case .working, .asking, .confirming: false
        }
    }

    /// Listens only while Volaire could do something, and while the panel shows that it listens.
    func attend() { voice.away(!usesLive || workspaceOpen || welcome != nil || !absences.isEmpty) }

    /// The microphone button. The sign-in may have come back only a moment ago, and the microphone with it.
    func toggleVoice() {
        let on = !voice.isOpen
        attend()
        voice.turn(on: on)
    }

    /// Nobody can tell yet whether words are for Volaire that only sound like it.
    func mayTakeKeys(_ sure: Bool) -> Bool { !voice.isGuess && (sure || !voice.hasCompany) }

    /// Lets the live session reach a panel that is made later.
    @MainActor private final class PanelDoor {
        weak var panel: QuickPanel?
        weak var bubble: Bubble?

        func letThrough(_ on: Bool) {
            panel?.ignoresMouseEvents = on
            bubble?.letThrough(on)
        }
    }
    @ObservationIgnored private let door: PanelDoor

    var usesLive: Bool { studio.signedIn || studio.resuming || live.running }
    var working: Bool { live.running || session.running }

    /// `older` copies of Volaire are quitting and may still be saving a renewed sign-in.
    func start(after older: [NSRunningApplication] = []) {
        if older.isEmpty { defaults.removeObject(forKey: Self.spot) }
        keys.pressed = { [weak self] key in
            switch key {
            case .summon: self?.summon()
            case .stop: self?.stop()
            case .allow: self?.decide(true)
            }
        }
        keys.register()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.recent.activated(pid, among: WindowReader.applications()) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerKeys() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.panel?.isVisible == true { self.panel?.place() }
                self.presence.rearrange()
            }
        }
        studio.resume {
            let turns = Int((PlanConnection.longestSettle + 3) * 20)
            for _ in 0..<turns where older.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(50)) }
        }
        // Nobody asked for the microphone by starting the app, unless it was to stay on.
#if TRIAL
        if !Trial.isQuiet { summon(listening: false) }
#else
        if !greet() {
            // After an update that nobody has asked for, it must not take the keyboard. The panel comes by itself with the microphone.
            if CommandLine.arguments.contains(Self.quietly) { stand() } else { summon(listening: false) }
            voice.resume()
        }
        updater?.begin()
#endif
        voice.warm()
        Task.detached { Doorkeeper.warm() }
        watchForAbsence()
        diary?.tidy()
        // It can stay open for weeks.
        Task { [weak self] in while (try? await Task.sleep(for: .seconds(6 * 3600))) != nil, let self { diary?.tidy() } }
#if TRIAL
        Trial.start(self)
#endif
    }

    // MARK: First launch

    private static let wasThrough = "welcomed", hasBegun = "welcomeBegun"
    /// Where the user has put the panel. A copy that takes over leaves it there.
    static let spot = "panelSpot"
    @ObservationIgnored var defaults = UserDefaults.standard

    /// Opens the welcome if something is still missing that Volaire cannot do without.
    private func greet() -> Bool {
        refreshAccess()
        let isAstray = Welcome.isAstray(Bundle.main.bundleURL)
        guard Welcome.isDue(wasThrough: defaults.bool(forKey: Self.wasThrough), hasBegun: defaults.bool(forKey: Self.hasBegun), isAstray: isAstray, hands: trusted, eyes: screenAllowed, hasSignIn: usesLive) else {
            defaults.set(true, forKey: Self.wasThrough)
            return false
        }
        if !isAstray { defaults.set(true, forKey: Self.hasBegun) }
        let steps = Welcome(hears: Voice.isPossible, isAstray: isAstray, keys: { [weak self] in self?.keys.label(.summon) }, access: .real(self))
        begin(steps, in: WelcomeWindow(steps))
        steps.start()
        return true
    }

    func begin(_ steps: Welcome, in window: NSWindow?) {
        welcome = (steps, window)
        window?.delegate = self
        steps.gotOn = { [weak self] in
            self?.refreshAccess()
            self?.showWelcome()
        }
        // macOS asks its last question about the screen at the first picture. Better now than during a task.
        // From there on nothing is missing, so it need not come back, even if somebody closes it instead of taking off.
        steps.whenReady = { [weak self] in
            self?.live.prepare()
            self?.defaults.set(true, forKey: Self.wasThrough)
        }
        if steps.page == .ready { steps.whenReady?() }
        steps.ended = { [weak self] in self?.endWelcome(isReady: $0) }
        attend()
        showWelcome()
    }

    private func showWelcome() {
        guard let window = welcome?.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Whoever closes it early gets the panel, which says what is missing, and sees the welcome again next time.
    private func endWelcome(isReady: Bool) {
        guard let (steps, window) = welcome else { return }
        welcome = nil
        steps.stop()
        window?.delegate = nil
        window?.close()
        summon(listening: false)
        attend()
        // The last page has said that it listens from now on.
        if isReady, steps.done.contains(.ears), !voice.isInUse { voice.toggle() }
    }

    /// While the Mac is locked or its screen sleeps, Volaire could do nothing, so it does not listen either. The same while another user has the screen.
    func watchForAbsence() {
        func watch(_ center: NotificationCenter, _ begins: Notification.Name, _ ends: Notification.Name) {
            for (name, isAbsent) in [(begins, true), (ends, false)] {
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if isAbsent { self.absences.insert(begins) } else { self.absences.remove(begins) }
                        // Whoever comes back wants something.
                        self.used = Date()
                        self.attend()
                    }
                }
            }
        }
        watch(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"))
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
    }
    /// Each of them ends by itself. An unlock says nothing about a screen that sleeps.
    @ObservationIgnored private var absences: Set<Notification.Name> = []

    func registerKeys() {
        keys.register()
        if !keys.ready(.stop) {
            live.stop()
            session.stop()
        }
    }

    func captureFront() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        recent.activated(app.processIdentifier, among: WindowReader.applications())
    }

    func refreshAccess() {
        trusted = WindowReader.trustedEverywhere
        let granted = CGPreflightScreenCaptureAccess()
        if granted && !screenAllowed { WindowDriver.prepareScreenReader() }
        screenAllowed = granted
    }

    func enableScreen() {
        defer { refreshAccess() }
        guard !CGPreflightScreenCaptureAccess() else { return }
        Grant.eyes.ask(again: requestedScreen)
        requestedScreen = true
    }

    func enableHands() {
        defer { refreshAccess() }
        guard !WindowReader.trustedEverywhere else { return }
        Grant.hands.ask(again: requestedHands)
        requestedHands = true
    }

    // MARK: Requests

    /// Work left over from the workspace must settle before a request starts.
    var workspaceSettling: Bool { !session.running && studio.locked }

    private var canWork: Bool { keys.ready(.stop) && !workspaceOpen && (usesLive ? trusted && screenAllowed : !workspaceSettling) }
    var canSubmit: Bool {
        canWork && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func submit() -> Bool {
        refreshAccess()
        guard canSubmit else { return false }
        if usesLive {
            let text = goal
            goal = ""
            presence.isTyped = true
            // The app underneath gets the keyboard back before anything is typed into it.
            panel?.giveBackKeys()
            live.submit(text)
            return true
        }
        session.submit(goal.trimmingCharacters(in: .whitespacesAndNewlines),
                       front: recent.current(among: WindowReader.applications()), hosted: false, screen: screenAllowed)
        return true
    }

    // MARK: Voice

    private func hear(_ heard: Heard) {
        used = Date()
        if heard == .began {
            refreshAccess()
            presence.isTyped = false
        }
        guard usesLive, canWork else {
            // What cannot run now waits in the field.
            if case .ended(let words) = heard { keep(words.text) }
            return
        }
        live.hear(heard, began: voice.began, isMeant: voice.isMeant, isGuess: voice.isGuess)
    }

    /// Leaves words in the field, so the user can send them or go on writing.
    private func keep(_ words: String) { goal = goal.isEmpty ? words : goal + " " + words }

    private func worked(_ on: Bool) {
        used = Date()
        justStopped = !on && live.phase == .stopped
        if on { return voice.stay() }
        if justStopped {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                self?.justStopped = false
            }
        }
        // The rest of a sentence must not start again what has just ended. Words said into a question may be its answer.
        if live.phase != .finished, live.phase != .asking { voice.drop() }
        voice.workEnded(asking: live.phase == .asking, led: live.cameToSomething)
        attend()
    }

    /// Someone who types does not want to be listened to at the same time.
    func typed() {
        guard writing, voice.isOpen, !goal.isEmpty else { return }
        voice.drop()
        if voice.staysOn { voice.unattend() } else { voice.close() }
        live.unhear()
    }

    /// Says yes or no to the step that waits. The app underneath gets the keyboard back first.
    func decide(_ yes: Bool, id: Int? = nil) {
        panel?.giveBackKeys()
        live.decide(yes, id: id)
    }

    /// Volaire can be the front app, such as right after launch. Keys would then go to it.
    private func stepAside() async {
        guard NSApplication.shared.isActive else { return }
        let app = recent.current(among: WindowReader.applications()).flatMap { NSRunningApplication(processIdentifier: $0.id) }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        guard let app else { return }
        NSApplication.shared.yieldActivation(to: app)
        app.activate()
        for _ in 0..<40 where NSApplication.shared.isActive { try? await Task.sleep(for: .milliseconds(25)) }
    }

    func stop() {
        // Also what is being said right now, even if nothing has come of it yet.
        voice.drop()
        live.stop()
        session.stop()
        if workspaceOpen { studio.stop() }
    }

    // MARK: Panel

    var panelVisible: Bool { panel?.isVisible == true }

    /// Something has to be done before Volaire can work or listen.
    var needsSomething: Bool {
        if !trusted || !screenAllowed || !keys.ready(.stop) || studio.signInIssue != nil { return true }
        return switch voice.state {
        case .loading, .failed: true
        case .off, .opening, .on: voice.doubt != nil
        }
    }
    /// Nobody writes, so one line is enough.
    var isLine: Bool { usesLive && !writing && !needsSomething }

    func keepRequests(_ on: Bool) {
        keepsRequests = on
        diary?.turn(on: on)
    }

    func showRequests() {
        guard let diary else { return }
        diary.tidy()
        diary.settle()
        let hasFile = FileManager.default.fileExists(atPath: diary.file.path)
        NSWorkspace.shared.activateFileViewerSelecting([hasFile ? diary.file : diary.file.deletingLastPathComponent()])
    }

    /// Not while a question waits, because the answer would take its place.
    var hasLastAnswer: Bool { presence.bubble.last != nil && !live.running && live.phase != .asking }
    func showLastAnswer() { presence.showLast() }

    /// Hides the pill once nobody writes, nothing runs and the microphone is off. It must be in view as long as one of these is true.
    private func arrange() {
        attend()
        let isNeeded = !usesLive || writing || live.running || voice.isOpen || !trusted || !screenAllowed || !keys.ready(.stop) || !studio.signedIn
        // Something to read, or a request that came back.
        let isLong = needsSomething || !goal.isEmpty || live.phase == .failed
        tucking?.cancel()
        tucking = nil
        // Nobody may be listened to without seeing it. A language that has loaded, for one, opens the microphone by itself.
        if let panel, !panel.isVisible, !workspaceOpen, voice.isOpen || live.running {
            panel.place()
            panel.orderFrontRegardless()
            updatePlace()
        }
        guard !isNeeded else { return }
        tucking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isLong ? 12 : 2.5))
            guard !Task.isCancelled, let self else { return }
            panel?.orderOut(nil)
            updatePlace()
        }
    }

    private func follow() {
        withObservationTracking { arrange() } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
    }

    /// Ready, without showing anything.
    private func stand() {
        live.prepare()
        panel = panel ?? makePanel()
    }

    func summon() { summon(listening: true) }

    private func summon(listening: Bool) {
        used = Date()
        if welcome != nil { return showWelcome() }
        captureFront()
        refreshAccess()
        live.prepare()
        // It has to exist from now on, because it shows whenever the microphone is on.
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // Closing a busy workspace would cancel its work and dismiss its sheets.
        if workspaceOpen, studio.locked || workspace?.attachedSheet != nil { return openWorkspace() }
        workspace?.close()
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if !panel.isVisible || !panel.isHere { panel.place() }
        // The panel takes the keyboard without making Volaire the front app.
        panel.makeKeyAndOrderFront(nil)
        summons += 1
        if listening, usesLive { voice.summon() }
        // Corrections can come at any time, until the work ends.
        if case .confirming = live.phase { voice.rest(after: 60) } else if live.running { voice.stay() }
    }

    /// Escape stops a running request first. The next press hides the panel, or only the field while Volaire listens:
    /// nobody may be listened to without seeing it. A click on the microphone ends that.
    func escape() {
        if working { return stop() }
        guard voice.isInUse, voice.staysOn, writing else { return hidePanel() }
        voice.drop()
        voice.unattend()
        live.leave()
        presence.leave()
        panel?.giveBackKeys()
        updatePlace()
        if NSApplication.shared.isActive { NSApp.hide(nil) }
    }

    private func hidePanel() {
        voice.drop()
        voice.close()
        live.leave()
        session.leave()
        presence.leave()
        panel?.orderOut(nil)
        updatePlace()
        // Hiding returns the keyboard to the app the user came from.
        if NSApplication.shared.isActive { NSApp.hide(nil) }
    }

    private func makePanel() -> QuickPanel {
        let panel = QuickPanel(content: PanelRoot(desktop: self) { [weak self] size in
            guard let self else { return }
            self.panel?.fit(size, line: isLine)
        })
        door.panel = panel
        panel.keys = { [weak self] in self?.took(keys: $0) }
        panel.busy = { [weak self] in self?.live.running == true }
        panel.escape = { [weak self] in self?.escape() }
        panel.submit = { [weak self] in self?.submit() }
        panel.delegate = self
        if let spot = defaults.string(forKey: Self.spot) { panel.chosen = NSPointFromString(spot) }
        follow()
        return panel
    }

    /// The panel has the keyboard, or the app underneath has it again.
    func took(keys on: Bool) {
        used = Date()
        writing = on
        updatePlace()
        live.hold(on)
        // The user may come straight from System Settings.
        if on { refreshAccess() }
    }

    private func updatePlace() {
        guard let panel, panel.isVisible, let main = NSScreen.screens.first else { return place.update(frame: .null, key: false) }
        let frame = panel.frame
        place.update(frame: CGRect(x: frame.minX, y: main.frame.maxY - frame.maxY, width: frame.width, height: frame.height),
                     key: panel.isKeyWindow)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        panel.wasMoved()
        if let spot = panel.chosen { defaults.set(NSStringFromPoint(spot), forKey: Self.spot) }
        updatePlace()
    }
    func windowDidResize(_ notification: Notification) { updatePlace() }

    // MARK: Workspace

    func openWorkspace() {
        if !workspaceOpen {
            voice.drop()
            voice.close()
            live.leave()
            session.leave()
            presence.leave()
            panel?.orderOut(nil)
            updatePlace()
            workspace = makeWorkspace()
            workspaceOpen = true
            attend()
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        workspace?.makeKeyAndOrderFront(nil)
    }

    private func makeWorkspace() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.title = "Volaire"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        let content = NSHostingController(rootView: WorkspaceRoot(desktop: self))
        content.sizingOptions = [.minSize]
        window.contentViewController = content
        window.setContentSize(NSSize(width: 1090, height: 760))
        window.center()
        window.setFrameUsingName("VolaireWorkspace")
        window.setFrameAutosaveName("VolaireWorkspace")
        window.delegate = self
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return true }
        if working { stop() }
        hidePanel()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let mine = welcome?.window, window === mine { return endWelcome(isReady: false) }
        guard window === workspace else { return }
        for sheet in window.sheets { window.endSheet(sheet) }
        workspace = nil
        workspaceOpen = false
        // A panel request that is still settling uses the same Studio.
        if !session.running { studio.stop() }
        attend()
    }

    /// Another copy takes over. For a moment there are two, and only that one may hear or show anything.
    func letGo() {
        keys.letGo()
        quit()
        for window in NSApp?.windows ?? [] { window.orderOut(nil) }
    }

    func quit() {
        voice.close()
        live.leave()
        session.stop()
        studio.stop()
        diary?.settle()
    }
}

private struct WorkspaceRoot: View {
    let desktop: Desktop

    var body: some View {
        VStack(spacing: 0) {
            if desktop.session.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Stopping the last request…").foregroundStyle(.secondary)
                }.padding(8)
            }
            Home(studio: desktop.studio).disabled(desktop.session.running)
        }
        .frame(minWidth: 960, minHeight: 704)
    }
}

/// Shows the live panel, or the local one until ChatGPT is connected.
private struct PanelRoot: View {
    let desktop: Desktop
    let resized: (CGSize) -> Void

    var body: some View {
        Group {
            if desktop.usesLive { LivePanel(desktop: desktop) } else {
                DesktopPanel(desktop: desktop).background(.regularMaterial, in: .rect(cornerRadius: 18, style: .continuous))
            }
        }
        .background(GeometryReader { area in
            Color.clear
                .onAppear { resized(area.size) }
                .onChange(of: area.size) { _, size in resized(size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tint(Color(nsColor: Look.ink))
        // macOS asks its last question about the screen at the first picture. Better now than during a task.
        .onChange(of: desktop.studio.signedIn) { _, on in if on { desktop.live.prepare() } }
    }
}

/// Buttons in the panel work on the first click, even while another app has the keyboard.
private final class PanelContent<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// While Volaire works in another app, a click on a button must not take the keyboard from it.
    override var needsPanelToBecomeKey: Bool { (window as? QuickPanel)?.busy?() != true }
}

/// The pill at the top of the screen. It stays in view while Volaire works in other apps, and only then.
final class QuickPanel: NSPanel {
    /// Of the panel without ChatGPT.
    static let width: CGFloat = 600
    var escape: (() -> Void)?
    var submit: (() -> Void)?
    /// Called when the panel gets or loses the keyboard.
    var keys: ((Bool) -> Void)?
    /// Whether Volaire is working in another app right now.
    var busy: (() -> Bool)?
    private var refusesKeys = false

    init(content: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Volaire"
        hasShadow = true
        // Above the menu bar, where there is room for one line.
        level = .statusBar
        hidesOnDeactivate = false
        // “Hide Others” in another app must not hide that Volaire works or listens.
        canHide = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isRestorable = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = PanelContent(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentView = host
    }

    override var canBecomeKey: Bool { !refusesKeys }

    override func becomeKey() {
        super.becomeKey()
        keys?(true)
    }

    override func resignKey() {
        super.resignKey()
        keys?(false)
    }

    /// Hands the keyboard to the app underneath and stays in view.
    func giveBackKeys() {
        guard isKeyWindow else { return }
        let animation = animationBehavior
        animationBehavior = .none
        refusesKeys = true
        orderOut(nil)
        orderFrontRegardless()
        refusesKeys = false
        animationBehavior = animation
    }

    enum KeyAction { case escape, submit, consume, forward }

    static func action(code: Int, plain: Bool, repeating: Bool, composing: Bool, editing: Bool) -> KeyAction {
        guard plain, !composing else { return .forward }
        if code == kVK_Escape { return repeating ? .consume : .escape }
        if editing && [kVK_Return, kVK_ANSI_KeypadEnter].contains(code) {
            return repeating ? .consume : .submit
        }
        return .forward
    }

    /// A wrapping text field can interpret Return as a line break. Route
    /// only a plain Return in its editor, respecting input method composition.
    override func sendEvent(_ event: NSEvent) {
        // Keys that Volaire pressed for another app never belong in its own panel.
        if [.keyDown, .keyUp].contains(event.type), let source = event.cgEvent, UserWatch.isOwn(source) { return }
        if event.type == .keyDown {
            let composing = (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            switch Self.action(code: Int(event.keyCode), plain: plain, repeating: event.isARepeat,
                               composing: composing, editing: (firstResponder as? NSTextView)?.isEditable == true) {
            case .escape: escape?(); return
            case .submit: submit?(); return
            case .consume: return
            case .forward: break
            }
        }
        super.sendEvent(event)
    }

    // MARK: Place

    /// The middle of its upper edge, if the user has moved it.
    var chosen: NSPoint?
    private var isPlacing = false
    private var isLine = false
    private var home: NSScreen?

    /// The pointer is on the same screen.
    var isHere: Bool { home.map { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? false }

    /// Opens on the screen with the pointer.
    func place() {
        let pointer = NSEvent.mouseLocation
        home = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? .main
        if let spot = chosen, home?.frame.contains(spot) != true { chosen = nil }
        put(frame.size)
    }

    /// Where the field will be, in global points from the top left. Two lines high, because an answer can be longer than one.
    func field(at point: CGPoint) -> CGRect? {
        guard let screen = NSScreen.screens.first(where: { Bubble.flipped($0.frame).contains(point) }) else { return nil }
        let top = chosen.flatMap { screen.frame.contains($0) ? $0 : nil } ?? NSPoint(x: screen.frame.midX, y: Self.top(of: screen, line: false))
        return Bubble.flipped(NSRect(x: top.x - LivePanel.width / 2, y: top.y - 70, width: LivePanel.width, height: 70)).insetBy(dx: -8, dy: -8)
    }

    /// Called for every move. Those of its own do not count.
    func wasMoved() { if !isPlacing { chosen = NSPoint(x: frame.midX, y: frame.maxY) } }

    /// Grows downward and stays centered, so the text stays under the user's eyes.
    func fit(_ size: CGSize, line: Bool) {
        let size = CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        guard size.width > 0, size.height > 0, size != frame.size || line != isLine else { return }
        isLine = line
        put(size)
    }

    private func put(_ size: CGSize) {
        guard let screen = home ?? screen ?? .main else { return }
        let top = chosen ?? NSPoint(x: screen.frame.midX, y: Self.top(of: screen, line: isLine))
        var next = NSRect(x: (top.x - size.width / 2).rounded(), y: top.y - size.height, width: size.width, height: size.height)
        next.origin.x = max(screen.frame.minX, min(next.minX, screen.frame.maxX - size.width))
        next.origin.y = max(screen.visibleFrame.minY, next.minY)
        if chosen == nil, isLine, next.maxY > screen.visibleFrame.maxY {
            next.origin.x = Self.clear(next, of: Self.others(above: level.rawValue), in: screen.frame)
        }
        isPlacing = true
        setFrame(next, display: true)
        isPlacing = false
        invalidateShadow()
    }

    /// Other apps keep a timer or a player in the middle of the menu bar. Beside it both can be seen.
    static func clear(_ frame: NSRect, of others: [NSRect], in screen: NSRect) -> CGFloat {
        func other(at x: CGFloat) -> NSRect? { others.first { $0.insetBy(dx: -4, dy: 0).intersects(NSRect(x: x, y: frame.minY, width: frame.width, height: frame.height)) } }
        guard let first = other(at: frame.minX) else { return frame.minX }
        // It starts right beside it and grows away from it, so it stays in place while its words change. There can be several in a row.
        var right = first.maxX + 8, left = first.minX - 8 - frame.width
        for _ in others { if let next = other(at: right) { right = next.maxX + 8 } }
        for _ in others { if let next = other(at: left) { left = next.minX - 8 - frame.width } }
        return right + frame.width <= screen.midX + screen.width / 4 || left < screen.minX ? right : left
    }

    /// Small windows of other apps that would be on top.
    private static func others(above level: Int) -> [NSRect] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer >= level, (window[kCGWindowOwnerPID as String] as? Int32) != getpid(),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.height < 80, bounds.width < 700 else { return nil }
            return Bubble.flipped(bounds)
        }
    }

    /// The middle of a wide menu bar is empty, so one line fits there and covers nothing. Everything else is right below it.
    static func top(of screen: NSScreen, line: Bool) -> CGFloat {
        let bar = screen.frame.maxY - screen.visibleFrame.maxY
        if line, screen.frame.width >= 2200, screen.safeAreaInsets.top == 0, bar >= LivePanel.lineHeight { return screen.frame.maxY - ((bar - LivePanel.lineHeight) / 2).rounded(.down) }
        return screen.visibleFrame.maxY - 6
    }
}
