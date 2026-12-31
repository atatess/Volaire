import SwiftUI
import VolaireAX
import VolaireCore

struct VolaireApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // AppKit owns both windows, so SwiftUI has none to open at launch.
    var body: some Scene {
        let desktop = delegate.desktop
        MenuBarExtra("Volaire", systemImage: "sparkle.magnifyingglass") {
            Button("Show Volaire", action: desktop.summon)
            Button("Show Last Answer", action: desktop.showLastAnswer).disabled(!desktop.hasLastAnswer)
            Button("Stop", action: desktop.stop)
            Divider()
            Button("Open Workspace", action: desktop.openWorkspace)
            Divider()
            UpdateMenu(updater: desktop.updater)
            Divider()
            Button("Quit Volaire") { NSApp.terminate(nil) }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Show Quick Panel", action: desktop.summon)
                    .keyboardShortcut("n", modifiers: .command)
                Button("Open Workspace", action: desktop.openWorkspace)
                    .keyboardShortcut("0", modifiers: .command)
            }
            CommandMenu("Session") {
                Button("Stop", action: desktop.stop)
                    .keyboardShortcut(".", modifiers: .command)
                Button("Refresh document", action: desktop.studio.refresh)
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!desktop.workspaceOpen || desktop.session.running
                              || desktop.studio.locked || desktop.studio.page != .studio)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
#if TRIAL
    let desktop = Desktop(studio: Trial.studio, voice: Trial.voice, mind: Trial.mind)
#else
    let desktop = Desktop(diary: Diary(), updater: Updater())
#endif

    private var older: [NSRunningApplication] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        desktop.captureFront()
        closeOlderCopies()
    }
    func applicationDidFinishLaunching(_ notification: Notification) { desktop.start(after: older) }
    func applicationDidBecomeActive(_ notification: Notification) { desktop.refreshAccess() }
    func applicationWillTerminate(_ notification: Notification) {
        desktop.quit()
        desktop.updater?.quit()
    }

    /// Quitting while OpenAI replaces the saved sign-in would lose it.
    /// And after an update, this copy only goes when the new one runs.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let connection = desktop.studio.connection, updater = desktop.updater, isReplaced = updater?.state == .changing
        guard connection.settling || isReplaced else { return .terminateNow }
        desktop.stop()
        if isReplaced {
            updater?.isLeaving = true
            desktop.letGo()
        }
        Task {
            if isReplaced {
                await updater?.leave()
                if let why = updater?.farewell { Self.sayGoodbye(why) }
            }
            await connection.settle()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// No copy of Volaire works any more, so the user has to hear of it from this one.
    private static func sayGoodbye(_ why: String) {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = ("Volaire could not be updated", why + ".")
        alert.addButton(withTitle: "Open the Page")
        alert.addButton(withTitle: "Quit")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(Updater.page) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Two copies would fight over the shortcuts and the saved sign-in, so the newest one stays. Two that start at the same time must not close each other.
    private func closeOlderCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        older = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0 != .current && Self.isOlder($0, than: .current) }
        for copy in older { copy.terminate() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == id else { return }
            MainActor.assumeIsolated { self?.desktop.keys.registerAgain() }
        }
    }

    static func isOlder(_ one: NSRunningApplication, than other: NSRunningApplication) -> Bool {
        isOlder((one.launchDate, one.processIdentifier), than: (other.launchDate, other.processIdentifier))
    }

    static func isOlder(_ one: (start: Date?, id: Int32), than other: (start: Date?, id: Int32)) -> Bool {
        // Without a date it was not opened by macOS, and that says nothing about its age.
        guard let first = one.start, let second = other.start else { return true }
        return first == second ? one.id < other.id : first < second
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if desktop.workspaceOpen { desktop.openWorkspace() } else { desktop.summon() }
        return false
    }

    /// Command-Tab can reveal the app after Escape hid it with no window open.
    func applicationDidUnhide(_ notification: Notification) {
        if !desktop.workspaceOpen, !desktop.panelVisible { desktop.summon() }
    }
}

struct AccessHelp: View {
    @State private var hasAsked = false

