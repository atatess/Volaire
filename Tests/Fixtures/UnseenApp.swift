// Standalone AppKit test fixture for accessibility automation. Not part of the Swift package.
//
//   swiftc -swift-version 6 -parse-as-library Tests/Fixtures/UnseenApp.swift -o <binary>
//   <binary> windowTitle fieldLabel toggleLabel buttonLabel outputLabel

import AppKit

@main
struct UnseenApp {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 5 else {
            let usage = "usage: UnseenApp windowTitle fieldLabel toggleLabel buttonLabel outputLabel\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = UnseenAppDelegate(
            windowTitle: arguments[0],
            fieldLabel: arguments[1],
            toggleLabel: arguments[2],
            buttonLabel: arguments[3],
            outputLabel: arguments[4]
        )
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class UnseenAppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource {
    private let windowTitle: String
    private let fieldLabel: String
    private let toggleLabel: String
    private let buttonLabel: String
    private let outputLabel: String

    private var window: NSWindow?
    private var stack: NSStackView?
    private var output: NSTextField?
    private var extraField: NSTextField?
    private var pressCount = 0
    private var table: NSTableView?

    func numberOfRows(in tableView: NSTableView) -> Int { 2 }
    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? {
        "Item \(row + (pressCount > 2 ? 10 : 1))"
    }
    private var parentWatch: (any DispatchSourceProcess)?

    init(windowTitle: String, fieldLabel: String, toggleLabel: String, buttonLabel: String, outputLabel: String) {
        self.windowTitle = windowTitle
        self.fieldLabel = fieldLabel
        self.toggleLabel = toggleLabel
        self.buttonLabel = buttonLabel
        self.outputLabel = outputLabel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        limitLifetime()

        let field = makeField(label: fieldLabel)
        let toggle = NSButton(checkboxWithTitle: toggleLabel, target: nil, action: nil)
        let button = NSButton(title: buttonLabel, target: self, action: #selector(pressed))

        let output = NSTextField(labelWithString: "\(outputLabel) 0")
        self.output = output

        let disabled = NSButton(title: "Unavailable action", target: nil, action: nil)
        disabled.isEnabled = false

        let secure = NSSecureTextField(string: "synthetic-secret-value")
        secure.setAccessibilityLabel("Synthetic passcode")
        secure.widthAnchor.constraint(equalToConstant: 220).isActive = true

        let stack = NSStackView(views: [field, toggle, button, output, disabled, secure].shuffled())
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.stack = stack

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 460),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = windowTitle
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        self.window = window

        if let content = window.contentView {
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            ])
        }

        window.center()
        // Shows the window without activating the app.
        window.orderFrontRegardless()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func pressed() {
        pressCount += 1
        output?.stringValue = "\(outputLabel) \(pressCount)"

        if let table {
            if pressCount > 2 { table.reloadData() }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            return
        }
        guard extraField == nil else { return }
        let extra = makeField(label: "\(fieldLabel) extra")
        stack?.addArrangedSubview(extra)

        // Reuse the same checkbox while the selected row changes.
        let expansion = NSButton(checkboxWithTitle: "\(toggleLabel) expand", target: self, action: #selector(expand))
        stack?.insertArrangedSubview(expansion, at: 0)

        let list = NSTableView()
        list.headerView = nil
        list.addTableColumn(NSTableColumn(identifier: .init("Values")))
        list.dataSource = self
        list.widthAnchor.constraint(equalToConstant: 210).isActive = true
        list.heightAnchor.constraint(equalToConstant: 54).isActive = true
        stack?.addArrangedSubview(list)
        table = list
        list.reloadData()
        list.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        extraField = extra
    }

    @objc private func expand() {
        stack?.insertArrangedSubview(NSTextField(labelWithString: "Additional detail"), at: 1)
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func makeField(label: String) -> NSTextField {
        let field = NSTextField(string: "")
        field.setAccessibilityLabel(label)
        field.isAutomaticTextCompletionEnabled = false
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        return field
    }

    /// Exits after three minutes, or sooner if the launching process exits.
    /// Launch Services launches have launchd as parent, so only the time limit applies to them.
    private func limitLifetime() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { exit(0) }

        let parent = getppid()
        guard parent > 1 else { return }
        let watch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        watch.setEventHandler { exit(0) }
        watch.resume()
        parentWatch = watch
        // The parent may have exited before the watch was installed.
        if getppid() != parent { exit(0) }
    }
}
