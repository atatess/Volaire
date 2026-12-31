import SwiftUI
import VolaireAX
import VolaireLive
import VolaireVoice

/// The pill: a field to write in, or one short line about what Volaire does while the user is elsewhere.
/// Answers and questions are in the bubble.
struct LivePanel: View {
    @Bindable var desktop: Desktop
    @FocusState private var editing: Bool

    private var live: LiveSession { desktop.live }
    private var voice: Voice { desktop.voice }
    private var studio: Studio { desktop.studio }
    static let width: CGFloat = 440
    /// Fits into the menu bar.
    static let lineHeight: CGFloat = 24

    var body: some View {
        Group { if desktop.isLine { line } else { compose } }
            .onChange(of: desktop.summons) { editing = true }
            .onChange(of: desktop.goal) { desktop.typed() }
    }

    // MARK: One line

    private var line: some View {
        HStack(spacing: 7) {
            Arrow().frame(width: 11, height: 11).opacity(desktop.pointerIsAway ? 0.3 : 1)
            if !onlyListens { Text(verbatim: state).lineLimit(1).truncationMode(voice.words.isEmpty ? .middle : .head).frame(maxWidth: 300)
                .contentTransition(.opacity) }
            if voice.isOpen { microphone }
            if live.running {
                Button("Stop", systemImage: "stop.fill") { desktop.stop() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9)).frame(width: 16, height: 16).contentShape(.rect)
                    .help(desktop.keys.name(.stop).map { "Stop from any app with \($0), or press Escape twice" } ?? "Stop")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, 9).padding(.trailing, voice.isOpen || live.running ? 6 : 11)
        .frame(height: Self.lineHeight)
        .fixedSize()
        .glass(in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { desktop.summon() }
        .help(tip)
    }

    /// It can do so all day. The microphone says it all, and leaves the menu bar to others.
    private var onlyListens: Bool {
        guard voice.isOpen, voice.words.isEmpty, !voice.hearsCall, !desktop.justStopped else { return false }
        return switch live.phase {
        case .idle, .finished, .stopped, .failed: true
        case .working, .asking, .confirming: false
        }
    }

    private var state: String {
        if !voice.words.isEmpty { return voice.words }
        switch live.phase {
        case .working: return live.status.isEmpty ? "Working…" : live.status
        case .confirming, .asking: return "Waiting for your answer"
        case .stopped where desktop.justStopped: return live.meter.actions > 0 ? "Stopped. The last step may still take effect" : "Stopped"
        case _ where voice.state == .on && voice.hearsCall: return "In a call, say “Volaire” first"
        case _ where voice.isOpen: return "Listening…"
        case .stopped: return "Stopped"
        case .failed: return "That did not work"
        case .finished: return "Done"
        case .idle: return "Volaire"
        }
    }

    private var tip: String {
        let add = desktop.keys.name(.summon).map { live.running ? "\($0) to add or change something" : "\($0) to write" } ?? ""
        return live.running ? "\(live.request)\n\(add)" : add
    }

    // MARK: Writing

    private var compose: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Arrow().frame(width: 17, height: 17).accessibilityHidden(true)
                TextField("Request", text: $desktop.goal, prompt: Text(verbatim: voice.words.isEmpty ? prompt : voice.words), axis: .vertical)
                    .textFieldStyle(.plain).labelsHidden()
                    .font(.system(size: 16)).lineLimit(1...6)
                    .focused($editing)
                    .onSubmit { desktop.submit() }
                    .onAppear { editing = true }
                if Voice.isPossible { microphone }
                if live.running {
                    Button("Stop", systemImage: "stop.fill") { desktop.stop() }.labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 18, height: 18).contentShape(.rect)
                        .help(desktop.keys.name(.stop).map { "Stop from any app with \($0), or press Escape" } ?? "Stop")
                }
                menu
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            if desktop.needsSomething {
                Divider().padding(.horizontal, 14)
                needs
            } else if live.phase == .idle || live.notice != nil {
                Text(verbatim: live.notice ?? "ChatGPT sees your whole screen while Volaire works").font(.system(size: 11)).foregroundStyle(Look.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 41).padding(.trailing, 14).padding(.bottom, 9).padding(.top, -5)
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .glass(in: .rect(cornerRadius: 21, style: .continuous))
    }

    private var prompt: String {
        if voice.state == .on, voice.hearsCall { return "In a call, say “Volaire” first or press \(desktop.keys.name(.summon) ?? "the shortcut")" }
        if live.running { return "Add or change something" }
        if live.phase == .asking { return voice.state == .on ? "Say or type your answer" : "Answer" }
        return voice.state == .on ? "Ask, or say what to do" : "Ask, or write what to do"
    }

