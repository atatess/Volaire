import SwiftUI
import VolaireCore

struct UsageLink: View {
    var body: some View {
        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
    }
}

struct UsageReview: View {
    @Binding var usage: PlanUsage

    var body: some View {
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

struct Account: View {
    @Bindable var studio: Studio
    @State private var confirmForget = false
    @State private var showWelcome = false
    @AppStorage("didExplainPlanUsage") private var didExplainPlanUsage = false

    var body: some View {
        Form {
            Section("ChatGPT subscription") {
                if studio.signedIn {
                    LabeledContent("ChatGPT plan", value: studio.probeTime == nil ? "Connected · untested" : "Connected · test passed")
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
                    Text("The test asks the selected model to fill a fictional field. It uses one plan request after your review and cannot operate any app.")
                        .foregroundStyle(.secondary)
                    Button("Sign out", action: studio.disconnect)
                } else if studio.catalogPending {
                    Text("Sign-in succeeded. The model list could not load. Try again, or sign out.")
                    HStack {
                        Button("Retry models", action: studio.signIn).buttonStyle(.borderedProminent)
                        Button("Sign out", action: studio.disconnect)
                    }
                } else {
                    Text("Connect your ChatGPT plan so Volaire can work in every app from its panel. Apps and Studio can use it too, one reviewed request at a time.")
                    Button("Continue with ChatGPT", action: studio.signIn)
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
            Section("Plan usage and credits") {
                Text("A request in the panel uses your plan for as long as it runs, up to 150 replies or 30 minutes before Volaire asks to go on. In Apps and Studio you review each request before sending. You can allow credit use, or confirm you’ve disabled it in ChatGPT. Volaire cannot see your balance, change your limits or buy credits. Check automatic top-ups in ChatGPT. No API key is used.")
                UsageLink()
            }
            Section("What leaves this Mac") {
                Text("While a request from the panel runs, ChatGPT receives pictures of everything on all your displays, the names of the front app and window, and your words. That includes messages, documents and anything else in view. Volaire leaves out its own windows. Volaire does not save the pictures. While the microphone is on, this Mac listens for what is meant for Volaire. Words that may be go to ChatGPT as text, and when they sound like a request, work starts at once and is taken back if they were not. In a call or while other sound is on, it first waits for the answer. The sound itself never leaves this Mac.")
                Text("In Apps and Studio you review the exact text before every model request. Apps includes your goal, evidence, reviewed control labels, switch states and any completed steps you select. Row labels can contain text from the app. Studio includes your instruction, source text and slide fields. Those two never send pictures. Volaire does not record audio.")
                Text("Offline mode drafts from your source on this Mac, runs fixed samples and makes direct field edits. Read visible text, Get selection and Inspector read only the apps you choose. Transfer can copy a passage into another app after your review. Send to writes to a new Keynote or TextEdit document only after you review the changes.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: studio.signedIn) { _, connected in
            if connected && !didExplainPlanUsage { showWelcome = true }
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
                Text("Test your ChatGPT connection").font(.title2.bold())
                Text("Using ChatGPT plan · \(model)").foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: probe.prompt.text).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(.background, in: .rect(cornerRadius: 9))
                Text("This sends one fictional request to OpenAI. No windows, documents or audio are read. No action can run.")
                UsageReview(usage: $usage)
                buttons("Send test once", enabled: usage.confirmed)
            case let .send(request, _, model):
                Text("Review one request").font(.title2.bold())
                Text("Using ChatGPT plan · \(model)").foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: request).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(.background, in: .rect(cornerRadius: 9))
                Text("This sends the text above to OpenAI. Remove private details before sending. You’ll see proposed changes before anything is edited.")
                UsageReview(usage: $usage)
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
