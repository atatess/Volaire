import AppKit
import SwiftUI
import VolaireAX

struct AppWorkspace: View {
    let studio: Studio
    @Bindable var session: AppSession
    @State private var running = [AppChoice]()
    @State private var query = ""
    @State private var textOnly = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Workspace", systemImage: "macwindow.on.rectangle").font(.headline)
                Spacer()
                Button("Clear", action: session.clear).disabled(session.scope.isEmpty && session.goal.isEmpty && session.log.isEmpty)
                Button("Read again", systemImage: "arrow.clockwise", action: session.refresh)
                    .disabled(session.scope.isEmpty)
                appPicker
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
            Divider()
            if let error = session.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Spacer()
                    if session.needsPermission { AccessHelp() }
                }
                .padding(12).background(.orange.opacity(0.12))
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    if !session.scope.isEmpty {
                        ForEach(session.scope) { choice in
                            ScopeRow(session: session, choice: choice)
                        }
                        Divider()
                    }
                    if let frame = session.frame {
                        if frame.windows.contains(where: \.truncated) {
                            Label("Partial view. Some controls or text may be missing.", systemImage: "eye.trianglebadge.exclamationmark")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        HStack {
                            Picker("View", selection: $textOnly) {
                                Text("Controls (\(session.targets.count))").tag(false)
                                Text("Visible text").tag(true)
                            }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            TextField("Filter", text: $query)
                            if !session.selected.isEmpty {
                                Button("Unmark all") { session.selected.removeAll() }.buttonStyle(.borderless)
                            }
                        }
                        if textOnly {
                            VisibleText(session: session, reports: frame.windows, query: query)
                        } else {
                            TargetList(session: session, query: query)
                        }
                    } else {
                        emptyWorkspace
                    }
                }
                .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Divider()
                GoalPanel(studio: studio, session: session).frame(width: 362)
            }
            Divider()
            HStack {
                Label("Review changes before running. Apps can save, sync or send immediately.", systemImage: "hand.raised")
                Spacer()
                if session.frame != nil {
                    Text(session.selected.isEmpty ? "Automatic" : "\(session.selected.count) marked").foregroundStyle(.secondary)
                }
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 10)
        }
        .disabled(session.locked)
        .sheet(item: $session.review) { item in
            AppConsent(studio: studio, session: session, item: item).id(item.id)
        }
        .onAppear { refreshList() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshList() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshList() }
        .onChange(of: session.scope) { query = ""; textOnly = false }
        .onChange(of: session.found) {
            if session.found != nil { query = ""; textOnly = false }
        }
    }

    private var emptyWorkspace: some View {
        let needsAccess = session.needsPermission || !WindowReader.trusted
        return VStack(spacing: 14) {
            Image(systemName: needsAccess ? "hand.raised" : "macwindow.on.rectangle")
                .font(.system(size: 36, weight: .medium)).foregroundStyle(.indigo)
                .accessibilityHidden(true)
            Text(needsAccess ? "Allow access to app controls" :
                    (session.scope.isEmpty ? "Work across apps" : "Waiting for a window"))
                .font(.title2.bold())
            if needsAccess {
                Text("macOS requires Accessibility permission to read and operate other apps. Add this copy of Volaire in System Settings and turn it on.")
                    .frame(maxWidth: 410)
                if !session.needsPermission {
                    AccessHelp().controlSize(.large)
                }
                Text("Then choose Add app or Read again.").font(.callout)
            } else if session.scope.isEmpty {
                Text("Choose up to four open apps. You’ll see their controls here and review each proposed change before it runs.")
                    .frame(maxWidth: 380)
                appPicker.controlSize(.large)
            } else {
                Text("Show a standard window and close any dialogs. Choose Read again to refresh the controls.")
                    .frame(maxWidth: 380)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refreshList() { running = WindowReader.applications() }

    private var appPicker: some View {
        Menu {
            ForEach(running) { app in
                Button(app.name) { session.setScope(session.scope + [app]) }
                    .disabled(session.scope.contains(app) || session.scope.count >= 4)
            }
            Divider()
            Button("Refresh app list", action: refreshList)
        } label: {
            Label("Add app", systemImage: "plus")
        }
        .fixedSize()
        .help("Read this app’s current window. You can choose up to four apps.")
    }
}

private struct ScopeRow: View {
    let session: AppSession
    let choice: AppChoice

    var body: some View {
        HStack {
            if let icon = NSRunningApplication(processIdentifier: choice.id)?.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
            }
            Text(verbatim: choice.name).fontWeight(.medium)
            if let index = session.scope.firstIndex(of: choice), let windows = session.frame?.windows, windows.indices.contains(index) {
                Text(verbatim: windows[index].windowTitle).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show") { session.show(choice) }.help("Bring this app forward, then read again.")
            Button("Remove \(choice.name)", systemImage: "xmark.circle") {
                session.setScope(session.scope.filter { $0 != choice })
            }.labelStyle(.iconOnly)
        }.buttonStyle(.borderless)
    }
}

private struct TargetList: View {
    @Bindable var session: AppSession
    let query: String

    var body: some View {
        let rows = session.targets.filter { target in
            query.isEmpty || [target.app, target.name, target.role, target.value].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        ScrollViewReader { proxy in
            List(rows) { row in
                ControlRow(session: session, target: row)
                    .listRowBackground(session.found?.id == row.id ? Color.accentColor.opacity(0.15) : Color.clear)
            }
            .listStyle(.inset)
            .onChange(of: session.found, initial: true) {
                if let found = session.found { proxy.scrollTo(found.id, anchor: .center) }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("No matching controls", systemImage: "cursorarrow.slash",
                    description: Text("Try Visible text, a different filter or another window."))
            }
        }
    }
}

private struct ControlRow: View {
    @Bindable var session: AppSession
    let target: WindowTarget
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Mark \(target.name)", isOn: Binding(
                get: { session.selected.contains(target.id) },
                set: { if $0 { session.selected.insert(target.id) } else { session.selected.remove(target.id) } }
            )).toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: target.name).fontWeight(.medium).lineLimit(1)
                Text(verbatim: [target.app, target.role.replacingOccurrences(of: "AX", with: ""), target.value, ControlSequence.supports(target) ? "Autopilot" : ""]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            ForEach(target.verbs, id: \.self) { verb in
                Button(target.actionLabel(verb)) {
                    if verb == .replace {
                        text = session.evidence.isEmpty ? target.value : session.evidence
                        editing = true
                    } else { session.manual(target, verb: verb) }
                }.help("Review this action before running it")
            }
        }
        .padding(.vertical, 5)
        .popover(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: target.name).font(.headline)
                TextField("New text", text: $text, axis: .vertical).lineLimit(3...8)
                HStack {
                    Button("Cancel") { editing = false }
                    Spacer()
                    Button("Review replacement") {
                        editing = false
                        session.manual(target, verb: .replace, text: text)
                    }.disabled(text.isEmpty || text == target.value)
                }
            }.frame(width: 330).padding(16)
        }
    }
}

