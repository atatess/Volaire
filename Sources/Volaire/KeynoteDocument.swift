import AppKit
import ApplicationServices
import VolaireCore

enum DeckError: Error, LocalizedError {
    case permission, blank, changed, notEditable, busy, geometry
    var errorDescription: String? {
        switch self {
        case .permission: "Add Volaire under System Settings → Privacy & Security → \(Lists.here.hands) to edit a new document."
        case .blank: "Open one new, unsaved Keynote presentation with the standard English Title slide. Leave all three placeholders intact and the slide navigator visible."
        case .changed: "The Keynote window, slide or text boxes changed. Check the document before continuing."
        case .notEditable: "Keynote didn't accept this text edit. Check the slide before continuing."
        case .busy: "Press Escape to finish editing in Keynote and close any dialogs, then try again."
        case .geometry: "Keynote couldn’t verify this layout. Check the text boxes before continuing."
        }
    }
}

/// All native capabilities remain in this actor. A document is enrolled once,
/// from a pristine Title slide. A later match on text alone is never enough.
actor KeynoteDocument: Surface {
    private let documentID = UUID()
    private let app: NSRunningApplication
    private let root: NativeControl
    private struct Box {
        let item: NativeControl
        let text: NativeControl
    }
    private struct Deck {
        let window: NativeControl
        let area: NativeControl
        let row: NativeControl
        let boxes: [String: Box]
    }
    private var binding: Deck?
    private var approvedURL: URL?
    private var fieldInFlight = false
    private var initialOffset: CGFloat?
    private var spacedOffset: CGFloat?
    private static let fields = [
        Control("title", "Headline", "Presentation Title", limit: 72),
        Control("body", "Explanation", "Presentation Subtitle", limit: 160),
        Control("credit", "Source", "Author and Date", limit: 90)
    ]

    private init(_ app: NSRunningApplication) {
        self.app = app
        root = NativeControl(AXUIElementCreateApplication(app.processIdentifier))
    }

    static func connect() async throws -> KeynoteDocument {
        guard AXIsProcessTrusted() else { throw DeckError.permission }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iWork.Keynote")
        guard apps.count == 1, let app = apps.first,
              app.bundleURL?.resolvingSymlinksInPath().path == "/Applications/Keynote.app" else { throw DeckError.blank }
        guard NativeControl.verified(app.processIdentifier, requirement:
            #"identifier "com.apple.iWork.Keynote" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists"#)
        else { throw DeckError.blank }
        let result = KeynoteDocument(app)
        _ = try await result.read()
        return result
    }

    func bringForward(_ lease: Lease, proposal: Proposal) async throws {
        try lease.check()
        let deck = try acquire()
        let expecting = proposal.before
        guard try snapshot(deck) == expecting else { throw Failure.stale }
        for edit in proposal.edits {
            if edit.id == "spacing" { try checkSpacing(edit.value, in: deck) }
            else { _ = try Self.chunks(edit.value) }
        }
        approvedURL = expecting.fileURL
        if !isFront(deck) {
            let running = app
            try await MainActor.run {
                try lease.check()
                NSApplication.shared.yieldActivation(to: running)
                guard running.activate() else { throw DeckError.busy }
            }
            for _ in 0..<40 where !isFront(deck) {
                try lease.check()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try lease.check()
        guard CGPreflightPostEventAccess() else { throw DeckError.permission }
        try requireReady(deck)
    }

    private func requireReady(_ deck: Deck) throws {
        guard isFront(deck), let focus = root.element(kAXFocusedUIElementAttribute),
              ![kAXTextAreaRole, kAXTextFieldRole].contains(focus.role) else { throw DeckError.busy }
    }

    private func acquire() throws -> Deck {
        guard AXIsProcessTrusted(), !app.isTerminated,
              root.attribute(kAXHiddenAttribute) as? Bool == false,
              let windows = root.list(kAXWindowsAttribute), windows.count == 1, let window = windows.first,
              window == root.element(kAXMainWindowAttribute),
              window.role == kAXWindowRole,
              window.attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              window.attribute(kAXMinimizedAttribute) as? Bool == false,
              binding != nil || (window.attribute(kAXTitleAttribute) as? String)?.wholeMatch(of: /Untitled( [0-9]+)?/) != nil,
              binding != nil || window.matches(nil), let children = window.list(kAXChildrenAttribute),
              !children.contains(where: { ["", kAXSheetRole, kAXTabGroupRole].contains($0.role) }) else { throw DeckError.blank }
        if let binding, binding.window != window { throw DeckError.changed }
        let nodes = try window.matching([kAXOutlineRole, kAXLayoutAreaRole], depth: 9, limit: 320)
        guard nodes.count == 2, let outline = nodes.first(where: { $0.role == kAXOutlineRole }),
              let area = nodes.first(where: { $0.role == kAXLayoutAreaRole }),
              outline.children.count == 1, let row = outline.children.first, row.role == kAXRowRole,
              row.selected else { throw DeckError.blank }
        let items = area.children
        guard items.count == 3, items.allSatisfy({ $0.role == kAXLayoutItemRole }) else { throw DeckError.blank }
        let live: [Box] = try items.map { item in
            let children = item.children
            // Keynote adds eight AXHandle children while an object is selected.
            let content = children.filter { $0.role != "AXHandle" }
            guard content.count == 1, let text = content.first, text.role == kAXTextAreaRole,
                  text.writable(kAXSelectedTextAttribute), text.value != nil else { throw DeckError.blank }
            return Box(item: item, text: text)
        }
        if let binding {
            guard area == binding.area, row == binding.row else { throw DeckError.changed }
            // Keynote vends a fresh AXTextArea after an object leaves edit mode.
            // Its owning AXLayoutItem remains the identity of the slide object.
            var resolved: [String: Box] = [:]
            for (id, previous) in binding.boxes {
                let candidates = live.filter { $0.item == previous.item }
                guard candidates.count == 1 else { throw DeckError.changed }
                resolved[id] = candidates[0]
            }
            return Deck(window: window, area: area, row: row, boxes: resolved)
        }
        guard window.attribute(kAXEditedAttribute) as? Bool != true else { throw DeckError.blank }
        var boxes: [String: Box] = [:]
        for field in Self.fields {
            let matches = live.filter { $0.text.value == field.value }
            guard matches.count == 1, let box = matches.first else { throw DeckError.blank }
            boxes[field.id] = box
        }
        let result = Deck(window: window, area: area, row: row, boxes: boxes)
        binding = result
        return result
    }

    private func snapshot(_ deck: Deck) throws -> Snapshot {
        let location = try deck.window.documentURL()
        if let approvedURL, location != approvedURL { throw DeckError.changed }
        var state = Snapshot(document: documentID, controls: Self.fields, fileURL: location)
        for (i, field) in state.controls.enumerated() {
            guard let value = deck.boxes[field.id]?.text.value else { throw DeckError.changed }
            state.controls[i].value = value
        }
        guard let body = deck.boxes["body"]?.item.frame, let canvas = deck.area.frame,
              body.width > 0, !canvas.isEmpty else { throw DeckError.geometry }
        // Use the initial body width as the slide scale. This layout is for
        // the wide three-placeholder Title slide. No screen coordinates are stored.
        let offset = (body.minY - canvas.midY) / body.width
        if initialOffset == nil { initialOffset = offset }
        let delta = offset - (initialOffset ?? offset)
        let spacing = abs(delta) < 0.001 ? "stacked" : spacedOffset.map { abs(offset - $0) < 0.001 } == true ? "spaced" : "custom"
        state.controls.append(Control("spacing", "Body position", spacing, limit: 7, choices: ["spaced", "stacked"]))
        return state
    }

    func read() throws -> Snapshot { try snapshot(acquire()) }

    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) async throws {
        guard !fieldInFlight else { throw DeckError.busy }
        defer { fieldInFlight = false }
        do {
            try await perform(edit, expecting: expecting, lease: lease)
        } catch {
            if fieldInFlight { throw Failure.uncertain }
            throw error
        }
    }

    private func perform(_ edit: Edit, expecting: Snapshot, lease: Lease) async throws {
        try lease.check()
        _ = try expecting.applying(edit)
        let deck = try acquire()
        guard try snapshot(deck) == expecting else { throw Failure.stale }
        try requireReady(deck)
        if edit.id == "spacing" {
            try await moveBody(edit.value, in: deck, lease: lease)
            return
        }
        guard let box = deck.boxes[edit.id] else { throw Failure.stale }
        let old = expecting.value(edit.id)
        let chunks = try Self.chunks(edit.value)
        guard box.text.value == old else { throw Failure.stale }
        try lease.check()
        fieldInFlight = true
        guard AXUIElementPerformAction(box.text.ref, kAXPressAction as CFString) == .success,
              let editor = root.element(kAXFocusedUIElementAttribute), editor.role == kAXTextAreaRole,
              box.item.selected, box.item.children == [editor], let initial = editor.value else { throw DeckError.busy }
        // Pressing a placeholder gives an empty temporary editor. Real text must
        // survive the transition and be selected in full before replacement.
        let placeholder = Self.fields.first { $0.id == edit.id }?.value
        guard initial == old || (initial.isEmpty && old == placeholder) else { throw Failure.stale }
        if !initial.isEmpty {
            // Use the app's Select All command. The physical key for A
            // on US keyboards can be Q on a different keyboard layout.
            guard let bar = root.element(kAXMenuBarAttribute),
                  let editMenu = bar.children.first(where: { $0.attribute(kAXTitleAttribute) as? String == "Edit" })
            else { throw DeckError.notEditable }
            let select = editMenu.children.flatMap(\.children).filter {
                $0.role == kAXMenuItemRole && $0.attribute(kAXTitleAttribute) as? String == "Select All"
            }
            guard select.count == 1, let command = select.first, isFront(deck),
                  root.element(kAXFocusedUIElementAttribute) == editor, editor.value == old else { throw DeckError.busy }
            try lease.check()
            guard AXUIElementPerformAction(command.ref, kAXPressAction as CFString) == .success else { throw DeckError.notEditable }
            for _ in 0..<20 {
                if editor.range == NSRange(location: 0, length: initial.utf16.count) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        var typed = ""
        for chunk in chunks {
            try lease.check()
            let expected = typed.isEmpty ? initial : typed
            let range = typed.isEmpty ? NSRange(location: 0, length: initial.utf16.count)
                : NSRange(location: typed.utf16.count, length: 0)
            guard box.item.selected, box.item.children == [editor], editor.value == expected,
                  editor.range == range else { throw Failure.stale }
            try post(0, text: chunk, in: deck, focus: editor, lease: lease)
            typed += chunk
            for _ in 0..<30 {
                if editor.value == typed { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard editor.value == typed else { throw Failure.uncertain }
        }
        guard box.item.children == [editor], editor.value == edit.value else { throw Failure.uncertain }
        try post(53, in: deck, focus: editor, lease: lease) // Escape commits the active text box.
        for _ in 0..<30 {
            if root.element(kAXFocusedUIElementAttribute) == deck.area { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard root.element(kAXFocusedUIElementAttribute) == deck.area,
              box.item.children.first?.value == edit.value else { throw Failure.uncertain }
    }

    /// Each keystroke is addressed to Keynote alone. Check the same focused
    /// control and window at the last possible point before dispatch.
    private func post(_ key: CGKeyCode, flags: CGEventFlags = [], text: String? = nil,
                      in deck: Deck, focus: NativeControl, lease: Lease) throws {
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { throw DeckError.permission }
        for event in [down, up] {
            event.flags = flags
            if let text {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
        }
        guard isFront(deck), root.element(kAXFocusedUIElementAttribute) == focus else { throw DeckError.busy }
        try lease.check()
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
    }

    private func isFront(_ deck: Deck) -> Bool {
        guard !app.isTerminated, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              root.attribute(kAXFrontmostAttribute) as? Bool == true,
              root.element(kAXFocusedWindowAttribute) == deck.window else { return false }
        do {
            let current = try deck.window.documentURL()
            if current == approvedURL { return true }
            // macOS may assign the first URL as soon as a character lands.
            // Pin it for the rest of this field. Executor pauses at its receipt.
            guard fieldInFlight, approvedURL == nil, let current else { return false }
            approvedURL = current
            return true
        } catch { return false }
    }

    static func chunks(_ value: String) throws -> [String] {
        var chunks: [String] = [], current = ""
        for character in value {
            let length = character.utf16.count
            guard length <= 16 else { throw Failure.invalidValue("Keynote text") }
            if current.utf16.count + length > 16 {
                chunks.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private func checkSpacing(_ spacing: String, in deck: Deck) throws {
        guard let item = deck.boxes["body"]?.item, let original = item.frame,
              let canvas = deck.area.frame, let initialOffset,
              let title = deck.boxes["title"]?.item.frame, let credit = deck.boxes["credit"]?.item.frame
        else { throw DeckError.geometry }
        let down = spacing == "spaced"
        let tolerance = original.width * 0.001
        // Nine native ten-point nudges, scaled by Keynote's own zoom.
        // Refuse unfamiliar/custom positions and layouts with no room.
        let minimumGap = original.width * 0.065
        guard try snapshot(deck).value("spacing") == (down ? "stacked" : "spaced"),
              down ? original.maxY + minimumGap < credit.minY
                : canvas.midY + original.width * initialOffset >= title.maxY - tolerance else {
            throw DeckError.geometry
        }
    }

    private func moveBody(_ spacing: String, in deck: Deck, lease: Lease) async throws {
        try checkSpacing(spacing, in: deck)
        guard let item = deck.boxes["body"]?.item, let original = item.frame,
              let canvas = deck.area.frame, let initialOffset,
              let title = deck.boxes["title"]?.item.frame, let credit = deck.boxes["credit"]?.item.frame
        else { throw DeckError.geometry }
        let down = spacing == "spaced"
        let tolerance = original.width * 0.001
        try requireReady(deck)
        try lease.check()
        fieldInFlight = true
        let selected = AXUIElementSetAttributeValue(deck.area.ref, kAXSelectedChildrenAttribute as CFString, [item.ref] as CFArray)
        guard selected == .success else { throw DeckError.busy }
        var current = original
        var increment: CGFloat?
        for _ in 0..<9 {
            // Keynote may repeat the same selected reference after a nudge.
            guard item.selected, let selection = deck.area.list(kAXSelectedChildrenAttribute),
                  !selection.isEmpty, selection.allSatisfy({ $0 == item }),
                  deck.area.children.filter(\.selected) == [item],
                  item.frame == current, deck.area.frame == canvas,
                  deck.boxes["title"]?.item.frame == title, deck.boxes["credit"]?.item.frame == credit
            else { throw Failure.stale }
            try post(down ? 125 : 126, flags: .maskShift, in: deck, focus: item, lease: lease)
            for _ in 0..<25 {
                if item.frame?.minY != current.minY { break }
                try await Task.sleep(for: .milliseconds(8))
            }
            guard let next = item.frame, abs(next.minX - current.minX) < 1,
                  next.maxY < credit.minY, next.minY >= title.maxY - tolerance else { throw Failure.uncertain }
            let distance = (next.minY - current.minY) * (down ? 1 : -1)
            guard distance > 0, increment.map({ abs($0 - distance) < 0.5 }) ?? true,
                  !down || original.maxY + 9 * distance < credit.minY else { throw Failure.uncertain }
            increment = distance
            current = next
        }
        let offset = (current.minY - canvas.midY) / current.width
        if down { spacedOffset = offset }
        else if abs(offset - initialOffset) >= 0.001 { throw Failure.uncertain }
    }
}
