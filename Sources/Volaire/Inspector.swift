import AppKit
import SwiftUI
import VolaireAX

/// Local, read-only view of one window's accessibility tree.
///
/// A window is read only when the operator presses "Inspect window". The only way text leaves
/// this view is `useText`, for one previewed string from one visible row.
@MainActor
struct Inspector: View {
    let useText: (String) -> Void

    @State private var session = InspectorSession()

    init(useText: @escaping (String) -> Void) {
        self.useText = useText
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .tint(.indigo)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { session.refreshApps() }
        .onDisappear { session.cancelRead() }
        .onReceive(workspace(NSWorkspace.didLaunchApplicationNotification)) { _ in
            session.refreshApps()
        }
        .onReceive(workspace(NSWorkspace.didTerminateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            session.terminated(pid: app?.processIdentifier)
        }
    }

    private func workspace(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Window Inspector").font(.title2.weight(.semibold))
                Text("Read one window on this Mac, when you ask.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Picker("App", selection: Binding(get: { session.target }, set: { session.select($0) })) {
                Text("Choose an app…").tag(AppChoice?.none)
                ForEach(session.apps) { app in
                    Text(app.name).tag(AppChoice?.some(app))
                }
            }
            .frame(width: 260)
            Button {
                session.refreshApps()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh the app list")
            .accessibilityLabel("Refresh app list")
            Button("Clear") { session.clear() }
                .disabled(session.target == nil && session.isIdle)
                .help("Forget the chosen app and everything read from it")
            Button("Inspect window") { session.inspect() }
                .buttonStyle(.borderedProminent)
                .disabled(session.target == nil || session.isReading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        Label(
            "macOS Accessibility access also permits controlling other apps. This inspector only reads: it never clicks, types or sends. Redaction is best effort.",
            systemImage: "lock.shield"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    // MARK: Phases

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .idle:
            ContentUnavailableView {
                Label(
                    session.target.map { "Ready to inspect \($0.name)" } ?? "Nothing inspected",
                    systemImage: "macwindow.badge.plus")
            } description: {
                Text(
                    session.target == nil
                        ? "Choose a running app above, then press Inspect window."
                        : "Press Inspect window to read its focused or main window once.")
            }
        case .reading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Reading window…").foregroundStyle(.secondary)
                Button("Cancel") { session.cancelRead() }
            }
        case .failed(let failure):
            ContentUnavailableView {
                Label(failure.title, systemImage: failure.symbol)
            } description: {
                Text(failure.detail)
            } actions: {
                if failure.needsAccess { AccessHelp() }
                if session.target != nil {
                    Button("Inspect window again") { session.inspect() }
                }
            }
        case .loaded(let report):
            loaded(report)
        }
    }

    private func loaded(_ report: WindowReport) -> some View {
        let rows = session.visibleRows
        return VStack(spacing: 0) {
            summary(report)
            Divider()
            HStack(spacing: 0) {
                elementList(rows, total: report.elements.count)
                Divider()
                detail(rows.first { $0.id == session.selectionID })
                    .frame(width: 340)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func summary(_ report: WindowReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.windowTitle.isEmpty ? "Untitled window" : report.windowTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(report.appName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                stat("Elements", report.elements.count)
                stat("Editable", report.elements.filter(\.editable).count)
                stat("Redacted", report.elements.filter(\.redacted).count)
            }
            Text("Snapshot from \(report.capturedAt.formatted(date: .omitted, time: .standard)). It doesn’t update.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if report.truncated {
                Label(
                    report.webContentMissing
                        ? "Incomplete read: web page content was missing or empty. A browser may need a moment, so try Inspect window again."
                        : "Incomplete read: a size or time limit, or a failed or unanswered read, left something out.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func stat(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 4) {
            Text(count, format: .number).fontWeight(.semibold).monospacedDigit()
            Text(title).foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.indigo.opacity(0.1), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    // MARK: List

    private func elementList(_ rows: [ObservedElement], total: Int) -> some View {
        @Bindable var session = session
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search role, label or value", text: $session.query)
                    .textFieldStyle(.plain)
                if !session.query.isEmpty {
                    Button {
                        session.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                }
                Text("\(rows.count) of \(total)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor))
            }
            .padding(10)

            if rows.isEmpty {
                ContentUnavailableView(
                    total == 0 ? "No readable elements" : "No matches",
                    systemImage: "magnifyingglass",
                    description: Text(
                        total == 0 ? "The window exposed nothing to show." : "Try a different search."))
                .frame(maxHeight: .infinity)
            } else {
                List(rows, selection: $session.selectionID) { element in
                    ElementRow(element: element, indent: session.query.isEmpty ? min(element.depth, 6) : 0)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Detail

    @ViewBuilder private func detail(_ element: ObservedElement?) -> some View {
        if let element {
            VStack(spacing: 0) {
                ScrollView {
                    properties(element).padding(16)
                }
                Divider()
                insertion(element).padding(16)
            }
        } else {
            ContentUnavailableView(
                "Select an element",
                systemImage: "cursorarrow.rays",
                description: Text("Its accessibility details appear here."))
        }
    }

    private func properties(_ element: ObservedElement) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ElementRow.friendlyRole(element.role)).font(.title3.weight(.semibold))
            if !element.selectedText.isEmpty {
                property("Selected text", element.selectedText)
            } else if element.selectionRedacted {
                property("Selected text", "[withheld]")
            }
            property("Label", element.label)
            property("Value", element.value)
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                fact("Role", element.role)
                fact("Subrole", element.subrole.isEmpty ? "—" : element.subrole)
                fact("Editable", element.editable ? "Yes (reported by app)" : "No")
                fact("Enabled", element.enabled ? "Yes" : "No")
                fact("Focused", element.focused ? "Yes" : "No")
                fact("Selected", element.selected ? "Yes" : "No")
                fact("Redacted", element.redacted ? "Yes" : "No")
                fact("Depth", "\(element.depth)")
                fact("Frame", element.frame.map(Self.describe) ?? "—")
                fact("Actions", element.actions.isEmpty ? "—" : element.actions.joined(separator: "\n"))
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func property(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(text.isEmpty ? "—" : text).lineLimit(6)
        }
    }

    private func fact(_ title: String, _ text: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(text)
        }
    }

    private static func describe(_ frame: CGRect) -> String {
        let whole = { (number: CGFloat) in Double(number).formatted(.number.precision(.fractionLength(0))) }
        return "\(whole(frame.minX)), \(whole(frame.minY)) · \(whole(frame.width)) × \(whole(frame.height)) pt"
    }

    @ViewBuilder private func insertion(_ element: ObservedElement) -> some View {
        let candidates = InsertableText.candidates(for: element)
        if let chosen = candidates.first(where: { $0.field == session.field }) ?? candidates.first {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Exact text to use").font(.headline)
                    Spacer()
                    if candidates.count > 1 {
                        Picker(
                            "Text source",
                            selection: Binding(get: { chosen.field }, set: { session.choose($0) })
                        ) {
                            ForEach(candidates) { Text($0.field.rawValue).tag($0.field) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                ScrollView {
                    Text(chosen.text)
                        .font(.body.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 76)
                .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .id("\(element.id)-\(chosen.field.rawValue)")
                if chosen.text.hasSuffix("…") {
                    Text("Ends in “…”, so it may have been shortened when read.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button {
                    useText(chosen.text)
                    session.used = true
                } label: {
                    Label(
                        session.used ? "Source text replaced" : "Use as source text",
                        systemImage: session.used ? "checkmark" : "text.insert"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Replaces Volaire’s source text. Nothing is sent automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Label(
                element.selectionRedacted
                    ? "The selected text has withheld or redacted content, so this row can’t be used."
                    : element.redacted
                        ? "This row has withheld or redacted content, so it can’t be used."
                        : "This row has no text or label to use.",
                systemImage: "hand.raised"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Row

private struct ElementRow: View {
    let element: ObservedElement
    let indent: Int

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .foregroundStyle(.indigo)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(element.label.isEmpty ? Self.friendlyRole(element.role) : element.label)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if element.focused { badge("Focused") }
            if !element.selectedText.isEmpty { badge("Selection") }
            if element.editable { badge("Editable") }
            if element.redacted { badge("Redacted") }
            if !element.enabled { badge("Disabled") }
        }
        .padding(.leading, CGFloat(indent) * 10)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        let role = Self.friendlyRole(element.role)
        guard !element.value.isEmpty else { return role }
        return "\(role) · \(element.value.replacingOccurrences(of: "\n", with: " "))"
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }

    private var symbol: String {
        switch element.role {
        case "AXWindow": "macwindow"
        case "AXButton", "AXMenuButton", "AXPopUpButton": "button.horizontal"
        case "AXTextField", "AXTextArea", "AXComboBox": "character.cursor.ibeam"
        case "AXStaticText", "AXHeading": "textformat"
        case "AXCheckBox": "checkmark.square"
        case "AXRadioButton": "circle.circle"
        case "AXImage": "photo"
        case "AXLink": "link"
        case "AXTable", "AXList", "AXOutline", "AXRow": "list.bullet"
        default: "square.dashed"
        }
    }

    /// "AXStaticText" becomes "Static Text".
    static func friendlyRole(_ role: String) -> String {
        var result = ""
        for character in role.hasPrefix("AX") ? role.dropFirst(2) : role[...] {
            if character.isUppercase, result.last?.isLowercase == true { result.append(" ") }
            result.append(character)
        }
        return result.isEmpty ? "Element" : result
    }
}

// MARK: - Session

private struct InspectionFailure {
    let title: String
    let detail: String
    let symbol: String
    var needsAccess = false

    init(title: String, detail: String, symbol: String = "exclamationmark.triangle") {
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }

    init(_ error: any Error) {
        let message = error.localizedDescription
        switch error as? WindowReaderError {
        case .notTrusted:
            self.init(
                title: "Accessibility access is off",
                detail: "Add this copy of Volaire to Accessibility, then try again. After a rebuild, you may need to remove the old entry and add the new copy. That permission also allows control of other apps. This inspector only reads.",
                symbol: "lock")
            self.needsAccess = true
        case .unresponsive:
            self.init(
                title: "The app didn’t answer in time",
                detail: "It may be busy or not responding. Wait a moment, then try again.",
                symbol: "clock.badge.exclamationmark")
        case .noWindow:
            self.init(title: "No window to read", detail: "Open or restore a window in that app, then try again.", symbol: "macwindow")
        case .sensitiveApp, .privateWindow, .unverifiedWindow:
            self.init(title: "Not inspected, by design", detail: message, symbol: "hand.raised")
        case .appNotFound:
            self.init(title: "App no longer available", detail: "Choose a running app again.")
        case .selfInspection, .accessibility, nil:
            self.init(title: "Couldn’t read the window", detail: message)
        }
    }
}

@MainActor @Observable
private final class InspectorSession {
    enum Phase {
        case idle
        case reading
        case loaded(WindowReport)
        case failed(InspectionFailure)
    }

    private(set) var apps: [AppChoice] = []
    private(set) var target: AppChoice?
    private(set) var phase: Phase = .idle
    private(set) var field: InsertableText.Field?
    var used = false

    var query = "" {
        didSet {
            // Only a row that is still on screen may stay selected.
            if let selectionID, !visibleRows.contains(where: { $0.id == selectionID }) {
                self.selectionID = nil
            }
        }
    }

    var selectionID: Int? {
        didSet {
            guard selectionID != oldValue else { return }
            field = nil
            used = false
        }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Changes whenever results are revoked, so a late read cannot publish.
    @ObservationIgnored private var generation = 0

    var isIdle: Bool {
        if case .idle = phase { true } else { false }
    }

    var isReading: Bool {
        if case .reading = phase { true } else { false }
    }

    var visibleRows: [ObservedElement] {
        guard case .loaded(let report) = phase else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return report.elements }
        return report.elements.filter { element in
            [
                element.role, ElementRow.friendlyRole(element.role), element.subrole, element.label, element.value,
                element.selectedText,
            ]
            .contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    func choose(_ field: InsertableText.Field) {
        self.field = field
        used = false
    }

    func select(_ app: AppChoice?) {
        guard app != target else { return }
        revoke()
        target = app
    }

    func clear() {
        revoke()
        target = nil
    }

    func cancelRead() {
        if isReading { revoke() }
    }

    func refreshApps() {
        apps = WindowReader.applications()
        if let target, !apps.contains(target) { clear() }
    }

    func terminated(pid: Int32?) {
        if let pid, pid == target?.id { clear() }
        refreshApps()
    }

    func inspect() {
        refreshApps()
        guard let target, !isReading else { return }
        revoke()
        phase = .reading
        let started = generation
        task = Task { [weak self] in
            let result: Result<WindowReport, any Error>
            do {
                result = .success(try await WindowReader.read(pid: target.id))
            } catch {
                result = .failure(error)
            }
            self?.finish(result, of: target, generation: started)
        }
    }

    private func finish(_ result: Result<WindowReport, any Error>, of app: AppChoice, generation started: Int) {
        guard started == generation, app == target else { return }
        task = nil
        // The app may have quit while it was being read.
        apps = WindowReader.applications()
        guard apps.contains(app) else {
            clear()
            phase = .failed(InspectionFailure(WindowReaderError.appNotFound))
            return
        }
        switch result {
        case .success(let report): phase = .loaded(report)
        case .failure(is CancellationError): phase = .idle
        case .failure(let error): phase = .failed(InspectionFailure(error))
        }
    }

    /// Cancels any read and forgets everything derived from the previous one.
    private func revoke() {
        task?.cancel()
        task = nil
        generation += 1
        phase = .idle
        query = ""
        selectionID = nil
        field = nil
        used = false
    }
}