private struct VisibleText: View {
    let session: AppSession
    let reports: [WindowReport]
    let query: String

    var body: some View {
        List {
            ForEach(reports.indices, id: \.self) { index in
                let report = reports[index]
                Section(report.appName) {
                    ForEach(report.elements) { row in
                        if !row.redacted {
                            ForEach(InsertableText.candidates(for: row)) { item in
                                if !item.text.hasSuffix("…"), query.isEmpty || item.text.localizedCaseInsensitiveContains(query) {
                                    HStack {
                                        Text(verbatim: item.text).lineLimit(3).textSelection(.enabled)
                                        Spacer()
                                        Button("Use \(item.field.rawValue.lowercased())") { session.evidence = item.text }
                                    }.padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
        }.listStyle(.inset)
    }
}

private struct GoalPanel: View {
    private enum Mode { case autopilot, discovery, single, transfer }
    @State private var mode = Mode.autopilot
    @State private var sourcePage: ReadingPage.ID?
    @State private var searchFirst = false
    private var searchable: Bool {
        session.frame?.windows.first?.readingPages.isEmpty == false
    }
    private var web: Bool { mode == .single && session.webCommand }
    private var buttonTitle: String {
        switch mode {
        case .autopilot: "Review plan"
        case .discovery: session.hosted ? "Review request" : "Review search"
        case .single: web ? "Review web action" : session.hosted ? "Review request" : "Suggest next step"
        case .transfer: searchFirst && searchable ? "Review page search" : session.hosted ? "Review request" : "Review transfer"
        }
    }
    let studio: Studio
    @Bindable var session: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should happen?").font(.headline)
            TextField("Describe the outcome in your own words", text: $session.goal, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
            Picker("Run mode", selection: $mode) {
                Text("Autopilot").tag(Mode.autopilot)
                Text("Discover").tag(Mode.discovery)
                Text("One step").tag(Mode.single)
                Text("Transfer").tag(Mode.transfer)
            }.pickerStyle(.segmented).labelsHidden()
            .onChange(of: mode) { session.progressSelection.removeAll() }
            .onChange(of: session.frame?.id) { sourcePage = nil }
            if mode == .single && session.hasWebArea {
                Toggle("Match an exact page command", isOn: $session.usePageControls)
                    .onChange(of: session.usePageControls) { session.progressSelection.removeAll() }
            }
            if !web {
                Picker("Planner", selection: $session.hosted) {
                    Text("On device").tag(false)
                    Text("ChatGPT").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if (mode == .single && !web) || (mode == .autopilot && session.hosted) || !session.evidence.isEmpty {
                HStack {
                    Text("Evidence").font(.subheadline.weight(.medium))
                    Spacer()
                    if !session.evidence.isEmpty {
                        Button("Clear text") { session.evidence = "" }.buttonStyle(.borderless)
                    }
                }
                if mode == .discovery || mode == .transfer || web {
                    Text("Clear the text to continue.").font(.callout)
                } else {
                    TextField("Optional. Pick text from a window or paste it here.", text: $session.evidence, axis: .vertical)
                        .lineLimit(2...3).textFieldStyle(.roundedBorder)
                }
            }
            if session.hosted && !web {
                if studio.signedIn {
                    HStack {
                        Text(verbatim: studio.selectedModelName).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer()
                        if studio.usesPlan { UsageLink().font(.callout) }
                    }
                }
            }
            if mode == .transfer {
                if session.scope.count == 2 {
                    HStack {
                        Text(verbatim: "\(session.scope[0].name) → \(session.scope[1].name)")
                            .font(.callout.bold()).lineLimit(1)
                        Spacer()
                        Button("Swap apps") { session.setScope(Array(session.scope.reversed())) }
                    }
                    if let origin = session.frame?.windows.first, origin.needsPageChoice {
                        Picker("Source page", selection: $sourcePage) {
                            Text("Choose a page").tag(nil as Int?)
                            ForEach(origin.readingPages) { page in
                                Text(verbatim: page.title).tag(Optional(page.id))
                            }
                        }
                    }
                    if searchable {
                        Toggle("Find on page before transfer", isOn: $searchFirst)
                            .help("Let Volaire scroll to a matching passage before reviewing the transfer.")
                    }
                } else {
                    Text("Add the app or website to read, then a second app with an editable field.").font(.callout)
                }
                Text(session.hosted
                     ? "Try “Summarize attendance into Caption”. Review the source excerpt and field before sharing."
                     : "Try “Copy the attendance figures into Caption”. Use the exact field name. Review the excerpt before replacing its contents.")
                    .font(.callout)
                if !session.selected.isEmpty { Text("Unmark all controls to transfer text.").font(.caption) }
            } else if web {
                Text("Use one exact label, like “Turn on Show details” or “Press Next”. Matching stays on this Mac. Review each website action separately.")
                    .font(.callout)
            } else if mode == .discovery {
                Text(session.hosted
                     ? "Name a hidden control and its app. Volaire finds likely places to look. Review the list before sharing it."
                     : "Try “Find Grid” or “Turn on Grid”. Volaire suggests tabs, sections and matching switches to try.")
                    .font(.callout)
                Text("Volaire checks after each change and stops when the control appears.").font(.caption).foregroundStyle(.secondary)
            } else if session.hosted {
                Text(mode == .autopilot
                     ? "Exact commands stay local. For other goals, review the matching controls before sharing them."
                     : "Name the control you want. Review the matching labels and exact request before sharing them.")
                    .font(.callout)
            } else if mode == .autopilot {
                Text("Use full labels, like “Select Details, then turn on Grid”. Use “Find Grid” to search for a hidden control.")
                    .font(.callout)
            } else if !DevicePlanner.available {
                Text("The on-device model is unavailable. Use the buttons beside each control directly.").font(.callout)
            } else if session.selected.isEmpty {
                Toggle("Suggest the next step after each action", isOn: $session.followUp).font(.callout)
                Text("Uses up to 48 distinct actions and their values locally. Mark rows to narrow the choices.").font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Only marked controls are used for this suggestion.").font(.callout)
            }
            if mode != .transfer && !web && (mode != .single || session.hosted) {
                Text(session.selected.isEmpty ? "Automatic selection · Mark controls to narrow the choices." :
                    "Only marked controls are offered. Unmark all for automatic selection.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if session.hosted && !studio.signedIn && !web {
                Button("Open Account") { studio.page = .account }
            } else {
                Button {
                    switch mode {
                    case .autopilot: session.planSequence(model: studio.model)
                    case .discovery: session.planDiscovery(model: studio.model)
                    case .single: session.suggest(model: studio.model)
                    case .transfer:
                        let page = session.frame?.windows.first?.readingPages.first { $0.id == sourcePage }
                        session.transfer(model: studio.model, page: page, findOnPage: searchFirst && searchable)
                    }
                } label: {
                    Label(buttonTitle, systemImage: mode == .transfer ? "arrow.right.square" : mode == .discovery ? "magnifyingglass" : mode == .autopilot ? "list.number" : "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(session.targets.isEmpty || session.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (mode == .transfer && session.scope.count != 2) ||
                          (mode == .single && !web && !session.hosted && !DevicePlanner.available))
            }
            if let notice = session.notice { Text(verbatim: notice).font(.callout).lineLimit(4).textSelection(.enabled) }
            Divider()
            Text("Activity").font(.headline)
            if session.log.isEmpty {
                Text("After you approve a step, its result appears here.").foregroundStyle(.secondary).font(.callout)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(session.log) { event in
                        Label {
                            VStack(alignment: .leading) {
                                Text(verbatim: event.description).lineLimit(2)
                                Text("\(event.status) · \(event.elapsed.formatted(.units(allowed: [.milliseconds])))")
                                    .font(.caption).foregroundStyle(.secondary)
                                if mode == .single, !web, session.hosted, event.progress != nil {
                                    Toggle("Include in next request", isOn: Binding(
                                        get: { session.progressSelection.contains(event.id) },
                                        set: {
                                            if $0 { session.progressSelection.insert(event.id) }
                                            else { session.progressSelection.remove(event.id) }
                                        }
                                    )).font(.caption)
                                }
                            }
                        } icon: {
                            Image(systemName: event.verified ? "checkmark.circle.fill" : "eye")
                                .foregroundStyle(event.verified ? Color.teal : .secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 45)
        }.padding(20)
    }
}

private struct AppConsent: View {
    let studio: Studio
    let session: AppSession
    let item: AppReview
    @State private var usage = PlanUsage.pending

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch item.content {
            case .request, .sequenceRequest, .discoveryRequest:
                if let request = item.request {
                    Text("Review one \(studio.service) request").font(.title2.bold())
                    Text(verbatim: request.model).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if item.automatic {
                                Text("Automatically selected · \(item.offered.count)").font(.headline)
                                ForEach(item.offered) { target in
                                    Text(verbatim: "\(target.app) · \(target.label)")
                                }
                                if let transfer = item.transfer {
                                    sourceDetails(transfer)
                                } else {
                                    Text("Cancel and mark controls to narrow this list.").foregroundStyle(.secondary)
                                }
                                Divider()
                                Text("Exact request").font(.headline)
                            }
                            Text(verbatim: request.text).font(.system(.callout, design: .monospaced))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
                    }.background(.background, in: .rect(cornerRadius: 12))
                    Text("Only this text goes to \(studio.usesPlan ? "OpenAI" : studio.service). Check for private information and remove it before sending.")
                    UsageReview(usage: $usage, service: studio.service)
                    buttons("Send once", enabled: usage.confirmed) { session.send(item, usage: usage, via: studio) }
                }
            case let .pageSearch(search, model):
                Text("Review page search").font(.title2.bold())
                Label("On this Mac", systemImage: "lock").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Page", "\(search.app) · \(search.page.title)")
                        field("Request", item.goal)
                        Divider()
                        Text("Volaire can scroll this page up to \(PageSearch.maxScrolls) times. It checks the text after each move. Scrolling can load more content and the page stays where the search stops.")
                        Text(model == nil
                             ? "You’ll review the passage and field before anything is replaced."
                             : "You’ll review the exact request before anything goes to ChatGPT, then review the replacement separately.")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
                }.background(.background, in: .rect(cornerRadius: 12))
                Text("Use Stop (⌘.) to prevent further scrolling.").foregroundStyle(.secondary)
                buttons("Find on page", enabled: true) { session.approve(item) }
            case let .discovery(plan):
                Text("Review one search").font(.title2.bold())
                Text(item.fromPlan ? "Proposed by ChatGPT · Remaining steps run locally" : "On this Mac")
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Goal", item.goal)
                        field("App and window", "\(plan.app) · \(plan.window.isEmpty ? "Untitled" : plan.window)")
                        Divider()
                        Text("Try in order, only while the target is hidden").font(.headline)
                        ForEach(Array(plan.candidates.enumerated()), id: \.element.id) { i, target in
                            let action = target.role == "AXDisclosureTriangle" ? "Expand" : target.actionLabel(target.verbs[0])
                            Text(verbatim: "\(i + 1). \(action) \(target.label)")
                        }
                        Divider()
                        Text(verbatim: "\(plan.goal.intent.title) “\(plan.goal.label)”").font(.headline)
                        Text(plan.goal.intent == .find
                             ? "Stop when found. Leave the destination unchanged."
                             : "This control isn’t visible yet. If one matching control appears, Volaire can change it without asking again.")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
                }.background(.background, in: .rect(cornerRadius: 12))
                Label("Only approve changes you trust. They can sync or send immediately. Stop (⌘.) prevents further actions. Earlier changes stay in place.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                buttons("Run search", enabled: true) { session.approve(item) }
            case let .sequence(sequence):
                Text("Review Autopilot plan").font(.title2.bold())
                Text(item.fromPlan ? "Proposed by ChatGPT" : "Matched on this Mac").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Goal", item.goal)
                        if session.frame?.windows.contains(where: \.truncated) == true {
                            Label("Partial view. Similar controls may be missing.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        ForEach(sequence.satisfied) { target in
                            Label {
                                Text(verbatim: "Already set · \(target.name) · \(target.app)")
                            } icon: { Image(systemName: "checkmark.circle") }
                        }
                        ForEach(Array(sequence.steps.enumerated()), id: \.element.id) { index, step in
                            Divider()
                            let target = step.target
                            if item.fromPlan && item.goal.range(of: target.name, options: .caseInsensitive) == nil {
                                Text("Inferred control · check this choice").font(.caption).foregroundStyle(.orange)
                            }
                            Text(verbatim: "\(index + 1). \(target.actionLabel(step.verb)) \(target.name)").font(.headline)
                            Text(verbatim: "\(target.app) · \(target.window.isEmpty ? "Untitled" : target.window)")
                            Text(step.verb == .select ? "Radio button · Unselected → Selected" :
                                 (["0", "false"].contains(target.value) ? "Checkbox · Off → On" : "Checkbox · On → Off"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
                }.background(.background, in: .rect(cornerRadius: 12))
                Label("These changes run together and can sync or send immediately. Stop (⌘.) prevents further actions. Earlier changes won’t be undone.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                buttons(sequence.steps.count == 1 ? "Run 1 step" : "Run \(sequence.steps.count) steps", enabled: true) {
                    session.approve(item)
                }
            case let .action(step, _):
                Text("Review one action").font(.title2.bold())
                if item.fromPlan { Text("Proposed by ChatGPT").foregroundStyle(.secondary) }
                if step.target.role == "AXLink" {
                    Text("Only the link label is known. Check its destination on the page.").foregroundStyle(.orange)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if session.mayHaveRun(step) {
                            Label("This action may already have run. Check before repeating it.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        if session.frame?.windows.contains(where: \.truncated) == true {
                            Label("Partial view. Similar controls may be missing.", systemImage: "eye.trianglebadge.exclamationmark")
                                .foregroundStyle(.orange)
                        }
                        if let transfer = item.transfer {
                            sourceDetails(transfer)
                            Divider()
                        }
                        field("App", step.target.app)
                        field("Window", step.target.window.isEmpty ? "Untitled" : step.target.window)
                        field("Control", "\(step.target.name) · \(step.target.role)")
                        field("Action", step.target.actionLabel(step.verb))
                        if !step.target.value.isEmpty || step.verb == .replace {
                            field("Current value", step.target.value.isEmpty ? "(empty)" : step.target.value)
                        }
                        if step.verb == .replace { field("Replace all text with", step.text) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
                }.background(.background, in: .rect(cornerRadius: 12))
                Label("Check the actual app before continuing. This action can have immediate effects, including sending, deleting, syncing or replacing formatted text.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                buttons("Run once", enabled: true) { session.approve(item) }
            }
        }
        .padding(24).frame(width: 550, height: 525)
    }

    @ViewBuilder private func sourceDetails(_ transfer: PassageTransfer) -> some View {
        if transfer.page == nil, let title = session.frame?.windows.first?.windowTitle, !title.isEmpty {
            field("Source window", title)
        }
        field("Source excerpt · \(transfer.source)", transfer.passage.text)
        if transfer.passage.partial {
            Label("Only part of the source was readable. Check the context.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value)
        }
    }

    private func buttons(_ title: String, enabled: Bool, perform: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { session.review = nil }.keyboardShortcut(.cancelAction)
            Button(title, action: perform).buttonStyle(.borderedProminent).disabled(!enabled)
        }
    }
}
