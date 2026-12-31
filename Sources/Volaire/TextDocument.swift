import AppKit
import ApplicationServices
import VolaireCore

enum TextDocumentError: Error, LocalizedError, Equatable {
    case noPermission, notRunning, severalCopies, notApple, hidden, unresponsive, windowCount,
         unusableWindow, sheetOrTabs, notNew, notEmpty, textArea, tooLong, attachment, inFront, readOnly, replaced

    var errorDescription: String? {
        switch self {
        case .noPermission: "Add Volaire under System Settings → Privacy & Security → \(Lists.here.hands), then connect again."
        case .notRunning: "Open TextEdit, choose File → New, then connect again."
        case .severalCopies: "More than one TextEdit is running. Quit the extra copies, then connect again."
        case .notApple: "Only the TextEdit that comes with macOS is supported. Quit this copy and open the one in Applications."
        case .hidden: "TextEdit is hidden. Show it, leave another app in front, then try again."
        case .unresponsive: "TextEdit did not answer. Check that it isn’t busy or showing a dialog, then try again."
        case .windowCount: "Leave exactly one TextEdit window open, a new Untitled document, with no other panels."
        case .unusableWindow: "Restore the TextEdit document window from the Dock and close any dialog, then try again."
        case .sheetOrTabs: "Close the TextEdit sheet or extra tabs, then try again."
        case .notNew: "Volaire only edits a new, unsaved document titled “Untitled”. Choose File → New in TextEdit."
        case .notEmpty: "The TextEdit document isn’t empty. Close it, choose File → New, then connect again."
        case .textArea: "The document’s text area isn’t fully available. Turn off Format → Wrap to Page and show the window."
        case .tooLong: "The TextEdit document is too long (limit: 900 characters or 1,024 UTF-8 bytes). Shorten it."
        case .attachment: "The document contains an image or attachment that rewriting would remove. Delete it first."
        case .inFront: "TextEdit is in front, so you may be typing in it. Switch to Volaire, then try again."
        case .readOnly: "TextEdit won’t accept changes to this document. Unlock it or make a new one."
        case .replaced: "The connected TextEdit document was closed or replaced. Disconnect and connect again."
        }
    }
}

/// Writes only the one blank, unsaved TextEdit document bound by `connect()`.
/// Never launches, activates, focuses, saves or closes anything.
actor TextDocument: Surface {
    private struct Target: Equatable {
        let pid: pid_t
        let launched: Date?
        let window: NativeControl
        let area: NativeControl
    }

    private static let bundleID = "com.apple.TextEdit"
    private static let limit = 900
    private let document = UUID()
    private var original: Target?

    static func connect() async throws -> TextDocument {
        let target = TextDocument()
        try await target.bind()
        return target
    }

    private func bind() throws {
        let (target, text) = try inspect()
        guard text.isEmpty else { throw TextDocumentError.notEmpty }
        guard NativeControl.verified(target.pid, requirement: #"identifier "com.apple.TextEdit" and anchor apple"#) else { throw TextDocumentError.notApple }
        original = target
    }

    func read() throws -> Snapshot {
        let (target, text) = try current()
        return try snapshot(text, in: target)
    }

    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        try lease.check()
        _ = try expecting.applying(edit)
        let (target, text) = try current()
        guard try snapshot(text, in: target) == expecting else { throw Failure.stale }
        guard !text.contains("\u{FFFC}") else { throw TextDocumentError.attachment }
        guard target.area.writable(kAXValueAttribute) else { throw TextDocumentError.readOnly }
        // During activation the app and the workspace can disagree. Refuse
        // when either identifies TextEdit as the foreground application.
        let app = NativeControl(AXUIElementCreateApplication(target.pid))
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != target.pid,
              app.attribute(kAXFrontmostAttribute) as? Bool == false else { throw TextDocumentError.inFront }
        guard target.area.value == text, target.window.matches(expecting.fileURL) else { throw Failure.stale }
        try lease.check()
        let status = AXUIElementSetAttributeValue(target.area.ref, kAXValueAttribute as CFString, edit.value as CFString)
        guard status == .success else { throw Failure.uncertain }
    }

    private func snapshot(_ text: String, in target: Target) throws -> Snapshot {
        Snapshot(document: document,
                 controls: [Control("text", "Text", text, limit: Self.limit, multiline: true)],
                 fileURL: try target.window.documentURL())
    }

    private func current() throws -> (target: Target, text: String) {
        let live = try inspect()
        guard live.target == original else { throw TextDocumentError.replaced }
        return live
    }

    /// Resolves the only eligible document from scratch on every call.
    private func inspect() throws -> (target: Target, text: String) {
        guard AXIsProcessTrusted() else { throw TextDocumentError.noPermission }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID)
            .filter { !$0.isTerminated }
        guard let process = running.first else { throw TextDocumentError.notRunning }
        guard running.count == 1 else { throw TextDocumentError.severalCopies }
        guard process.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/TextEdit.app" else {
            throw TextDocumentError.notApple
        }

        let app = NativeControl(AXUIElementCreateApplication(process.processIdentifier))
        guard let hidden = app.attribute(kAXHiddenAttribute) as? Bool,
              let windows = app.list(kAXWindowsAttribute) else { throw TextDocumentError.unresponsive }
        guard !hidden else { throw TextDocumentError.hidden }
        guard windows.count == 1, let window = windows.first else { throw TextDocumentError.windowCount }
        guard window.attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              window.attribute(kAXMinimizedAttribute) as? Bool == false,
              window.attribute(kAXModalAttribute) as? Bool != true else { throw TextDocumentError.unusableWindow }
        guard let children = window.list(kAXChildrenAttribute) else { throw TextDocumentError.unresponsive }
        // An unreadable role could be a sheet, so it is refused too.
        guard !children.contains(where: { ["", kAXSheetRole, kAXTabGroupRole].contains($0.role) }) else {
            throw TextDocumentError.sheetOrTabs
        }
        // English TextEdit only: other languages name new documents differently.
        // macOS may give an unsaved document a Suggested name after typing.
        // Once connected we check the original window and text area instead.
        if original == nil {
            guard window.matches(nil), let title = window.attribute(kAXTitleAttribute) as? String,
                  title.wholeMatch(of: /Untitled( [0-9]+)?/) != nil,
                  window.attribute(kAXEditedAttribute) as? Bool != true else { throw TextDocumentError.notNew }
        }

        let areas = try window.matching([kAXTextAreaRole], depth: 8, limit: 300)
        guard areas.count == 1, let area = areas.first,
              let windowFrame = window.frame, let areaFrame = area.frame,
              !areaFrame.isEmpty, areaFrame.intersects(windowFrame),
              let text = area.value else { throw TextDocumentError.textArea }
        // Refuse before user-typed bulk can reach the planner.
        guard text.count <= Self.limit, text.utf8.count <= 1024 else { throw TextDocumentError.tooLong }

        return (Target(pid: process.processIdentifier, launched: process.launchDate,
                       window: window, area: area), text)
    }
}
