import Foundation
import ApplicationServices
import VolaireCore

/// The only AX writer. The sole constructor spawns a fresh copy of this
/// executable. No user, request or model can supply a PID or external window.
actor PracticeAX: Surface {
    private let child: Process
    private let document = UUID()
    private var original: [String: AXUIElement]?

    private init(testFocus: Bool) throws {
        guard AXIsProcessTrusted() else { throw Failure.noPermission }
        guard let executable = Bundle.main.executableURL else { throw Failure.missingWindow }
        let child = Process()
        child.executableURL = executable
        child.arguments = [testFocus ? "--practice-focus-test" : "--practice-window", document.uuidString]
        try child.run()
        self.child = child
    }

    static func launch(testFocus: Bool = false) async throws -> (PracticeAX, Snapshot) {
        let target = try PracticeAX(testFocus: testFocus)
        do {
            for _ in 0..<50 {
                try Task.checkCancellation()
                if let state = try? await target.read() { return (target, state) }
                try await Task.sleep(for: .milliseconds(65))
            }
            throw Failure.missingWindow
        } catch {
            await target.close()
            throw error
        }
    }

    func close() { if child.isRunning { child.terminate() } }

    private func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func capture(preflight: Lease? = nil) throws -> (Snapshot, [String: AXUIElement]) {
        guard child.isRunning else { throw Failure.missingWindow }
        let app = AXUIElementCreateApplication(child.processIdentifier)
        guard let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement], windows.count == 1,
              let window = windows.first, attr(window, kAXIdentifierAttribute) as? String == document.uuidString,
              let elements = attr(window, kAXChildrenAttribute) as? [AXUIElement] else {
            throw Failure.missingWindow
        }
        var bindings: [String: AXUIElement] = [:]
        var byIdentifier: [String: [AXUIElement]] = [:]
        for element in elements {
            try preflight?.check()
            if let id = attr(element, kAXIdentifierAttribute) as? String {
                byIdentifier[id, default: []].append(element)
            }
        }
        var state = Snapshot(document: document, controls: Practice.initial)
        for index in state.controls.indices {
            try preflight?.check()
            let field = state.controls[index]
            let key = document.uuidString + "." + field.id
            guard let found = byIdentifier[key], found.count == 1, let live = found.first,
                  attr(live, kAXRoleAttribute) as? String == kAXTextFieldRole,
                  attr(live, kAXEnabledAttribute) as? Bool == true,
                  let text = attr(live, kAXValueAttribute) as? String else { throw Failure.readingFailed }
            if preflight != nil, attr(live, kAXFocusedAttribute) as? Bool != false { throw Failure.editing }
            if let old = original?[field.id], !CFEqual(old, live) { throw Failure.stale }
            state.controls[index].value = text
            bindings[field.id] = live
        }
        if original == nil { original = bindings }
        return (state, bindings)
    }

    func read() throws -> Snapshot { try capture().0 }

    func set(_ edit: Edit, expecting: Snapshot, lease: Lease) throws {
        try lease.check()
        _ = try expecting.applying(edit)
        let (current, fields) = try capture(preflight: lease)
        guard current == expecting, let target = fields[edit.id] else { throw Failure.stale }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue, child.isRunning,
              attr(target, kAXFocusedAttribute) as? Bool == false,
              attr(target, kAXValueAttribute) as? String == expecting.value(edit.id) else {
            throw Failure.stale
        }
        try lease.check()
        let status = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, edit.value as CFString)
        guard status == .success else { throw Failure.uncertain }
    }
}