    /// The ring grows with the sound, so everyone can see that the microphone works.
    private var microphone: some View {
        Button { desktop.toggleVoice() } label: {
            Image(systemName: voice.isOpen ? "mic.fill" : "mic")
                .font(.system(size: desktop.isLine ? 10 : 13))
                .foregroundStyle(voice.state == .on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: desktop.isLine ? 16 : 22, height: desktop.isLine ? 16 : 22)
                .background { Circle().fill(.tint.opacity(0.28)).scaleEffect(0.5 + 0.7 * voice.level).opacity(voice.state == .on ? 1 : 0).animation(.linear(duration: 0.1), value: voice.level) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Without ChatGPT nobody could answer.
        .disabled(!desktop.usesLive && !voice.isOpen)
        .accessibilityLabel(voice.isOpen ? "Stop listening" : "Listen")
        .help(voice.isOpen ? "Volaire is listening\(Microphone.name.map { " to \($0)" } ?? ""), and tells what is meant for it. Your voice stays on this Mac. Only words that may be for Volaire go to ChatGPT, with a picture of the screen once it starts on them. Click to switch the microphone off"
              : "Speak instead of typing. Your voice stays on this Mac, and the microphone is on only while this symbol is filled")
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Show last answer") { desktop.showLastAnswer() }.disabled(!desktop.hasLastAnswer)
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
            Divider()
            Menu("Recent requests") {
                Toggle("Keep them on this Mac for \(Int(Diary.days)) days", isOn: Binding { desktop.keepsRequests } set: { desktop.keepRequests($0) })
                Button("Show in Finder") { desktop.showRequests() }.disabled(!desktop.keepsRequests)
                Button("Delete now") { desktop.diary?.erase() }.disabled(!desktop.keepsRequests)
            }
            Menu("Volaire \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") { UpdateMenu(updater: desktop.updater) }
            Button("Workspace") { desktop.openWorkspace() }
            Link("ChatGPT usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            Button("Sign out of ChatGPT", action: studio.signOut)
        }
        .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
    }

    // MARK: What is missing

    private var voiceNeed: (text: String, button: String, act: () -> Void)? {
        switch voice.state {
        case .loading(let name): ("Loading speech recognition for \(name) from Apple…", "", {})
        case .failed(.denied): (VoiceIssue.denied.localizedDescription, "Open Settings", {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        })
        case .failed(.missing(let name)): ("\(VoiceIssue.missing(name).localizedDescription) It is a download from Apple.", "Load", { if let language = voice.language { voice.choose(language) } })
        case .failed(.microphone): (Microphone.name.map { "No sound comes from “\($0)”. It may be muted, or another microphone is the right one." } ?? "No microphone is connected.", "Sound Settings", Self.openSound)
        case .failed(let issue): (issue.localizedDescription, "", {})
        case .off, .opening, .on:
            voice.doubt.map { ("No words from “\($0)” so far. If you are speaking, another microphone may be the right one.", "Sound Settings", Self.openSound) }
        }
    }

    private static func openSound() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!) }

    private var needs: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = desktop.keys.problem(.stop) {
                need(problem, "Try again") { desktop.registerKeys() }
            }
            if !desktop.trusted {
                need("Volaire may not click and type yet. Turn it on in System Settings under “\(Lists.here.hands)”.",
                     desktop.requestedHands ? "Open Settings" : "Allow", desktop.enableHands)
            }
            if !desktop.screenAllowed {
                need("Volaire may not see the screen yet. Turn it on in System Settings under “\(Lists.here.eyes)” and reopen it.",
                     desktop.requestedScreen ? "Open Settings" : "Allow", desktop.enableScreen)
            }
            if let issue = studio.signInIssue {
                if studio.signedIn { need(issue, "OK") { studio.dismissSignInIssue() } } else { need(issue, "Connect") { studio.signIn() } }
            }
            if let voiceNeed { need(voiceNeed.text, voiceNeed.button, voiceNeed.act) }
        }
        // Whoever comes back from System Settings should not have to ask whether it has worked.
        .task {
            while !Task.isCancelled {
                if !desktop.trusted || !desktop.screenAllowed { desktop.refreshAccess() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 11)
    }

    private func need(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "hand.raised").foregroundStyle(.orange).frame(width: 17).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if !button.isEmpty { Button(button, action: action).controlSize(.small) }
        }
    }

    /// "3.4 s · 4 steps · 105K tokens". The time is there once the request has ended, and steps only if there were any.
    static func usage(_ meter: PilotMeter, time: TimeInterval?) -> String {
        let tokens = (meter.input + meter.output).formatted(.number.notation(.compactName))
        let work = (meter.actions == 0 ? "" : "\(meter.actions) \(meter.actions == 1 ? "step" : "steps") · ") + "\(tokens) tokens"
        guard let time else { return work }
        let seconds = Int(time.rounded())
        let taken = time < 9.95 ? time.formatted(.number.precision(.fractionLength(1))) + " s"
            : seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        return "\(taken) · \(work)"
    }
}

/// Volaire's pointer, as a sign.
struct Arrow: View {
    private struct Shape: SwiftUI.Shape {
        func path(in rect: CGRect) -> Path {
            let all = Look.arrow.boundingBoxOfPath, scale = min(rect.width / all.width, rect.height / all.height)
            return Path(Look.arrow).applying(CGAffineTransform(translationX: -all.minX, y: -all.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
                .offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }

    var body: some View {
        let purple = Color(nsColor: Look.purple)
        Shape().fill(purple.opacity(0.35)).overlay { Shape().stroke(purple, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)) }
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
