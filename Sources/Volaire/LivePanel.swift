import SwiftUI
import VolaireAX
import VolaireLive
import VolaireVoice

/// One field to write in. While Volaire works it shrinks to a strip with the current step and Stop.
struct LivePanel: View {
    @Bindable var desktop: Desktop
    @FocusState private var editing: Bool

    private var live: LiveSession { desktop.live }
    private var voice: Voice { desktop.voice }
    private var compact: Bool { live.running && !desktop.writing }
    static let compactWidth: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .confirming(let question, let id, _) = live.phase { confirm(question, id) }
            else if compact { strip } else { compose }
        }
        .frame(width: compact ? Self.compactWidth : QuickPanel.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { editing = true }
        .onChange(of: desktop.summons) { editing = true }
        .onChange(of: desktop.goal) { desktop.typed() }
        .onChange(of: live.message) { _, text in announce(text) }
        .onChange(of: live.phase) { _, phase in
            if case .confirming(let question, _, _) = phase { announce(question) }
        }
    }

    private func announce(_ text: String) {
        if !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
    }

    // MARK: Working

    private var strip: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: live.status.isEmpty ? "Working…" : live.status).lineLimit(1).truncationMode(.middle)
                if !voice.words.isEmpty {
                    Text(verbatim: "“\(voice.words)”").font(.caption).foregroundStyle(.secondary).lineLimit(3).truncationMode(.head)
                } else if !live.message.isEmpty {
                    Text(verbatim: live.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { desktop.summon() }
            if voice.isOpen { microphone }
            stop
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .help(tip)
    }

    private var stop: some View {
        Button { desktop.stop() } label: {
            HStack(spacing: 6) {
                Image(systemName: "stop.fill")
                Text(verbatim: desktop.keys.label(.stop) ?? "Stop")
            }
        }
        .accessibilityLabel("Stop")
        .help(desktop.keys.name(.stop).map { "Stop from any app with \($0), or press Escape twice" } ?? "Stop")
    }

    private var tip: String {
        "\(live.request)\n\(desktop.keys.name(.summon).map { "\($0) to add or change something" } ?? "")"
    }

    private func confirm(_ question: String, _ id: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: question).font(.headline).fixedSize(horizontal: false, vertical: true)
            if !live.hint.isEmpty { Text(verbatim: live.hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 10) {
                if voice.isOpen { microphone }
                Spacer()
                Button("Don’t") { desktop.decide(false, id: id) }
                Button { desktop.decide(true, id: id) } label: {
                    HStack(spacing: 6) {
                        Text("Go ahead")
                        if let label = desktop.keys.label(.allow) { Text(verbatim: label).opacity(0.75) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .help(desktop.keys.name(.allow).map { "Allow this one step with \($0)" } ?? "Allow this one step")
            }
        }
        .padding(16)
    }

    // MARK: Writing

    private var compose: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 30, height: 30).accessibilityHidden(true)
                TextField("Request", text: $desktop.goal, prompt: Text(verbatim: voice.words.isEmpty ? prompt : voice.words), axis: .vertical)
                    .textFieldStyle(.plain).labelsHidden()
                    .font(.title2).lineLimit(1...6)
                    .focused($editing)
                    .onSubmit { desktop.submit() }
                if Voice.isPossible { microphone }
                if live.running { stop }
            }
            .controlSize(.large)
            .padding(.horizontal, 18).padding(.vertical, 16)
            if hasNews {
                Divider()
                news
            }
            Divider()
            footer
        }
    }

    private var prompt: String {
        if voice.state == .on, voice.hearsCall { return "In a call, say “Volaire” first or press \(desktop.keys.name(.summon) ?? "the shortcut")" }
        if live.running { return "Add or change something" }
        if live.phase == .asking { return voice.state == .on ? "Say or type your answer" : "Answer" }
        return voice.state == .on ? "Say or type what Volaire should do" : "What should Volaire do?"
    }

    private var microphone: some View {
        Button { voice.toggle() } label: {
            Image(systemName: voice.isOpen ? "mic.fill" : "mic")
                .foregroundStyle(voice.state == .on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .symbolEffect(.pulse, isActive: !voice.words.isEmpty)
                .frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voice.isOpen ? "Stop listening" : "Listen")
        .help(voice.isOpen ? "Volaire is listening. Speech is recognised on this Mac. Click to switch the microphone off"
              : "Speak instead of typing. Speech is recognised on this Mac, and the microphone is on only while this panel listens")
    }

    private var voiceNeed: (text: String, button: String, act: () -> Void)? {
        switch voice.state {
        case .loading(let name): ("Loading speech recognition for \(name) from Apple…", "", {})
        case .failed(.denied): (VoiceIssue.denied.localizedDescription, "Open Settings", {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        })
        case .failed(.missing(let name)): ("\(VoiceIssue.missing(name).localizedDescription) It is a download from Apple.", "Load", { if let language = voice.language { voice.choose(language) } })
        case .failed(let issue): (issue.localizedDescription, "", {})
        case .off, .opening, .on: nil
        }
    }

    private var missing: Bool { !desktop.trusted || !desktop.screenAllowed || !desktop.keys.ready(.stop) }
    /// The message of a failed request says the same already.
    private var issue: String? { studio.signInIssue.flatMap { $0 == live.message ? nil : $0 } }
    private var studio: Studio { desktop.studio }
    private var hasNews: Bool { missing || voiceNeed != nil || studio.signInIssue != nil || !live.message.isEmpty || live.notice != nil && live.phase != .idle }

    private var news: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = desktop.keys.problem(.stop) {
                need(problem, "Try again") { desktop.registerKeys() }
            }
            if !desktop.trusted {
                need("Allow Accessibility so Volaire can click and type.", "Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
            if !desktop.screenAllowed {
                need("Allow Screen Recording so Volaire can see the screen. Reopen Volaire afterwards.",
                     desktop.requestedScreen ? "Open Settings" : "Allow", desktop.enableScreen)
            }
            if !studio.signedIn, studio.signInIssue != nil {
                need(issue ?? "ChatGPT is not connected.", "Connect") { studio.signIn() }
            } else if let issue {
                need(issue, "OK") { studio.dismissSignInIssue() }
            }
            if let voiceNeed {
                need(voiceNeed.text, voiceNeed.button, voiceNeed.act)
            }
            if !live.message.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon.name).foregroundStyle(icon.color).frame(width: 16).accessibilityHidden(true)
                    FittedScroll(limit: 260) { Text(verbatim: live.message).font(.body).textSelection(.enabled) }
                    if live.phase == .finished {
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(live.message, forType: .string)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy")
                    }
                }
            }
            if let notice = live.notice, live.phase != .idle {
                Text(verbatim: notice).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var icon: (name: String, color: Color) {
        switch live.phase {
        case .finished: ("checkmark.circle.fill", .green)
        case .asking: ("questionmark.circle.fill", .indigo)
        case .failed: ("exclamationmark.triangle.fill", .orange)
        case .stopped: ("stop.circle", .secondary)
        case .idle, .working, .confirming: ("text.bubble", .secondary)
        }
    }

    private func need(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "hand.raised").foregroundStyle(.orange).frame(width: 16).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if !button.isEmpty { Button(button, action: action).controlSize(.small) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if live.meter.requests > 0 {
                Text(verbatim: Self.usage(live.meter, time: live.time))
            } else {
                Text("ChatGPT sees your whole screen while Volaire works")
            }
            Spacer()
            if desktop.writing { Text(live.running ? "esc Stop" : "esc Hide") }
            else if let label = desktop.keys.label(.summon) { Text(verbatim: "\(label) to write") }
            Menu("More", systemImage: "ellipsis") {
                Button("Workspace") { desktop.openWorkspace() }
                if Voice.isPossible { Toggle("Keep listening", isOn: Binding { voice.staysOn } set: { voice.stayOn($0) }) }
                if voice.languages.count > 1 {
                    Menu("Voice languages") {
                        ForEach(voice.languages, id: \.locale.identifier) { language in
                            Toggle(isOn: Binding { language.used } set: { _ in voice.choose(language.locale) }) {
                                Text(verbatim: Voice.name(language.locale) + (language.ready ? "" : " (download)"))
                            }
                        }
                    }
                }
                Link("ChatGPT usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                Button("Sign out of ChatGPT", action: desktop.studio.signOut)
            }
            .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    /// "3.4 s · 4 steps · 105K tokens". The time is there once the request has ended.
    static func usage(_ meter: PilotMeter, time: TimeInterval?) -> String {
        let tokens = (meter.input + meter.output).formatted(.number.notation(.compactName))
        let work = "\(meter.actions) \(meter.actions == 1 ? "step" : "steps") · \(tokens) tokens"
        guard let time else { return work }
        let seconds = Int(time.rounded())
        let taken = time < 9.95 ? time.formatted(.number.precision(.fractionLength(1))) + " s"
            : seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        return "\(taken) · \(work)"
    }
}

/// The one thing that makes Volaire work everywhere, shown until it is done.
struct ConnectRow: View {
    let studio: Studio

    private var waiting: Bool { studio.active == "Connecting…" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(waiting ? "Finish signing in in your browser" : "Connect ChatGPT to work in every app").font(.headline)
                    Text("Volaire uses your ChatGPT plan. While it works, ChatGPT sees your whole screen.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if waiting {
                    Button("Cancel", action: studio.stop)
                } else {
                    Button("Connect", action: studio.signIn).buttonStyle(.borderedProminent)
                        .disabled(studio.locked)
                }
            }
            if let error = studio.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}
