import AppKit
import SwiftUI
import VolaireAX

/// Reads another app's highlighted text only when the user picks that app here.
struct SelectionMenu: View {
    let studio: Studio

    var body: some View {
        AppMenu(title: "Get selection", icon: "text.cursor", heading: "Read highlighted text from",
                choose: studio.importSelection)
            .help("Highlight text in another app, then choose that app. Nothing is read until you do.")
    }
}

/// Reads the text showing in another app's window, with nothing highlighted first.
struct VisibleTextMenu: View {
    @Bindable var studio: Studio

    var body: some View {
        AppMenu(title: "Read visible text", icon: "text.viewfinder", heading: "Read the open window of",
                choose: studio.readVisibleText)
            .help("Choose an app or browser. To focus on a topic, describe it in your request first.")
            .sheet(item: $studio.pageSelection) { selection in
                VStack(alignment: .leading, spacing: 14) {
                    Text("Which page should Volaire read?").font(.title2.bold())
                    Text("Choose one page from the last window read. The surrounding workspace stays out of the excerpt.")
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(selection.report.readingPages) { page in
                                Button { studio.choosePage(page, in: selection) } label: {
                                    Text(verbatim: page.title).multilineTextAlignment(.leading)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("Cancel") { studio.pageSelection = nil }.keyboardShortcut(.cancelAction)
                }
                .buttonStyle(.automatic).padding(22).frame(width: 464, height: 294)
            }
    }
}

/// Lists the open apps. Nothing is read until one is chosen.
private struct AppMenu: View {
    let title: String
    let icon: String
    let heading: String
    let choose: (AppChoice) -> Void
    @State private var apps: [AppChoice] = []

    var body: some View {
        Menu(title, systemImage: icon) {
            Section(heading) {
                ForEach(apps) { app in
                    Button(app.name) { choose(app) }
                }
                if apps.isEmpty { Text("No other apps are open") }
            }
            Divider()
            Button("Refresh app list") { refresh() }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .openApps($apps)
    }

    private func refresh() { apps = WindowReader.applications() }
}

extension View {
    /// Keeps a list of open apps current. This lists names only and reads no window.
    func openApps(_ apps: Binding<[AppChoice]>) -> some View {
        func workspace(_ name: Notification.Name) -> NotificationCenter.Publisher {
            NSWorkspace.shared.notificationCenter.publisher(for: name)
        }
        func refresh() { apps.wrappedValue = WindowReader.applications() }
        return onAppear { refresh() }
            .onReceive(workspace(NSWorkspace.didActivateApplicationNotification)) { _ in refresh() }
            .onReceive(workspace(NSWorkspace.didTerminateApplicationNotification)) { _ in refresh() }
    }
}

/// Says where the source text came from and whether any of it is missing.
struct ReadingNotice: View {
    let reading: SourceReading
    let edited: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Label(origin, systemImage: reading.passage.isWeb ? "globe" : "macwindow")
                    .lineLimit(1).truncationMode(.middle)
                    .help(origin)
                Text("· \(reading.capturedAt, format: .dateTime.hour().minute())\(edited ? " · edited" : "")")
                    .fixedSize()
            }
            .foregroundStyle(.secondary)
            if reading.passage.partial {
                Label("This may be incomplete. Compare it with the original before drafting.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("Read on this Mac. ChatGPT gets this text only if you approve a request. Remove anything private first.")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private var origin: String {
        let place = reading.window.isEmpty ? reading.app : "\(reading.app) · \(reading.window)"
        return "\(reading.passage.isWeb ? "Web page" : "Window") in \(place)"
    }
}

/// Explicit output actions. Each one only prepares a review; nothing is written here.
struct SendButtons: View {
    let studio: Studio

    var body: some View {
        HStack(spacing: 6) {
            Text("Send to").font(.callout).foregroundStyle(.secondary)
            Button("Keynote", systemImage: "play.rectangle") { studio.prepareOutput(.keynote) }
                .help("Review what would be written to a new Keynote slide")
            Button("TextEdit", systemImage: "doc.plaintext") { studio.prepareOutput(.textEdit) }
                .help("Review what would be written to a blank TextEdit document")
        }
        .buttonStyle(.borderedProminent)
        .fixedSize()
        .disabled(studio.locked || studio.needsRefresh)
    }
}

/// First-use help, or which new documents are connected.
struct OutputStatus: View {
    let studio: Studio
    @State private var showHelp = false

    var body: some View {
        let connected = [Destination.keynote, .textEdit].filter { studio.connected($0) }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(status(connected))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            ForEach(connected, id: \.self) { target in
                Button("Disconnect \(target.label)") { studio.forgetOutput(target) }
                    .disabled(studio.locked)
            }
            Button("Setup help", systemImage: "questionmark.circle") { showHelp = true }
                .popover(isPresented: $showHelp, arrowEdge: .bottom) { help }
        }
        .font(.caption)
        .buttonStyle(.borderless)
    }

    private func status(_ connected: [Destination]) -> String {
        if studio.needsRefresh { return "Read the current state before sending." }
        if connected.isEmpty { return "Start with a new document. Your app may autosave to iCloud." }
        return "Connected to \(connected.map { $0.label }.joined(separator: " and ")). Edits may autosave."
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Before the first send").font(.headline)
            Text("Keynote").fontWeight(.semibold)
            Text("Open one new wide presentation with the standard English Title slide. Leave its three placeholders intact and the slide navigator visible. Change layout adjusts the gap below the headline. After editing by hand, press Escape before sending again.")
            Text("TextEdit").fontWeight(.semibold)
            Text("Choose File → New for one blank, Untitled document (English). Turn off Format → Wrap to Page.")
            Divider()
            Text("Close other document windows in the destination app. Volaire needs Accessibility access and shows each change before writing. Your app may save to iCloud automatically. When a file location appears, check it before approving another edit.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 340)
    }
}
