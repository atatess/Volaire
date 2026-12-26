import CoreGraphics
import Foundation

/// One kind of change the operator can review and approve for one element.
public enum WindowVerb: String, CaseIterable, Codable, Sendable {
    case press, replace, increment, decrement, select, toggle
}

/// Decides which verbs a live element can be offered, from its accessibility metadata alone.
///
/// No app, route, task or command wording takes part. A role, subrole or state that is not
/// recognized yields nothing. Offering a verb neither approves it nor proves it will work.
enum Affordance {
    /// Roles that take a plain press, each only without a subrole unless listed in `verbs`.
    private static let pressRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuButton", "AXMenuItem", "AXPopUpButton", "AXDisclosureTriangle",
    ]
    private static let numericRoles: Set<String> = ["AXSlider", "AXIncrementor", "AXLevelIndicator"]
    /// The smallest visible width and height, which leaves out 1 point visually hidden elements.
    private static let minimumExtent: CGFloat = 2

    /// - Parameters:
    ///   - raw: The unredacted attributes of the element.
    ///   - observed: The report row made from `raw`.
    ///   - window: The window's frame. `nil` means visibility is unknown, so nothing is offered.
    /// - Returns: Verbs in `WindowVerb.allCases` order, empty when the element must not be acted on.
    static func verbs(for raw: RawElement, observed: ObservedElement, in window: CGRect?) -> [WindowVerb] {
        guard isReadable(raw, observed), isVisible(raw.frame, in: window) else { return [] }
        let named = isName(observed.label)
        let pressable = named && raw.actions.contains("AXPress")

        switch (raw.role, raw.subrole) {
        case (let role, "") where pressRoles.contains(role):
            return pressable ? [.press] : []
        case ("AXButton", "AXSortButton"), ("AXButton", "AXToggle"):
            return pressable ? [.press] : []

        case ("AXCheckBox", ""), ("AXCheckBox", "AXSwitch"), ("AXCheckBox", "AXToggle"):
            return pressable && state(raw, observed) != nil ? [.toggle] : []

        case ("AXRadioButton", ""), ("AXRadioButton", "AXSegment"):
            // Pressing a radio button that is already on changes nothing.
            return pressable && state(raw, observed) == .off ? [.select] : []
        case ("AXRadioButton", "AXTabButton"):
            guard pressable else { return [] }
            return switch state(raw, observed) {
            case .off: [.select]
            case .on, .mixed: []
            // A tab is still a named control when it reports no state at all.
            case nil: raw.value.isEmpty ? [.press] : []
            }

        case (let role, "") where numericRoles.contains(role):
            guard named, isExact(raw, observed), let number = Double(raw.value), number.isFinite else { return [] }
            var verbs: [WindowVerb] = []
            if raw.actions.contains("AXIncrement") { verbs.append(.increment) }
            if raw.actions.contains("AXDecrement") { verbs.append(.decrement) }
            return verbs

        case ("AXTextField", ""), ("AXTextField", "AXSearchField"):
            return named && isReplaceable(raw, observed) ? [.replace] : []
        case ("AXTextArea", ""):
            // A document view often has no label at all.
            return isReplaceable(raw, observed) ? [.replace] : []

        default:
            // Includes combo boxes, window chrome, scroll bar arrows, rows, cells and containers.
            return []
        }
    }

    /// Every attribute was read, the element is enabled, and nothing about it is sensitive.
    private static func isReadable(_ raw: RawElement, _ observed: ObservedElement) -> Bool {
        !raw.readFailed && raw.enabled && observed.enabled
            && raw.role == observed.role && raw.subrole == observed.subrole
            && !Redaction.isSecure(role: raw.role, subrole: raw.subrole, protected: raw.protected)
            && !observed.redacted
            // Applies to every role: a control named for a secret can reveal or copy one.
            && !Redaction.shouldWithholdValue(context: [
                raw.title, raw.description, raw.titleElementText, raw.placeholder, raw.help, raw.identifier,
            ])
    }

    private static func isVisible(_ frame: CGRect?, in window: CGRect?) -> Bool {
        guard let frame, let window, isMeasured(frame), isMeasured(window) else { return false }
        let shown = frame.intersection(window)
        return !shown.isNull && shown.width >= minimumExtent && shown.height >= minimumExtent
    }

    private static func isMeasured(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite)
            && !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
    }

    /// False for a label with nothing the operator could see.
    private static func isName(_ label: String) -> Bool {
        let invisible = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        // A lone "…" is what is left when clipping dropped everything.
        return label != "…" && label.unicodeScalars.contains { !invisible.contains($0) }
    }

    /// The report shows the whole value, scalar for scalar. Clipping, trimming and redaction all fail this.
    private static func isExact(_ raw: RawElement, _ observed: ObservedElement) -> Bool {
        !raw.valueWasCut && !observed.valueRedacted
            && raw.value.unicodeScalars.elementsEqual(observed.value.unicodeScalars)
    }

    private enum SwitchState {
        case off, on, mixed
    }

    /// `nil` when the value does not say whether the control is on.
    private static func state(_ raw: RawElement, _ observed: ObservedElement) -> SwitchState? {
        guard isExact(raw, observed) else { return nil }
        return switch raw.value {
        case "0", "false": .off
        case "1", "true": .on
        case "2": .mixed
        default: nil
        }
    }

    private static func isReplaceable(_ raw: RawElement, _ observed: ObservedElement) -> Bool {
        raw.editable && observed.editable && isExact(raw, observed)
            && raw.value.unicodeScalars.count <= ReadLimits().maxValue
    }
}
