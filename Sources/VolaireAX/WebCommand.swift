import CoreGraphics
import Foundation

/// Reads one short English command against one page's visible controls, without a model.
/// A command is a verb and a control's whole label, then optionally "in" and the app name.
///
/// `allowsSequence` and `allowsAutomatic` stay false for web controls and are not
/// consulted. A match is a proposal for review and neither approves nor performs anything.
public enum WebCommand {
    public enum Problem: Error, Equatable, LocalizedError {
        case unread, negated, compound, page, incomplete, missing, browserControl
        case ambiguous, restricted, unavailable, wrongVerb, unknownState, alreadySet

        public var errorDescription: String? {
            switch self {
            case .unread: "Use one command and the control’s full name, such as “Turn on Captions” or “Open Release notes”."
            case .negated: "There may be a cancellation or a negation. Describe only the change you want."
            case .compound: "Ask for one website control at a time."
            case .page: "Show one web page in a standard window. Pages with embedded pages aren’t supported."
            case .incomplete: "Only part of this page was readable. Large pages can exceed the read limit. Try a smaller view or review the control manually."
            case .missing: "No control on this page has that exact name. Check its full name and read the page again."
            case .browserControl: "That control belongs to the browser, not the page."
            case .ambiguous: "More than one item matches that name, so the control can’t be chosen safely."
            case .restricted: "This control’s name suggests a sensitive or lasting effect. Use it directly on the page."
            case .unavailable: "That control is disabled, hidden, covered or in a sensitive part of the page."
            case .wrongVerb: "That action doesn’t fit this control. Use “turn on” or “turn off” for checkboxes, “select” for radio buttons, “press” for buttons and “open” for links."
            case .unknownState: "The control’s current state is unclear. Read the page again."
            case .alreadySet: "The control is already set that way."
            }
        }
    }

    private struct Command: Sendable {
        let words: String
        let roles: Set<String>
        /// The state asked of a checkbox.
        var checks: Bool?
    }

    // No command is a prefix of another, so at most one reads any goal.
    private static let commands = [
        Command(words: "turn on ", roles: ["AXCheckBox"], checks: true),
        Command(words: "turn off ", roles: ["AXCheckBox"], checks: false),
        Command(words: "switch on ", roles: ["AXCheckBox"], checks: true),
        Command(words: "switch off ", roles: ["AXCheckBox"], checks: false),
        Command(words: "enable ", roles: ["AXCheckBox"], checks: true),
        Command(words: "disable ", roles: ["AXCheckBox"], checks: false),
        Command(words: "check ", roles: ["AXCheckBox"], checks: true),
        Command(words: "uncheck ", roles: ["AXCheckBox"], checks: false),
        Command(words: "select ", roles: ["AXRadioButton"]),
        Command(words: "press ", roles: ["AXButton", "AXDisclosureTriangle"]),
        Command(words: "click ", roles: ["AXButton", "AXDisclosureTriangle", "AXLink"]),
        Command(words: "open ", roles: ["AXLink"])
    ]

    public static func resolve(goal: String, in frame: WorkspaceFrame) throws -> WindowDecision {
        let (command, name) = try parse(goal)
        let page = try Page(frame)

        let app = SequencePrompt.key(page.report.appName)
        func named(in rows: [ObservedElement]) -> Set<String> {
            Set(rows.map { SequencePrompt.key($0.label) }.filter { label in
                !label.isEmpty && [label, label + " in " + app].contains { name == $0 || name == $0 + "." }
            })
        }
        let labels = named(in: page.content)
        guard let label = labels.first else {
            throw named(in: page.chrome).isEmpty ? Problem.missing : .browserControl
        }
        guard labels.count == 1 else { throw Problem.ambiguous }

        let row = try page.control(label)
        // The folded name is checked too, so full-width letters can't hide a word.
        guard AutomaticControls.permittedLabel(row.label), AutomaticControls.permittedLabel(label) else {
            throw Problem.restricted
        }
        guard command.roles.contains(row.role) else { throw Problem.wrongVerb }
        guard !page.chrome.contains(where: {
            command.roles.contains($0.role) && SequencePrompt.key($0.label) == label
        }) else { throw Problem.ambiguous }
        guard row.enabled, !row.redacted, page.isExposed(row) else { throw Problem.unavailable }

        let verb = try verb(for: row, command: command)
        let targets = frame.targets.filter {
            $0.app == page.report.appName && $0.window == page.report.windowTitle &&
                $0.role == row.role && SequencePrompt.key($0.label) == label
        }
        guard targets.count <= 1 else { throw Problem.ambiguous }
        guard let target = targets.first, target.verbs.contains(verb) else { throw Problem.unavailable }
        guard target.label == row.label, target.value == row.value,
              frame.controls.filter({ $0.id == target.id }).count == 1 else { throw Problem.unknownState }
        return .act(target.id, verb, "")
    }

    private static func parse(_ goal: String) throws -> (command: Command, name: String) {
        try WindowPrompt.check(goal, limit: 500)
        let text = SequencePrompt.key(goal)
        guard !ProposalPolicy.needsClarification(text) else { throw Problem.negated }
        // Refused even if a label reads the same way: the operator may have meant two steps.
        guard !isCompound(text) else { throw Problem.compound }
        guard let command = commands.first(where: { text.hasPrefix($0.words) }) else { throw Problem.unread }
        return (command, String(text.dropFirst(command.words.count)))
    }

