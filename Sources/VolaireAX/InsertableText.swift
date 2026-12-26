import Foundation

/// One string a row may offer as source text. Candidates come in the order they should be offered.
public struct InsertableText: Sendable, Identifiable, Equatable {
    public enum Field: String, Sendable {
        case selection = "Selection"
        case value = "Value"
        case label = "Label"
    }

    public let field: Field
    public let text: String
    public var id: Field { field }

    public static func candidates(for element: ObservedElement) -> [InsertableText] {
        // A selection that can't be shown must not be swapped for the whole field or document.
        guard !element.role.contains("Secure"), !element.subrole.contains("Secure"),
            !element.selectionRedacted, element.selectedText != "…"
        else { return [] }
        return [
            (Field.selection, element.selectedText, false),
            (Field.value, element.value, element.valueRedacted),
            (Field.label, element.label, element.labelRedacted),
        ].compactMap { field, text, redacted in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // A lone "…" is what is left when clipping dropped everything.
            guard !redacted, !trimmed.isEmpty, trimmed != "…" else { return nil }
            return InsertableText(field: field, text: text)
        }
    }
}
