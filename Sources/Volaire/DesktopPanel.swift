import SwiftUI
import VolaireAX

/// One goal, its progress and its answer.
struct DesktopPanel: View {
    @Bindable var desktop: Desktop
    var resized: (CGFloat) -> Void = { _ in }
    @FocusState private var editing: Bool

    private var session: DesktopSession { desktop.session }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            request
            if !desktop.screenAllowed && desktop.trusted {
                HStack(spacing: 12) {
                    Label("Screen Recording lets Volaire read visual labels on this Mac during a task.",
                          systemImage: "macwindow")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(desktop.requestedScreen ? "Open Screen Recording Settings" : "Enable Screen Recording",
                           action: desktop.enableScreen)
                        .disabled(session.running)
                }
                .font(.callout).padding(.horizontal, 18).padding(.bottom, 12)
            }
            if desktop.studio.signedIn { hosted }
            if hasActivity {
                Divider()
                activity
            }
            Divider()
            footer
        }
        .frame(width: QuickPanel.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { area in
            Color.clear
                .onAppear { resized(area.size.height) }
                .onChange(of: area.size.height) { _, height in resized(height) }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
        .tint(.indigo)
        .onAppear { editing = true }
        .onChange(of: desktop.summons) { editing = true }
        .onChange(of: desktop.studio.signedIn) { desktop.allowsHosted = false }
        .onChange(of: session.error) { _, message in announce(message ?? "") }
        .onChange(of: session.result) { _, text in announce(text) }
    }

    private func announce(_ text: String) {
        if !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
    }

    private var request: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 30, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                TextField("Goal", text: $desktop.goal, prompt: Text("What do you need?"), axis: .vertical)
                    .textFieldStyle(.plain).labelsHidden()
                    .font(.title2).lineLimit(1...4)
                    .focused($editing)
                    .onSubmit { desktop.submit() }
                if let app = desktop.recent.choice {
                    Text(verbatim: "Default source: \(app.name)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if session.running {
                Button("Stop", systemImage: "stop.fill") { desktop.stop() }
                    .help(desktop.keys.name(.stop).map { "Stop from any app with \($0)" } ?? "Stop")
            }
            Button(session.running ? "Replace" : "Start") { desktop.submit() }
                .buttonStyle(.borderedProminent)
                .disabled(!desktop.canSubmit)
                .help(session.running ? "Stop this request and start the edited one" : "Start this request")
        }
        .controlSize(.large)
        .padding(.horizontal, 18).padding(.vertical, 16)
    }

    private var hosted: some View {
        Toggle(isOn: $desktop.allowsHosted) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.running ? "Let ChatGPT help choose links for the next request"
                     : "Let ChatGPT help choose links for this request")
                Text("Shares your search topic and eligible link labels from source pages. Up to 3 requests may use credits.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox).font(.callout)
        .padding(.leading, 60).padding(.trailing, 18).padding(.bottom, 14)
    }

    private var needsAccess: Bool { !desktop.trusted }
    private var hasActivity: Bool {
        session.running || !session.status.isEmpty || !session.result.isEmpty || session.error != nil
            || needsAccess || desktop.workspaceSettling || !desktop.keys.failures.isEmpty
            || desktop.keys.fallback(.stop) != nil || desktop.keys.fallback(.summon) != nil
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = desktop.keys.problem(.stop) { conflict(problem, blocking: true) }
            if let problem = desktop.keys.problem(.summon) { conflict(problem, blocking: false) }
            if let notice = desktop.keys.fallback(.summon) { message(notice, icon: "keyboard") }
            if let notice = desktop.keys.fallback(.stop) { message(notice, icon: "keyboard") }
            if needsAccess {
                VStack(alignment: .leading, spacing: 6) {
                    message("Volaire needs Accessibility access to read and use other apps.", icon: "hand.raised")
                    AccessHelp().padding(.leading, 24)
                }
            }
            if desktop.workspaceSettling {
                progress("Finishing the last workspace action…")
            } else if session.running {
                VStack(alignment: .leading, spacing: 3) {
                    progress(session.status.isEmpty ? "Working…" : session.status)
                    if let activity = session.screenActivity {
                        Label("Viewing \(activity.app) on this Mac", systemImage: "viewfinder")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
                    }
                    if desktop.usedHosted {
                        Text("ChatGPT may help choose links for this request")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
                    }
                }
            } else if !session.status.isEmpty {
                Text(verbatim: session.status).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = session.error { message(error, icon: "exclamationmark.triangle") }
            if !session.result.isEmpty { answer }
            // Leaving the hierarchy closes it, so a new request never reopens it.
            if !session.shared.isEmpty { ChatGPTActivity(attempts: session.shared) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).frame(width: 16)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange).frame(width: 16).accessibilityHidden(true)
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func conflict(_ text: String, blocking: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            message(text, icon: blocking ? "exclamationmark.octagon" : "keyboard")
            Spacer(minLength: 12)
            Button("Try again") { desktop.registerKeys() }.controlSize(.small)
        }
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 8) {
            FittedScroll(limit: 260) {
                Text(verbatim: session.result).font(.body).textSelection(.enabled)
            }
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.result, forType: .string)
            }
            .buttonStyle(.borderless).controlSize(.small)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(session.running ? "↩ Replace" : "↩ Start")
            Text(session.running ? "esc Stop" : "esc Hide")
            if let label = desktop.keys.label(.stop), let name = desktop.keys.name(.stop) {
                HStack(spacing: 5) {
                    Text(verbatim: label)
                        .font(.callout.weight(.semibold)).foregroundStyle(.primary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: .rect(cornerRadius: 5))
                    Text("Stop from any app")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Stop from any app with \(name)")
            }
            Spacer()
            Button("Workspace", systemImage: "macwindow") { desktop.openWorkspace() }
                .buttonStyle(.borderless)
                .help("Open Apps, Studio, Inspector and Account. This stops the current request.")
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 9)
    }
}

/// What Volaire tried to share for this request, shown only when clicked.
/// Each attempt is the topic followed by the link labels.
private struct ChatGPTActivity: View {
    let attempts: [[String]]
    @State private var shown = false

    var body: some View {
        Button("ChatGPT activity", systemImage: "list.bullet.rectangle") { shown.toggle() }
            .buttonStyle(.borderless).controlSize(.small)
            .popover(isPresented: $shown, arrowEdge: .bottom) { details }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Attempted ChatGPT inputs").font(.headline)
            Text("Instructions and a random request ticket are added to these. A failed attempt may not have been sent. This list is kept in memory only.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FittedScroll(limit: 300) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(attempts.enumerated()), id: \.offset) { number, inputs in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Attempt \(number + 1)").fontWeight(.semibold)
                            Text(verbatim: "Topic: \(inputs.first ?? "")")
                            ForEach(Array(inputs.dropFirst().enumerated()), id: \.offset) { index, label in
                                Text(verbatim: "\(index + 1). \(label)")
                            }
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
        .font(.callout)
        .padding(14)
        .frame(width: 380)
    }
}

/// Takes the height of its content up to `limit`, then scrolls.
private struct FittedScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { area in
                    Color.clear
                        .onAppear { height = area.size.height }
                        .onChange(of: area.size.height) { _, value in height = value }
                })
        }
        .frame(height: min(max(height, 18), limit))
    }
}
