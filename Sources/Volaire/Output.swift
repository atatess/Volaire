import AppKit
import VolaireCore

enum Destination: String, CaseIterable, Sendable {
    case keynote, textEdit
    var label: String { self == .keynote ? "Keynote" : "TextEdit" }

    func connect() async throws -> any Surface {
        switch self {
        case .keynote: try await KeynoteDocument.connect()
        case .textEdit: try await TextDocument.connect()
        }
    }
}

/// Keep the draft and external document separate. A model may only propose
/// edits to the draft. The Mac derives the destination edits from its fields.
struct OutputPreview: Sendable {
    let destination: Destination
    let draft: Snapshot
    let proposal: Proposal
    let protected: [String]
}

enum OutputError: Error, LocalizedError {
    case manual, unchanged, disconnected, incomplete, changedSource
    case partial, mixedClaim, newSource
    var errorDescription: String? {
        switch self {
        case .manual: "The text in the destination changed. Volaire left it in place."
        case .partial: "The previous write did not finish. Check the document for partial changes. Disconnect and start with a new document to send again."
        case .mixedClaim: "The explanation or credit changed in Keynote. To avoid mixing claims and sources, start with a new document."
        case .newSource: "This document has manual changes from a different source. Disconnect and use a fresh document."
        case .unchanged: "The destination already has these values."
        case .disconnected: "The connected document changed. Check it, then disconnect and start with a new document."
        case .incomplete: "Check the slide fields. A complete draft is required."
        case .changedSource: "The source has changed. Draft from the new text before sending."
        }
    }
}

struct OutputConnection {
    let destination: Destination
    let surface: any Surface
    private(set) var confirmed: Snapshot
    var writtenSource: String?
    var interrupted = false

    func preview(draft: Snapshot, current: Snapshot, source: String? = nil) throws -> OutputPreview {
        guard !interrupted else { throw OutputError.partial }
        guard current.document == confirmed.document,
              current.controls.map(\.id) == confirmed.controls.map(\.id) else { throw OutputError.disconnected }
        // Enrollment requires an untitled window. Its first file assignment
        // needs a fresh review, even if it happens before the first write.
        guard current.fileURL == confirmed.fileURL ||
              (confirmed.fileURL == nil && (writtenSource != nil || current.controls == confirmed.controls))
        else { throw OutputError.disconnected }
        let manual = current.controls.filter { confirmed.value($0.id) != $0.value }
        let keep = Set(manual.map(\.id))
        if let writtenSource, let source, source != writtenSource,
           !keep.isDisjoint(with: ["title", "body", "credit"]) { throw OutputError.newSource }
        guard Practice.initial.allSatisfy({ !draft.value($0.id).isEmpty }) else { throw OutputError.incomplete }
        let title = draft.value("title"), metric = draft.value("metric"), detail = draft.value("detail")
        let credit = draft.value("credit")
        let changes: [Edit]
        switch destination {
        case .keynote:
            // Avoid repeating a standalone figure already present in the sentence.
            // A substring of a different measurement is not the same figure.
            let figure = #"(?<![\p{L}\p{N}.,+\-−])"# + NSRegularExpression.escapedPattern(for: metric)
                + #"(?![\p{L}\p{N}]|[.,]\d)"#
            let included = detail.range(of: figure, options: .regularExpression) != nil
            let explanation = metric == "Key point" || included ? detail
                : detail.first?.isLowercase == true ? "\(metric) \(detail)" : "\(metric)  ·  \(detail)"
            let spacing = draft.value("layout") == "split" ? "spaced" : "stacked"
            changes = [Edit("title", title), Edit("body", explanation), Edit("credit", credit), Edit("spacing", spacing)]
        case .textEdit:
            let text = [title, metric == "Key point" ? "" : metric, detail, credit]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            changes = [Edit("text", text)]
        }
        let allowed = changes.filter { !keep.contains($0.id) }
        guard !allowed.isEmpty else { throw OutputError.manual }
        let plan = try Proposal(before: current, edits: allowed, pins: keep)
        if !keep.isDisjoint(with: ["body", "credit"]),
           plan.edits.contains(where: { ["title", "body", "credit"].contains($0.id) }) {
            throw OutputError.mixedClaim
        }
        guard !plan.edits.isEmpty else { throw keep.isEmpty ? OutputError.unchanged : OutputError.manual }
        return OutputPreview(destination: destination, draft: draft, proposal: plan, protected: manual.map(\.label))
    }

    mutating func record(_ receipt: Receipt) {
        // Never adopt unrelated manual changes as our own. For example,
        // a manually renamed title must stay protected on the *next* revision.
        guard receipt.snapshot.document == confirmed.document,
              let i = confirmed.controls.firstIndex(where: { $0.id == receipt.edit.id }) else { return }
        confirmed.controls[i].value = receipt.edit.value
        recordLocation(receipt.snapshot)
    }

    mutating func recordLocation(_ state: Snapshot) {
        if state.document == confirmed.document, confirmed.fileURL == nil, let url = state.fileURL {
            confirmed = Snapshot(document: confirmed.document, controls: confirmed.controls, fileURL: url)
        }
    }
}