    var body: some View {
        HStack {
            Button(hasAsked ? "Open System Settings" : "Allow") {
                Grant.hands.ask(again: hasAsked || WindowReader.trustedEverywhere)
                hasAsked = true
            }
            Button("Show app in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
            .help("To add this copy of Volaire to the list by hand.")
        }
    }
}

struct Home: View {
    @Bindable var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                Text("Volaire").font(.system(size: 18, weight: .semibold))
                Spacer()
                Picker("Section", selection: $studio.page) {
                    ForEach(Page.allCases, id: \.self) { tab in Text(tab.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 340)
                .disabled(studio.locked)
                Spacer()
                if let active = studio.active ?? studio.apps.activity {
                    ProgressView().controlSize(.small)
                    Text(active).foregroundStyle(.secondary).lineLimit(1)
                    if active == "Planning…" {
                        Text(studio.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Button("Stop", systemImage: "stop.fill", action: studio.stop)
                        .keyboardShortcut(.cancelAction)
                } else {
                    let onDevice = studio.page == .inspector || (studio.page == .apps ? !studio.apps.hosted : studio.engine == .local)
                    Label(onDevice ? "On device" : (studio.signedIn ? "Using ChatGPT plan" : "Connect plan"),
                          systemImage: onDevice ? "lock" : "person.crop.circle")
                        .foregroundStyle(.secondary)
                }
            }.frame(height: 54).padding(.horizontal, 22)
            Divider()
            if let message = studio.error {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if studio.showAccessHelp { AccessHelp().fixedSize() }
                    Button("Dismiss", systemImage: "xmark") { studio.error = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }.padding(12).background(.orange.opacity(0.12))
            }
            switch studio.page {
            case .apps: AppWorkspace(studio: studio, session: studio.apps)
            case .studio: Workshop(studio: studio)
            case .account: Account(studio: studio)
            case .inspector:
                Inspector(useText: studio.useSource)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.indigo)
        .sheet(item: $studio.approval) { approval in
            Consent(studio: studio, item: approval).id(approval.id)
        }
        .sheet(item: $studio.searchSheet) { sheet in
            SearchSheetView(studio: studio, sheet: sheet).id(sheet.id)
        }
    }
}

private struct Workshop: View {
    @Bindable var studio: Studio
    @State private var confirmSwitch = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Label(studio.targetName, systemImage: studio.live ? "macwindow.on.rectangle" : "rectangle.inset.filled")
                                .font(.headline).lineLimit(1)
                            Spacer(minLength: 4)
                            if !studio.live {
                                SendButtons(studio: studio)
                                Divider().frame(height: 16)
                                Button("Reset slide", systemImage: "arrow.counterclockwise", action: studio.resetPreview)
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Reset the practice slide")
                            }
                            Button(studio.live ? "Close practice" : "Open practice window") { confirmSwitch = true }
                        }
                        .disabled(studio.locked)
                        .confirmationDialog(studio.live ? "Close the practice window?" : "Start a fresh practice slide?",
                                            isPresented: $confirmSwitch) {
                            Button(studio.live ? "Close practice" : "Open practice", action: studio.toggleTarget)
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This replaces the current draft. Practice uses Accessibility to edit only a separate, disposable Volaire window. No other app receives input.")
                        }
                        if !studio.live { OutputStatus(studio: studio) }
                    }
                    SlideView(snapshot: studio.snapshot)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack {
                        Text("Source text").font(.headline)
                        Spacer()
                        if studio.source != Practice.source {
                            Button("Restore sample") { studio.source = Practice.source }
                        }
                        FindOnPageButton(studio: studio)
                        VisibleTextMenu(studio: studio)
                        SelectionMenu(studio: studio)
                        Button("Inspect a window", systemImage: "scope") { studio.page = .inspector }
                            .labelStyle(.iconOnly).help("Inspect a window")
                    }.buttonStyle(.borderless).disabled(studio.locked)
                    if let reading = studio.reading {
                        ReadingNotice(reading: reading, edited: studio.editedSinceReading)
                        if let title = reading.pageTitle, !studio.editedSinceReading {
                            Button { studio.addPageCredit() } label: {
                                Text(verbatim: "Add page credit · \(title)").lineLimit(1)
                            }.buttonStyle(.borderless).disabled(studio.locked).help(title)
                        }
                    }
                    TextEditor(text: $studio.source).font(.body).scrollContentBackground(.hidden)
                        .frame(height: studio.reading == nil ? 60 : 120)
                        .padding(9)
                        .background(.background, in: .rect(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                        .disabled(studio.locked)
                }.padding(22)
                Divider()
                FieldPanel(studio: studio).frame(width: 271)
            }
            Divider()
            composer
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Picker("Planner", selection: $studio.engine) {
                    ForEach(Engine.allCases, id: \.self) { engine in Text(engine.rawValue) }
                }.labelsHidden().frame(width: 112)
                TextField(studio.engine == .local ? "Try “\(ExtractiveSlide.command)” or “Title: A new chapter”" : "Describe a slide or revision", text: $studio.goal)
                    .textFieldStyle(.plain).font(.system(size: 16)).onSubmit(studio.run)
                if studio.needsRefresh {
                    Button("Read current state", action: studio.refresh).buttonStyle(.borderedProminent)
                } else {
                    Button(studio.engine == .local ? "Run" : (studio.signedIn ? "Review request" : "Connect"),
                           systemImage: studio.engine == .local ? "play.fill" : "arrow.up", action: studio.run)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(studio.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(10)
            .background(.background, in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.quaternary))
            HStack(spacing: 12) {
                if studio.engine == .local {
                    preset("Draft from source", ExtractiveSlide.command)
                    if studio.source == Practice.source {
                        preset("Sample slide", Practice.example)
                        preset("Sample revision", Practice.revision)
                    }
                    preset("Change layout", studio.snapshot.value("layout") == "focus" ? Practice.layout : "Layout: focus")
                    preset("Edit title", "Title: Our next chapter")
                    Spacer(minLength: 8)
                    Text(studio.source == Practice.source ? "Samples are fixed text" : "Draft copies from your source")
                        .foregroundStyle(.secondary).lineLimit(1)
                        .help("Offline mode uses no model. You can also type Field: value.")
                } else {
                    Label(studio.signedIn ? "Using ChatGPT plan" : "Review text before sharing", systemImage: "hand.raised")
                    UsageLink()
                    Spacer()
                    Button(studio.signedIn ? studio.selectedModelName : "Set up ChatGPT") { studio.page = .account }
                        .buttonStyle(.borderless)
                }
            }.controlSize(.small).font(.callout)
        }.padding(.horizontal, 22).padding(.vertical, 16).disabled(studio.locked)
    }

