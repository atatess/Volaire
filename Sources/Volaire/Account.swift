import SwiftUI
import VolaireCore
import VolaireTransport

struct UsageLink: View {
    var body: some View {
        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
    }
}

struct UsageReview: View {
    @Binding var usage: PlanUsage
    var service = Studio.plan

    var body: some View {
        if service == Studio.plan { plan } else {
            choice("\(service) may charge me for this request.", .allowCredits)
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Usage for this request").font(.headline)
                Spacer()
                UsageLink()
            }
            Text("ChatGPT applies your account settings, including any automatic top-ups. Volaire cannot check or change them.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            choice("I checked that Volaire cannot use credits.", .includedOnly)
            choice("I allow ChatGPT to use my credits for this request.", .allowCredits)
        }
    }

    private func choice(_ label: String, _ option: PlanUsage) -> some View {
        Toggle(label, isOn: Binding(
            get: { usage == option },
            set: { usage = $0 ? option : .pending }
        )).toggleStyle(.checkbox)
    }
}

/// A coding agent on this Mac, with the subscription it is signed in to.
struct HarnessForm: View {
    let studio: Studio
    @AppStorage("harness") private var harness = Harness.claude
    @AppStorage("harnessModel") private var model = ""
    @State private var problem: String?

    var body: some View {
        Section("Claude Code, Antigravity or opencode") {
            Text("Uses the subscription that program is signed in to on this Mac, within its limits and terms. Volaire runs the program with its own tools switched off and never reads its sign-in. While Volaire works, the company behind it receives pictures of your whole screen.")
                .foregroundStyle(.secondary)
            Picker("Program", selection: $harness) {
                ForEach(Harness.allCases, id: \.self) { Text($0.isInstalled ? $0.title : "\($0.title) · not found").tag($0) }
            }
            TextField("Model", text: $model, prompt: Text(verbatim: harness == .claude ? "sonnet" : harness == .antigravity ? "gemini-4-neon-low" : "provider/model"))
            if harness != .claude { Text("This program keeps its conversations on this Mac, with the pictures in them.").foregroundStyle(.secondary) }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Button("Connect program") {
                do {
                    problem = nil
                    studio.connect(to: try Provider(harness: harness, model: model))
                } catch { problem = error.localizedDescription }
            }
            .disabled(model.isEmpty)
        }
    }
}

/// Any service with an OpenAI-compatible API, with the user's own key.
struct ProviderForm: View {
    let studio: Studio
    @AppStorage("providerAddress") private var address = ""
    @AppStorage("providerModel") private var model = ""
    @AppStorage("providerEffort") private var effort = ""
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        Section("Another provider") {
            Text("Works with any service that has an OpenAI-compatible Chat Completions API, such as OpenRouter, Anthropic, Gemini, Ollama, LM Studio or vLLM. The model has to understand pictures and call tools. While Volaire works, this provider receives pictures of your whole screen.")
                .foregroundStyle(.secondary)
            TextField("API address", text: $address, prompt: Text(verbatim: "https://openrouter.ai/api/v1"))
            TextField("Model", text: $model)
            SecureField("API key", text: $key, prompt: Text("Empty if the server needs none"))
            TextField("Reasoning effort", text: $effort, prompt: Text("Optional, such as low"))
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Button("Connect provider") {
                do {
                    let provider = try Provider(base: address, model: model, effort: effort), secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard Provider.isKey(secret) else { throw Provider.Problem.key }
                    problem = nil
                    studio.connect(to: provider, key: secret)
                } catch { problem = error.localizedDescription }
            }
            .disabled(address.isEmpty || model.isEmpty)
            Text("The key is kept in this Mac’s Keychain. Connecting signs Volaire out of ChatGPT.").foregroundStyle(.secondary)
        }
    }
}

struct Account: View {
    @Bindable var studio: Studio
    @State private var confirmForget = false
    @State private var showWelcome = false
    @AppStorage("didExplainPlanUsage") private var didExplainPlanUsage = false

