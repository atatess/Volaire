import SwiftUI
import VolaireAX

/// The local panel: one goal, its progress and its answer, without ChatGPT.
struct DesktopPanel: View {
    @Bindable var desktop: Desktop
    @FocusState private var editing: Bool

    private var session: DesktopSession { desktop.session }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ConnectRow(studio: desktop.studio)
            Divider()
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
            if hasActivity {
                Divider()
                activity
            }
            Divider()
            footer
        }
        .frame(width: QuickPanel.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { editing = true }
        .onChange(of: desktop.summons) { editing = true }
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

    private var settling: Bool { desktop.workspaceSettling && desktop.studio.active != "Connecting…" }
    private var needsAccess: Bool { !desktop.trusted }
    private var hasActivity: Bool {
        session.running || !session.status.isEmpty || !session.result.isEmpty || session.error != nil
            || needsAccess || settling || !desktop.keys.failures.isEmpty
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
                    message("Volaire may not read and use other apps yet. Turn it on in System Settings under “\(Lists.here.hands)”.", icon: "hand.raised")
                    AccessHelp().padding(.leading, 24)
                }
            }
            if settling {
                progress("Finishing the last workspace action…")
            } else if session.running {
                VStack(alignment: .leading, spacing: 3) {
                    progress(session.status.isEmpty ? "Working…" : session.status)
                    if let activity = session.screenActivity {
                        Label("Viewing \(activity.app) on this Mac", systemImage: "viewfinder")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
                    }
                }
            } else if !session.status.isEmpty {
                Text(verbatim: session.status).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = session.error { message(error, icon: "exclamationmark.triangle") }
            if !session.result.isEmpty { answer }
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

/// Takes the height of its content up to `limit`, then scrolls.
struct FittedScroll<Content: View>: View {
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