    private func preset(_ title: String, _ command: String) -> some View {
        Button(title) { studio.goal = command; studio.run() }
            .buttonStyle(.bordered)
            .disabled(studio.needsRefresh)
    }
}

private struct FieldPanel: View {
    let studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Slide fields").font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: studio.refresh)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Read current fields and protect manual changes")
            }
            Text("Pin a field to keep it during revisions.").foregroundStyle(.secondary).font(.callout)
            ForEach(studio.snapshot.controls) { field in
                let pinned = studio.pins.contains(field.id)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(field.value).lineLimit(1).help(field.value)
                    }
                    Spacer(minLength: 1)
                    Button { studio.pin(field.id) } label: {
                        Image(systemName: pinned ? "pin.fill" : "pin")
                            .frame(width: 24, height: 24)
                            .foregroundStyle(pinned ? Color.indigo : Color.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(field.label)")
                }
            }
            Divider().padding(.vertical, 3)
            Text("Activity").font(.headline)
            if studio.events.isEmpty {
                Text("Run a command to see each verified change here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(studio.events) { event in
                        HStack {
                            Image(systemName: event.verified ? "checkmark.circle.fill" : "circle.dotted")
                                .foregroundStyle(event.verified ? Color.teal : Color.secondary)
                            Text(event.label).lineLimit(2)
                            Spacer()
                            if let value = event.milliseconds {
                                Text(value == 0 ? "<1 ms" : "\(value) ms").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }.font(.callout)
            }
        }
        .disabled(studio.locked)
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.background.opacity(0.55))
    }
}
