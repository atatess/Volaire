import CoreGraphics
import Foundation

public enum WindowSelectionError: Error, Sendable, Equatable, LocalizedError {
    case noSelection
    case incompleteRead
    case webContentMissing
    case withheld
    case shortened
    case conflicting

    public var errorDescription: String? {
        switch self {
        case .noSelection:
            "No selected text was found. Highlight text in the other app’s window, then try again."
        case .incompleteRead:
            "The window was only partly read and no selected text was found. Keep the text highlighted and try again."
        case .webContentMissing:
            "The page’s content wasn’t available, so its selection couldn’t be read. Wait a moment, then try again."
        case .withheld:
            "A selection in that window contains or belongs to something Volaire withholds, such as a link, "
                + "email address, file path or secret. Select a passage without it, then try again."
        case .shortened:
            "The selection ends in “…”, so it may have been cut short. Select a shorter passage that "
                + "doesn’t end in “…”, then try again."
        case .conflicting:
            "That window reports different selections. Leave only the text you want highlighted, then try again."
        }
    }
}

/// Picks the text the operator highlighted out of one `WindowReader` report.
public enum WindowSelection {
    private static let invisible = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "\u{FFFC}"))

    /// The one selection in the window, as redaction left it (outer whitespace trimmed). Never a value or label.
    ///
    /// An incomplete report can still yield its selection, though another one may have gone unread.
    public static func selected(in report: WindowReport) throws -> String {
        // A web area repeats a field's selection, so one withheld report taints every other.
        guard !report.elements.contains(where: isWithheld) else { throw WindowSelectionError.withheld }

        let window = report.elements.first { $0.parentID == nil }?.frame
        let selections = report.elements
            .filter { isVisible($0.frame, in: window) }
            .map(\.selectedText)
            .filter { !$0.unicodeScalars.allSatisfy(invisible.contains) }

        // Reports carry no truncation flag. Clipping appends "…", so any such ending is refused.
        guard !selections.contains(where: { $0.hasSuffix("…") }) else { throw WindowSelectionError.shortened }
        guard let selection = selections.first else {
            if report.webContentMissing { throw WindowSelectionError.webContentMissing }
            throw report.truncated ? WindowSelectionError.incompleteRead : .noSelection
        }
        guard selections.allSatisfy({ $0 == selection }) else { throw WindowSelectionError.conflicting }
        return selection
    }

    private static func isWithheld(_ element: ObservedElement) -> Bool {
        element.selectionRedacted
            || !element.selectedText.isEmpty
                && (element.role.contains("Secure") || element.subrole.contains("Secure"))
    }

    /// An unknown frame counts as visible, because some apps report none.
    private static func isVisible(_ frame: CGRect?, in window: CGRect?) -> Bool {
        guard let frame else { return true }
        guard !frame.isEmpty else { return false }
        guard let window, !window.isEmpty else { return true }
        return frame.intersects(window)
    }
}
