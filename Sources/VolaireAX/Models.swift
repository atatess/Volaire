import CoreGraphics
import Foundation

/// A running GUI application the operator can choose to inspect.
public struct AppChoice: Sendable, Identifiable, Hashable {
    /// Process identifier.
    public let id: Int32
    public let name: String
    public let bundleID: String

    public init(id: Int32, name: String, bundleID: String) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
    }
}

/// One accessibility element. All strings are already redacted and length limited.
public struct ObservedElement: Sendable, Identifiable, Equatable {
    /// Preorder index, unique within one report. Not stable across reads.
    public let id: Int
    public let role: String
    public let label: String
    public let value: String
    public let enabled: Bool
    public let actions: [String]

    public let subrole: String
    /// Nearest ancestor that is also in the report. `nil` for the window.
    public let parentID: Int?
    /// Number of reported ancestors.
    public let depth: Int
    /// The app says the value is settable. This module never sets it.
    public let editable: Bool
    public let selected: Bool
    public let focused: Bool
    public let selectedText: String
    /// Global display points, top-left origin.
    public let frame: CGRect?
    /// The value was withheld or had sensitive substrings replaced.
    public let valueRedacted: Bool
    public let labelRedacted: Bool
    /// The selection was withheld or had sensitive substrings replaced.
    public let selectionRedacted: Bool
    /// At least one immediate child was omitted, unreadable or never visited.
    public let incompleteChildren: Bool
    public var redacted: Bool { valueRedacted || labelRedacted || selectionRedacted }

    public init(
        id: Int,
        role: String,
        label: String,
        value: String,
        enabled: Bool,
        actions: [String],
        subrole: String = "",
        parentID: Int? = nil,
        depth: Int = 0,
        editable: Bool = false,
        selected: Bool = false,
        focused: Bool = false,
        selectedText: String = "",
        frame: CGRect? = nil,
        valueRedacted: Bool = false,
        labelRedacted: Bool = false,
        selectionRedacted: Bool = false,
        incompleteChildren: Bool = false
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.enabled = enabled
        self.actions = actions
        self.subrole = subrole
        self.parentID = parentID
        self.depth = depth
        self.editable = editable
        self.selected = selected
        self.focused = focused
        self.selectedText = selectedText
        self.frame = frame
        self.valueRedacted = valueRedacted
        self.labelRedacted = labelRedacted
        self.selectionRedacted = selectionRedacted
        self.incompleteChildren = incompleteChildren
    }
}

/// A local, operator-visible snapshot of one window. Nothing here is sent anywhere by this module.
public struct WindowReport: Sendable, Equatable {
    public let appName: String
    public let windowTitle: String
    public let elements: [ObservedElement]
    /// A limit, deadline, timeout, failed read or missing web content left the tree incomplete.
    public let truncated: Bool
    /// A browser or web view exposed no page content.
    public let webContentMissing: Bool
    /// When the read finished. The report does not update afterwards.
    public let capturedAt: Date

    public init(
        appName: String, windowTitle: String, elements: [ObservedElement], truncated: Bool,
        webContentMissing: Bool = false, capturedAt: Date = Date()
    ) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.elements = elements
        self.truncated = truncated
        self.webContentMissing = webContentMissing
        self.capturedAt = capturedAt
    }
}

public enum WindowReaderError: Error, Sendable, Equatable, LocalizedError {
    case notTrusted
    case appNotFound
    case selfInspection
    case sensitiveApp
    case privateWindow
    case unverifiedWindow
    case noWindow
    case unresponsive
    case accessibility(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .notTrusted: "Accessibility access has not been granted to this app."
        case .appNotFound: "That application is not a running GUI app."
        case .selfInspection: "Volaire does not inspect its own process."
        case .sensitiveApp: "This app is recognized as a password manager, so it was not inspected."
        case .privateWindow:
            "This window’s title suggests private browsing, so it was not inspected. Detection is best effort."
        case .unverifiedWindow:
            "The window title couldn’t be read, so private browsing can’t be ruled out."
        case .noWindow: "The application has no focused or main window."
        case .unresponsive: "The application did not answer in time."
        case .accessibility(let code): "Accessibility request failed (AXError \(code))."
        }
    }
}

extension WindowReport {
    /// WebKit may return just a title and the anonymous traffic-light buttons
    /// on the first AX read. Allow a bounded retry before presenting a snapshot.
    public var awaitingContent: Bool {
        if webContentMissing { return true }
        return !truncated && elements.first?.role == "AXWindow" && elements.allSatisfy { row in
            switch row.role {
            case "AXWindow": true
            case "AXButton": row.label.isEmpty && row.value.isEmpty
            case "AXStaticText": row.label.isEmpty && row.value == windowTitle
            default: false
            }
        }
    }

    /// A toolbar can repeat its child's label on a passive accessibility
    /// group. Count this pair once. Siblings, actionable groups, other roles
    /// and even disabled twins still make the label ambiguous.
    func rows(named label: String) -> [ObservedElement] {
        let key = SequencePrompt.key(label)
        let rows = elements.filter { SequencePrompt.key($0.label) == key }
        guard rows.count == 2 else { return rows }
        let group = rows[0], child = rows[1]
        guard group.role == "AXGroup", group.subrole.isEmpty, group.label == child.label,
              child.parentID == group.id, child.role != "AXGroup",
              !group.enabled, !group.redacted, group.value.isEmpty, group.actions.isEmpty,
              !group.editable, !group.selected, !group.focused, group.selectedText.isEmpty,
              elements.filter({ $0.parentID == group.id }).count == 1 else { return rows }
        return [child]
    }
}