    var body: some View {
        Form {
            Section(studio.usesPlan ? "ChatGPT subscription" : "Model provider") {
                if studio.signedIn {
                    LabeledContent(studio.usesPlan ? "ChatGPT plan" : studio.service, value: studio.probeTime == nil ? "Connected · untested" : "Connected · test passed")
                    Picker("Model for Apps and Studio", selection: $studio.model) {
                        ForEach(studio.models) { option in Text(verbatim: option.name).tag(option.id) }
                    }
                    if studio.staysConnected {
                        LabeledContent("Sign-in", value: "Renews by itself")
                    } else if let expires = studio.sessionExpiry {
                        LabeledContent("Session ends", value: expires.formatted(date: .abbreviated, time: .shortened))
                    }
                    HStack {
                        Button("Test connection", action: studio.reviewConnectionTest)
                        if let elapsed = studio.probeTime {
                            Label("Apps test passed · \(elapsed.formatted(.units(allowed: [.milliseconds])))",
                                  systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Spacer()
                        Button("Open Apps") { studio.page = .apps }
                    }
                    Text("The test asks the selected model to fill a fictional field. It uses one request after your review and cannot operate any app.")
                        .foregroundStyle(.secondary)
                    Button(studio.usesPlan ? "Sign out" : "Disconnect and delete key", action: studio.disconnect)
                } else if studio.catalogPending {
                    Text("Sign-in succeeded. The model list could not load. Try again, or sign out.")
                    HStack {
                        Button("Retry models", action: studio.signIn).buttonStyle(.borderedProminent)
                        Button("Sign out", action: studio.disconnect)
                    }
                } else {
                    Text("Connect your ChatGPT plan so Volaire can work in every app from its panel. Apps and Studio can use it too, one reviewed request at a time.")
                    Button("Continue with ChatGPT") { studio.connect(to: nil) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    if studio.resuming {
                        Label("Reconnecting to your last sign-in…", systemImage: "arrow.clockwise").foregroundStyle(.secondary)
                    }
                    if studio.active == "Connecting…" {
                        Label("Complete sign-in and allow plan use in your browser. Then return here while Volaire checks your models.", systemImage: "safari")
                    } else {
                        Text("Select your account and allow Volaire to use your ChatGPT plan. Volaire stays signed in until you sign out. The sign-in is kept in this Mac’s Keychain.")
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Forget registration…") { confirmForget = true }
                    .confirmationDialog("Forget the saved ChatGPT registration?", isPresented: $confirmForget) {
                        Button("Forget registration", role: .destructive, action: studio.forgetRegistration)
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Use this to switch accounts. Signing in again creates a new registration with separate usage settings. To revoke access, disconnect Volaire in ChatGPT.")
                    }
            }
            if !studio.signedIn {
                HarnessForm(studio: studio)
                ProviderForm(studio: studio)
            }
            Section(studio.usesPlan ? "Plan usage and credits" : "Usage and cost") {
                if studio.usesPlan {
                Text("A request in the panel uses your plan for as long as it runs, up to 150 replies or 30 minutes before Volaire asks to go on. In Apps and Studio you review each request before sending. You can allow credit use, or confirm you’ve disabled it in ChatGPT. Volaire cannot see your balance, change your limits or buy credits. Check automatic top-ups in ChatGPT. ChatGPT needs no API key.")
                UsageLink()
                } else {
                    Text("\(studio.service) bills you under its own terms. A request in the panel runs for up to 150 replies or 30 minutes before Volaire asks to go on, and every reply sends the conversation and pictures again. Volaire cannot see or limit the cost, so set a limit with the provider.")
                }
            }
            Section("What leaves this Mac") {
                Text("While a request from the panel runs, \(studio.service) receives pictures of everything on all your displays, the names of the front app and window, and your words. That includes messages, documents and anything else in view. Volaire leaves out its own windows. Volaire does not save the pictures. While the microphone is on, this Mac listens for what is meant for Volaire. Words that may be go to \(studio.service) as text, and when they sound like a request, work starts at once and is taken back if they were not. In a call or while other sound is on, it first waits for the answer. The sound itself never leaves this Mac.")
                Text("In Apps and Studio you review the exact text before every model request. Apps includes your goal, evidence, reviewed control labels, switch states and any completed steps you select. Row labels can contain text from the app. Studio includes your instruction, source text and slide fields. Those two never send pictures. Volaire does not record audio.")
                Text("Offline mode drafts from your source on this Mac, runs fixed samples and makes direct field edits. Read visible text, Get selection and Inspector read only the apps you choose. Transfer can copy a passage into another app after your review. Send to writes to a new Keynote or TextEdit document only after you review the changes.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: studio.signedIn) { _, connected in
            if connected && studio.usesPlan && !didExplainPlanUsage { showWelcome = true }
        }
        .alert("ChatGPT plan connected", isPresented: $showWelcome) {
            Button("Continue") { didExplainPlanUsage = true }
        } message: {
            Text("A request in the panel sends ChatGPT pictures of your whole screen until it is finished. While the microphone is on, words that may be for Volaire are sent as text to find out, and with a picture if they sound like a request. Requests use your ChatGPT plan, so check its limits and credits in Manage usage.")
        }
        .disabled(studio.locked)
        .frame(maxWidth: 680, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
    }
}

struct Consent: View {
    let studio: Studio
    let item: Approval
    @State private var usage = PlanUsage.pending

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            switch item.content {
            case let .probe(probe, model):
                Text("Test your connection").font(.title2.bold())
                Text("Using \(studio.usesPlan ? "ChatGPT plan" : studio.service) · \(model)").foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: probe.prompt.text).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(.background, in: .rect(cornerRadius: 9))
                Text("This sends one fictional request to \(studio.usesPlan ? "OpenAI" : studio.service). No windows, documents or audio are read. No action can run.")
                UsageReview(usage: $usage, service: studio.service)
                buttons("Send test once", enabled: usage.confirmed)
            case let .send(request, _, model):
                Text("Review one request").font(.title2.bold())
                Text("Using \(studio.usesPlan ? "ChatGPT plan" : studio.service) · \(model)").foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: request).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(.background, in: .rect(cornerRadius: 9))
                Text("This sends the text above to \(studio.usesPlan ? "OpenAI" : studio.service). Remove private details before sending. You’ll see proposed changes before anything is edited.")
                UsageReview(usage: $usage, service: studio.service)
                buttons("Send once", enabled: usage.confirmed)
            case .apply(let plan, _):
                Text("Review changes").font(.title2.bold())
                Text("\(studio.targetName) · \(plan.edits.count) proposed edits").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(plan.edits) { edit in
                            Text(edit.id.capitalized).font(.headline)
                            Text(plan.before.value(edit.id)).foregroundStyle(.secondary).strikethrough()
                            Text(verbatim: edit.value)
                            Divider()
                        }
                    }.textSelection(.enabled)
                }
                Text("Check the numbers and source. To keep a field, cancel and pin it before drafting again.")
                buttons("Apply changes", enabled: true)
            case .output(let preview):
                output(preview.proposal, to: preview.destination, skipping: preview.protected)
            }
        }.padding(24).frame(width: 570, height: 550)
    }

    @ViewBuilder
    private func output(_ plan: Proposal, to destination: Destination, skipping: [String]) -> some View {
        let count = plan.edits.count
        Text("Review before writing").font(.title2.bold())
        Text("Connected \(destination.label) document · \(count) \(count == 1 ? "field" : "fields") to write")
            .foregroundStyle(.secondary)
        if let url = plan.before.fileURL {
            VStack(alignment: .leading, spacing: 3) {
                Label("You’re editing a file. Changes may sync automatically.", systemImage: "doc.badge.clock")
                Text(verbatim: url.path).font(.caption).textSelection(.enabled)
                    .lineLimit(3).truncationMode(.middle)
            }
        } else {
            Text("This untitled document may autosave and sync to iCloud, depending on your settings.")
                .fixedSize(horizontal: false, vertical: true)
        }
        if !skipping.isEmpty {
            Label("Keeping your changes to \(skipping.joined(separator: ", "))", systemImage: "pin.fill")
                .fixedSize(horizontal: false, vertical: true)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if plan.edits.isEmpty {
                    Text("There’s nothing to write.").foregroundStyle(.secondary)
                }
                ForEach(plan.before.controls) { field in
                    Text(field.label).font(.headline)
                    if let edit = plan.edits.first(where: { $0.id == field.id }) {
                        Text("Now").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: field.value.isEmpty ? "(empty)" : field.value).foregroundStyle(.secondary)
                        Text("After").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: edit.value)
                    } else {
                        Text("Keeping").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: field.value)
                    }
                    Divider()
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(destination == .keynote
             ? "This replaces the text shown above on the connected slide and may move its body text box. Keynote must stay in front while text is typed, so leave the keyboard and mouse alone until it finishes."
             : "This replaces all text in the connected document. Don’t switch to TextEdit until it finishes.")
            .fixedSize(horizontal: false, vertical: true)
        Text("Replacing text may remove custom formatting. Check the facts and numbers before using it.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        buttons("Write to \(destination.label)", enabled: !plan.edits.isEmpty)
    }

    private func buttons(_ title: String, enabled: Bool) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { studio.approval = nil }.keyboardShortcut(.cancelAction)
            Button(title) { studio.approve(item, usage: usage) }
                .buttonStyle(.borderedProminent).disabled(!enabled)
        }
    }
}
