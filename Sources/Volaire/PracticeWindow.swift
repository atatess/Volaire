import AppKit
import VolaireCore

/// Deliberately isolated native test application. No documents, filesystem
/// commands or IPC edit handlers. All controller observations and writes use AX.
@MainActor
final class PracticeWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let document: UUID
    private var window: NSWindow?
    private var testFocus = false
    private let parent = getppid()

    static func run(document: UUID, testFocus: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = PracticeWindow(document: document)
        delegate.testFocus = testFocus
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    init(document: UUID) { self.document = document }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: NSRect(x: frame.maxX - 420, y: frame.midY - 216, width: 396, height: 432),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = "Volaire · Practice window"
        window.setAccessibilityIdentifier(document.uuidString)
        window.delegate = self
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content

        func label(_ value: String, _ y: CGFloat, heading: Bool = false) {
            let field = NSTextField(labelWithString: value)
            field.frame = NSRect(x: 22, y: y, width: 350, height: 22)
            field.font = .systemFont(ofSize: heading ? 17 : 12, weight: heading ? .semibold : .medium)
            field.textColor = heading ? .labelColor : .secondaryLabelColor
            content.addSubview(field)
        }
        label("Editable slide fields", 387, heading: true)
        label("Edits stay in this disposable window. Return to finish.", 361)
        // The controller must resolve identifiers, independent of tree order.
        var titleField: NSTextField?
        for (index, control) in Practice.initial.shuffled().enumerated() {
            let y = CGFloat(298 - index * 67)
            label(control.id == "layout" ? "Layout (focus or split)" : control.label, y + 25)
            let field = NSTextField(string: control.value)
            field.frame = NSRect(x: 22, y: y, width: 352, height: 26)
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.setAccessibilityIdentifier(document.uuidString + "." + control.id)
            field.setAccessibilityLabel(control.label)
            field.target = self
            field.action = #selector(finish)
            content.addSubview(field)
            if control.id == "title" { titleField = field }
        }
        window.initialFirstResponder = content
        window.orderFrontRegardless()
        window.makeFirstResponder(nil)
        if testFocus {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(titleField)
        }
        let parent = self.parent
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if parent != getppid() { exit(0) }
        }
    }

    @objc private func finish() { window?.makeFirstResponder(nil) }
    func windowDidResignKey(_ notification: Notification) { window?.makeFirstResponder(nil) }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
