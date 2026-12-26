import ApplicationServices
import Foundation

/// Separates an attribute an element simply lacks from a read that went wrong.
enum AXOutcome: Equatable {
    case value, absent, unanswered, failed

    init(_ status: AXError) {
        switch status {
        case .success: self = .value
        case .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported: self = .absent
        case .cannotComplete: self = .unanswered
        default: self = .failed
        }
    }
}

/// Read-only adapter over the macOS accessibility API. Confined to one traversal.
///
/// Only `AXUIElementCopy*`, `IsAttributeSettable` and the client-side messaging timeout are used.
/// `AXURL` and `AXDocument` are never requested.
struct AXTreeSource: TreeSource {
    let limits: ReadLimits
    let focusedElement: AXUIElement?
    let systemTextEdit: Bool
    var requireEnabledState = false

    private static let protectedAttribute = "AXContainsProtectedContent"

    private struct Unanswered: Error {}
    private struct Unreadable: Error {}

    func read(_ node: AXUIElement) -> NodeReading<AXUIElement> {
        read(node, insidePage: false)
    }

    func read(_ node: AXUIElement, insidePage: Bool) -> NodeReading<AXUIElement> {
        do {
            return try inspect(node, insidePage: insidePage)
        } catch is Unreadable {
            return .unreadable
        } catch {
            return .timedOut
        }
    }

    private func inspect(_ node: AXUIElement, insidePage: Bool) throws -> NodeReading<AXUIElement> {
        AXUIElementSetMessagingTimeout(node, limits.messagingTimeout)

        // Decide whether the element is secure before asking for any content.
        guard let identity = try identity(of: node) else { return try toolbarButton(node) }
        if Redaction.isSecure(role: identity.role, subrole: identity.subrole, protected: identity.protected) {
            return .secure
        }

        var raw = RawElement(role: identity.role, subrole: identity.subrole)
        let attributes = [
            kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
            kAXIdentifierAttribute, kAXEnabledAttribute, kAXSelectedAttribute, kAXFocusedAttribute,
            kAXPositionAttribute, kAXSizeAttribute, kAXNumberOfCharactersAttribute,
        ]
        let (values, failed) = try copy(attributes, of: node)
        // System TextEdit on macOS 27 advertises AXDescription but returns
        // kAXErrorFailure for its document view. No other descriptor, app
        // or role gets this exception. Identity and redaction still apply.
        let documentView = systemTextEdit && raw.role == kAXTextAreaRole
            && string(values[4]) == "First Text View"
        raw.readFailed = failed.prefix(5).enumerated().contains { index, error in
            error && !(documentView && index == 1)
        }
        raw.title = string(values[0])
        raw.description = string(values[1])
        raw.placeholder = string(values[2])
        raw.help = string(values[3])
        raw.identifier = string(values[4])
        raw.enabled = (values[5] as? Bool) ?? !requireEnabledState
        raw.selected = (values[6] as? Bool) ?? false
        raw.focused = (values[7] as? Bool) ?? false
        if let focusedElement, CFEqual(focusedElement, node) { raw.focused = true }
        raw.frame = frame(position: values[8], size: values[9])

        let isText = Redaction.textRoles.contains(raw.role)
        if isText || (raw.title.isEmpty && raw.description.isEmpty) {
            raw.titleElementText = try titleElementText(of: node, failed: &raw.readFailed)
        }
        try readValue(of: node, characterCount: values[10] as? Int, into: &raw)
        if isText || raw.role == "AXWebArea" || raw.role == "AXStaticText" {
            raw.selectedText = string(try attribute(kAXSelectedTextAttribute, of: node, failed: &raw.readFailed))
        }
        if Redaction.fieldRoles.contains(raw.role) {
            var settable = DarwinBoolean(false)
            let status = AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable)
            try check(status)
            if AXOutcome(status) == .failed { raw.readFailed = true }
            raw.editable = status == .success && settable.boolValue
        }

        var names: CFArray?
        try check(AXUIElementCopyActionNames(node, &names))
        raw.actions = (names as? [String]) ?? []

