import AppKit
import ApplicationServices
import VolaireCore
import Security

/// Only expose live references inside the document actor. Never use
/// inspector indices, supplied PIDs, titles or coordinates as handles.
struct NativeControl: Equatable {
    let ref: AXUIElement
    init(_ element: AXUIElement) {
        ref = element
        AXUIElementSetMessagingTimeout(element, 0.3)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.ref, rhs.ref) }

    func attribute(_ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, key as CFString, &value) == .success else { return nil }
        return value
    }

    func element(_ key: String) -> Self? {
        guard let value = attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return Self(unsafeDowncast(value, to: AXUIElement.self))
    }

    func list(_ key: String) -> [Self]? {
        (attribute(key) as? [AXUIElement])?.map(Self.init)
    }

    var children: [Self] { list(kAXChildrenAttribute) ?? [] }
    var role: String { attribute(kAXRoleAttribute) as? String ?? "" }
    var label: String { attribute(kAXDescriptionAttribute) as? String ?? "" }
    var value: String? { attribute(kAXValueAttribute) as? String }
    var selected: Bool { attribute(kAXSelectedAttribute) as? Bool == true }
    var range: NSRange? {
        var range = CFRange()
        guard let value = attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    var frame: CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let position = attribute(kAXPositionAttribute), let size = attribute(kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// macOS can give an initially untitled document a file URL within
    /// seconds. A failed query is never evidence that it is untitled.
    func documentURL() throws -> URL? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(ref, kAXDocumentAttribute as CFString, &value) {
        case .noValue, .attributeUnsupported: return nil
        case .success:
            guard let text = value as? String else { throw Failure.readingFailed }
            if text.isEmpty { return nil }
            guard let url = URL(string: text), url.isFileURL, url.path.hasPrefix("/"),
                  url.host?.isEmpty != false, url.query == nil, url.fragment == nil else { throw Failure.readingFailed }
            return url
        default: throw Failure.readingFailed
        }
    }

    func matches(_ expected: URL?) -> Bool {
        do { return try documentURL() == expected } catch { return false }
    }

    static func verified(_ pid: pid_t, requirement text: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    func writable(_ key: String) -> Bool {
        var allowed = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(ref, key as CFString, &allowed) == .success && allowed.boolValue
    }

    func matching(_ roles: Set<String>, depth: Int, limit: Int = 160) throws -> [Self] {
        var results = [Self](), seen = Set<AXUIElement>()
        func visit(_ node: Self, _ levels: Int) throws {
            guard seen.insert(node.ref).inserted else { return }
            guard seen.count <= limit else { throw Failure.readingFailed }
            if roles.contains(node.role) { results.append(node); return }
            guard levels > 0 else { return }
            for child in node.children { try visit(child, levels - 1) }
        }
        try visit(self, depth)
        return results
    }
}
