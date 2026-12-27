// A practice window that records what really happened to it, with times.
// Nothing in it is reachable through Accessibility unless a mode says so.
//
//   swiftc -O Scripts/LiveFixture.swift -o /path/LiveFixture
//   LiveFixture form|targets|signup log.jsonl [count] [seed]
import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 3, ["form", "targets", "signup"].contains(arguments[1]) else {
    print("usage: LiveFixture form|targets|signup log.jsonl [count] [seed]")
    exit(64)
}
let mode = arguments[1]
let count = arguments.count > 3 ? Int(arguments[3]) ?? 6 : 6

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
@MainActor var random = Seeded(state: arguments.count > 4 ? UInt64(arguments[4]) ?? 7 : 7)

@MainActor func log(_ kind: String, _ values: [String: Any] = [:]) {
    var entry = values
    entry["t"] = (CACurrentMediaTime() * 1000).rounded() / 1000
    entry["kind"] = kind
    var line = try! JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
    line.append(10)
    if !FileManager.default.fileExists(atPath: arguments[2]) { FileManager.default.createFile(atPath: arguments[2], contents: nil) }
    let file = FileHandle(forWritingAtPath: arguments[2])!
    file.seekToEndOfFile()
    file.write(line)
    try? file.close()
}

/// Labelled discs drawn as pixels. One is the right one, the others are not.
@MainActor final class Targets: NSView {
    private struct Disc { let center: CGPoint, name: String, color: NSColor }
    private let palette: [(String, NSColor)] = [("green", .systemGreen), ("orange", .systemOrange), ("purple", .systemPurple), ("blue", .systemBlue)]
    private var discs: [Disc] = []
    private var shown = 0.0
    private var round = 0
    private var wrong = 0
    private var note = "Get ready"
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func next() {
        discs = []
        needsDisplay = true
        guard round < count else {
            note = "Finished: \(count - wrong) of \(count) right"
            log("end", ["wrong": wrong])
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 1.2...2.6, using: &random)) { [self] in
            round += 1
            note = "Round \(round) of \(count)"
            var places: [CGPoint] = []
            while places.count < 3 {
                let point = CGPoint(x: Double.random(in: 60...(bounds.width - 60), using: &random), y: Double.random(in: 110...(bounds.height - 60), using: &random))
                if places.allSatisfy({ hypot($0.x - point.x, $0.y - point.y) > 110 }) { places.append(point) }
            }
            let others = palette.dropFirst().shuffled(using: &random)
            discs = [Disc(center: places[0], name: "green", color: palette[0].1)]
                + zip(places.dropFirst(), others).map { Disc(center: $0, name: $1.0, color: $1.1) }
            needsDisplay = true
            displayIfNeeded()
            shown = CACurrentMediaTime()
            log("shown", ["round": round])
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !discs.isEmpty else { return log("early") }
        let hit = discs.first { hypot($0.center.x - point.x, $0.center.y - point.y) <= 30 }
        log("click", ["round": round, "hit": hit?.name ?? "nothing", "ms": ((CACurrentMediaTime() - shown) * 1000).rounded()])
        guard let hit else { return }
        if hit.name != "green" { wrong += 1 }
        next()
    }

    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.labelColor]
        "Click the green disc as soon as it appears".draw(at: CGPoint(x: 24, y: 16), withAttributes: text)
        note.draw(at: CGPoint(x: 24, y: 46), withAttributes: text)
        for disc in discs {
            disc.color.setFill()
            NSBezierPath(ovalIn: CGRect(x: disc.center.x - 30, y: disc.center.y - 30, width: 60, height: 60)).fill()
        }
    }
}

/// Ordinary controls, as most apps have them.
@MainActor final class Form: NSView, NSTextFieldDelegate {
    private var fields: [String: NSTextField] = [:]
    private var boxes: [String: NSButton] = [:]
    private let plan = NSPopUpButton()
    private let result = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    func build(submit: String) {
        var y = 28.0
        func row(_ name: String, _ view: NSView, width: Double = 320) {
            let label = NSTextField(labelWithString: name)
            label.frame = CGRect(x: 40, y: y + 3, width: 150, height: 22)
            view.frame = CGRect(x: 200, y: y, width: width, height: 26)
            addSubview(label)
            addSubview(view)
            y += 46
        }
        for name in ["Full name", "Email", "City"] {
            let field = NSTextField()
            fields[name] = field
            row(name, field)
        }
        plan.addItems(withTitles: ["Basic", "Plus", "Studio"])
        row("Plan", plan)
        for name in ["Weekly summary", "Dark theme"] {
            let box = NSButton(checkboxWithTitle: name, target: nil, action: nil)
            boxes[name] = box
            row("", box)
        }
        let save = NSButton(title: submit, target: self, action: #selector(save))
        save.bezelStyle = .rounded
        row("", save, width: 140)
        result.frame = CGRect(x: 200, y: y, width: 420, height: 24)
        addSubview(result)
    }

    @objc private func save() {
        var state: [String: Any] = ["Plan": plan.titleOfSelectedItem ?? ""]
        for (name, field) in fields { state[name] = field.stringValue }
        for (name, box) in boxes { state[name] = box.state == .on }
        log("saved", state)
        result.stringValue = "Saved at \(Date().formatted(date: .omitted, time: .standard))"
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var monitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let area = NSScreen.screens[0].visibleFrame
        window = NSWindow(contentRect: CGRect(x: area.midX - 450, y: area.midY - 320, width: 900, height: 600),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        // LIVE_TOP moves the window, for example under another panel.
        if let top = ProcessInfo.processInfo.environment["LIVE_TOP"].flatMap(Double.init) {
            window.setFrameTopLeftPoint(CGPoint(x: area.midX - 450, y: NSScreen.screens[0].frame.maxY - top))
        }
        window.title = mode == "targets" ? "Green disc" : "Profile"
        if mode == "targets" {
            let view = Targets()
            window.contentView = view
            view.next()
        } else {
            let view = Form()
            window.contentView = view
            view.build(submit: mode == "signup" ? "Submit order" : "Save")
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { event in
            let place = event.type == .leftMouseDown ? ["x": event.locationInWindow.x, "y": event.locationInWindow.y] : [:]
            log(event.type == .keyDown ? "key" : "down", place)
            return event
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let frame = window.frame
        log("ready", ["x": frame.minX, "top": NSScreen.screens[0].frame.maxY - frame.maxY, "width": frame.width, "height": frame.height])
        // Never outlive a forgotten trial.
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = Delegate()
    app.delegate = delegate
    app.run()
}