        let children = try elements(kAXChildrenAttribute, of: node,
                                    limit: limits.childLimit(role: raw.role, insidePage: insidePage))
        raw.hasChildren = !children.items.isEmpty || children.omitted
        let selectedChildren = try elements(kAXSelectedChildrenAttribute, of: node)
        return .element(
            raw, children: children.items, selectedChildren: selectedChildren.items,
            omittedChildren: children.omitted)
    }

    /// Some SwiftUI toolbar items advertise AXSubrole but fail that one
    /// query. Independently establish a leaf button, its direct toolbar
    /// parent and a press. Never read a value, children, selection or title
    /// element here. No fallback for text roles or protection failures.
    private func toolbarButton(_ node: AXUIElement) throws -> NodeReading<AXUIElement> {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, Self.protectedAttribute,
                     kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute]
        var response: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &response)
        try check(status)
        guard status == .success, let values = response as? [CFTypeRef], values.count == names.count,
              values[0] as? String == kAXButtonRole, axError(values[1]) == .failure,
              values[2] as? Bool == false || axError(values[2]).map(AXOutcome.init) == .absent,
              let enabled = values[3] as? Bool,
              let bounds = frame(position: values[4], size: values[5]),
              let parent = try WindowReader.element(kAXParentAttribute, of: node),
              let toolbar = try identity(of: parent), toolbar.role == kAXToolbarRole,
              !Redaction.isSecure(role: toolbar.role, subrole: toolbar.subrole, protected: toolbar.protected)
        else { return .unreadable }
        var count = 0
        let children = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count)
        try check(children)
        guard (children == .success && count == 0) || AXOutcome(children) == .absent else { return .unreadable }
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(node, &namesRef) == .success,
              (namesRef as? [String])?.contains(kAXPressAction) == true else { return .unreadable }
        let (metadata, failed) = try copy([kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute], of: node)
        let labels = metadata.map(string)
        guard !failed.contains(true), !labels[0].isEmpty,
              !Redaction.shouldWithholdValue(context: labels) else { return .unreadable }
        var raw = RawElement(role: kAXButtonRole, description: labels[0], help: labels[1], identifier: labels[2],
                             enabled: enabled, actions: [kAXPressAction], frame: bounds)
        raw.toolbarMetadataOnly = true
        return .element(raw, children: [], selectedChildren: [], omittedChildren: false)
    }

    /// `nil` when the role or secure status cannot be established, so the caller fails closed.
    private func identity(of node: AXUIElement) throws -> (role: String, subrole: String, protected: Bool)? {
        var result: CFArray?
        let names = [kAXRoleAttribute, kAXSubroleAttribute, Self.protectedAttribute]
        let status = AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &result)
        try check(status)
        guard status == .success, let values = result as? [CFTypeRef], values.count == names.count,
            let role = values[0] as? String
        else { return nil }

        // Subrole and protection may be legitimately absent. Any other failure could hide a secure field.
        for value in values.dropFirst() {
            if let error = axError(value), AXOutcome(error) != .absent { return nil }
        }
        return (role, values[1] as? String ?? "", values[2] as? Bool ?? false)
    }

    private func titleElementText(of node: AXUIElement, failed: inout Bool) throws -> String {
        guard let reference = try attribute(kAXTitleUIElementAttribute, of: node, failed: &failed),
            CFGetTypeID(reference) == AXUIElementGetTypeID()
        else { return "" }
        let title = unsafeDowncast(reference, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(title, limits.messagingTimeout)
        guard let identity = try identity(of: title) else {
            failed = true
            return ""
        }
        if Redaction.isSecure(role: identity.role, subrole: identity.subrole, protected: identity.protected) {
            return ""
        }
        let text = string(try attribute(kAXValueAttribute, of: title, failed: &failed))
        return text.isEmpty ? string(try attribute(kAXTitleAttribute, of: title, failed: &failed)) : text
    }

    private func readValue(of node: AXUIElement, characterCount: Int?, into raw: inout RawElement) throws {
        let cap = limits.maxValue * 4
        if let characterCount, characterCount > cap {
            // Ask only for the start of long documents.
            var range = CFRange(location: 0, length: cap)
            guard let parameter = AXValueCreate(.cfRange, &range) else { return }
            var result: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(
                node, kAXStringForRangeParameterizedAttribute as CFString, parameter, &result)
            try check(status)
            if AXOutcome(status) == .failed { raw.readFailed = true }
            raw.value = string(result)
            raw.valueWasCut = true
        } else {
            raw.value = string(try attribute(kAXValueAttribute, of: node, failed: &raw.readFailed))
        }
    }

    /// `nil` for an absent attribute. Sets `failed` when the read went wrong instead.
    private func attribute(_ name: String, of node: AXUIElement, failed: inout Bool) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(node, name as CFString, &value)
        try check(status)
        if AXOutcome(status) == .failed { failed = true }
        return status == .success ? value : nil
    }

    private func copy(_ names: [String], of node: AXUIElement) throws -> (values: [CFTypeRef?], failed: [Bool]) {
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &result)
        try check(status)
        guard status == .success, let values = result as? [CFTypeRef], values.count == names.count else {
            throw Unreadable()
        }
        return (
            values.map { axError($0) == nil ? $0 : nil },
            values.map { value in axError(value).map { AXOutcome($0) != .absent } ?? false })
    }

    /// `omitted` means the list is longer than the limit or could not be read.
    private func elements(_ name: String, of node: AXUIElement, limit: Int? = nil) throws -> (items: [AXUIElement], omitted: Bool) {
        let limit = limit ?? limits.maxChildren
        var count: CFIndex = 0
        let status = AXUIElementGetAttributeValueCount(node, name as CFString, &count)
        try check(status)
        guard status == .success else { return ([], AXOutcome(status) != .absent) }
        guard count > 0 else { return ([], false) }
        var result: CFArray?
        let copied = AXUIElementCopyAttributeValues(node, name as CFString, 0, min(count, limit), &result)
        try check(copied)
        guard copied == .success, let items = result as? [AXUIElement] else { return ([], true) }
        return (items, count > limit)
    }

    private func check(_ status: AXError) throws {
        if status == .cannotComplete { throw Unanswered() }
    }

    private func axError(_ value: CFTypeRef) -> AXError? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let boxed = unsafeDowncast(value, to: AXValue.self)
        var error = AXError.success
        guard AXValueGetType(boxed) == .axError, AXValueGetValue(boxed, .axError, &error) else { return nil }
        return error
    }

    /// Strings and numbers only. URLs, elements and structured values are ignored.
    private func string(_ value: CFTypeRef?) -> String {
        switch value {
        case let text as String: text
        case let text as NSAttributedString: text.string
        case let number as NSNumber:
            CFGetTypeID(number) == CFBooleanGetTypeID()
                ? (number.boolValue ? "true" : "false") : number.stringValue
        default: ""
        }
    }

    private func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
            CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
            AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}