    private static func isCompound(_ text: String) -> Bool {
        let words = text.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
        if words.contains("then") { return true }
        var clauses = text.split { ",;.:&+/".contains($0) }.map(String.init)
        for joiner in [" and ", " or "] {
            clauses = clauses.flatMap { $0.components(separatedBy: joiner) }
        }
        return clauses.dropFirst().contains { clause in
            let clause = clause.trimmingCharacters(in: .whitespaces)
            return commands.contains { clause.hasPrefix($0.words) }
        }
    }

    private static func verb(for row: ObservedElement, command: Command) throws -> WindowVerb {
        let on: Bool? = switch row.value {
        case "0", "false": false
        case "1", "true": true
        default: nil
        }
        switch row.role {
        case "AXCheckBox":
            guard let on, let wanted = command.checks else { throw Problem.unknownState }
            guard on != wanted else { throw Problem.alreadySet }
            return .toggle
        case "AXRadioButton":
            guard let on else { throw Problem.unknownState }
            guard !on else { throw Problem.alreadySet }
            // A radio that is off by value but selected is mid-change or misreported.
            guard !row.selected else { throw Problem.unknownState }
            return .select
        case "AXDisclosureTriangle":
            guard on != nil || row.value.isEmpty else { throw Problem.unknownState }
            return .press
        default:
            return .press
        }
    }

    /// One complete, standard window that holds exactly one web area.
    private struct Page {
        private static let modalRoles: Set<String> = ["AXSheet", "AXDialog", "AXDrawer"]
        private static let dialogSubroles: Set<String> = ["AXApplicationDialog", "AXApplicationAlertDialog"]
        private static let passiveRoles: Set<String> = ["AXStaticText", "AXHeading", "AXImage", "AXGroup"]
        private static let ambientActions: Set<String> = ["AXShowMenu", "AXScrollToVisible"]

        let report: WindowReport
        /// Rows under the web area, and every other row except the web area itself.
        let content, chrome: [ObservedElement]
        private let windowFrame: CGRect
        private let ancestry: [Int: [ObservedElement]]

        init(_ frame: WorkspaceFrame) throws {
            guard frame.windows.count == 1, let report = frame.windows.first else { throw Problem.page }
            guard !report.truncated, !report.webContentMissing else { throw Problem.incomplete }
            guard let root = report.elements.first, root.role == "AXWindow", root.subrole == "AXStandardWindow",
                  root.parentID == nil, let windowFrame = root.frame, Self.isMeasured(windowFrame),
                  !report.elements.contains(where: { Self.modalRoles.contains($0.role) }) else { throw Problem.page }
            let areas = report.elements.filter { $0.role == "AXWebArea" }
            guard areas.count == 1, let area = areas.first else { throw Problem.page }

            // Reports are preorder, so a parent that has not been seen means a broken tree.
            var rows = [root.id: root]
            var ancestry: [Int: [ObservedElement]] = [root.id: []]
            for row in report.elements.dropFirst() {
                guard let id = row.parentID, let parent = rows[id], let above = ancestry[id],
                      rows.updateValue(row, forKey: row.id) == nil else { throw Problem.incomplete }
                ancestry[row.id] = [parent] + above
            }
            let inside = Set(report.elements.map(\.id).filter { id in
                ancestry[id]?.contains { $0.id == area.id } == true
            })
            self.report = report
            self.windowFrame = windowFrame
            self.ancestry = ancestry
            content = report.elements.filter { inside.contains($0.id) }
            chrome = report.elements.filter { !inside.contains($0.id) && $0.id != area.id }
        }

        /// The only item with this name. Text or a wrapper that merely repeats the name of
        /// the control it holds, or that holds it, is the same item. Disabled twins are not.
        func control(_ label: String) throws -> ObservedElement {
            let rows = content.filter { SequencePrompt.key($0.label) == label }
            let controls = rows.filter { !isPassive($0) }
            guard controls.count <= 1 else { throw Problem.ambiguous }
            guard let control = controls.first else { throw Problem.missing }
            guard rows.allSatisfy({ $0.id == control.id || contains($0, control) || contains(control, $0) }) else {
                throw Problem.ambiguous
            }
            return control
        }

        /// Visible through every scroll area, not under a dialog, and not in a sensitive context.
        func isExposed(_ row: ObservedElement) -> Bool {
            let ancestors = ancestry[row.id] ?? []
            guard !ancestors.contains(where: {
                Redaction.fieldRoles.contains($0.role) || $0.value == Redaction.withheld ||
                    ($0.role != "AXWindow" && Redaction.shouldWithholdValue(context: [$0.label]))
            }), let frame = row.frame, Self.isMeasured(frame) else { return false }

            var shown = frame.intersection(windowFrame)
            for clip in ancestors where ["AXWebArea", "AXScrollArea"].contains(clip.role) {
                guard let area = clip.frame, Self.isMeasured(area) else { return false }
                shown = shown.intersection(area)
            }
            // The same smallest extent as `Affordance`, which leaves out visually hidden elements.
            guard !shown.isNull, shown.width >= 2, shown.height >= 2 else { return false }
            return !content.contains { dialog in
                Self.dialogSubroles.contains(dialog.subrole) && !contains(dialog, row) &&
                    dialog.frame.map { $0.intersects(shown) } != false
            }
        }

        private func contains(_ outer: ObservedElement, _ inner: ObservedElement) -> Bool {
            ancestry[inner.id]?.contains { $0.id == outer.id } == true
        }

        private func isPassive(_ row: ObservedElement) -> Bool {
            Self.passiveRoles.contains(row.role) && !row.editable && row.actions.allSatisfy(Self.ambientActions.contains)
        }

        private static func isMeasured(_ rect: CGRect) -> Bool {
            [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite) &&
                !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
        }
    }
}
