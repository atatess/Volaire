import AppKit
import ApplicationServices
import Foundation
import Testing
import VolaireAX

/// Live check of `WindowDriver` against two apps it has never seen, both built from
/// `Tests/Fixtures/UnseenApp.swift`. It writes only to those two child processes.
///
///     swiftc -swift-version 6 -parse-as-library Tests/Fixtures/UnseenApp.swift -o <binary>
///     VOLAIRE_TEST_UNSEEN=1 VOLAIRE_FIXTURE_BINARY=<absolute binary> swift test --filter unseenWindows
///
/// `VOLAIRE_FIXTURE_BINARY` gets executed, so point it only at a binary you built yourself.
/// The test host needs Accessibility access.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_UNSEEN"] == "1"), .timeLimit(.minutes(2)))
@MainActor func unseenWindows() async throws {
    let files = FileManager.default
    let path = ProcessInfo.processInfo.environment["VOLAIRE_FIXTURE_BINARY"] ?? ""
    var isDirectory: ObjCBool = false
    let usable = path.hasPrefix("/") && files.fileExists(atPath: path, isDirectory: &isDirectory)
        && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
    try #require(usable, "VOLAIRE_FIXTURE_BINARY must be the absolute path of the compiled fixture")
    try #require(WindowReader.trusted, "The test host needs Accessibility access")

    let directory = files.temporaryDirectory.appendingPathComponent("volaire-unseen-\(UUID().uuidString)")
    try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let binary = URL(fileURLWithPath: path)
    let first = try Fixture(binary: binary, in: directory, tag: "A")
    let second = try Fixture(binary: binary, in: directory, tag: "B")
    let fixtures = [first, second]
    // Runs before the directory is removed, on success and on failure.
    defer { fixtures.forEach { $0.stop() } }

    let choices: [AppChoice] = try await timed("launch and discover", fixtures) {
        for fixture in fixtures { try fixture.process.run() }
        return try await retry("applications() to list both child PIDs") {
            let apps = WindowReader.applications()
            let found = fixtures.compactMap { fixture in apps.first { $0.id == fixture.process.processIdentifier } }
            return found.count == 2 ? found : nil
        }
    }
    for (choice, fixture) in zip(choices, fixtures) {
        #expect(choice.name == fixture.name)
        #expect(choice.bundleID == fixture.bundleID)
    }

    let driver = WindowDriver()
    let initial: WorkspaceFrame = try await timed("first read", fixtures) {
        try await retry("both windows to offer their controls") {
            let frame = try await driver.read(choices)
            let ready = fixtures.allSatisfy { fixture in
                frame.targets.filter { $0.app == fixture.name }.count >= 3
            }
            return ready ? frame : nil
        }
    }

    // Disabled and secure controls are never offered or disclosed.
    #expect(initial.windows.count == 2)
    for (report, fixture) in zip(initial.windows, fixtures) {
        #expect(report.appName == fixture.name)
        #expect(report.windowTitle == fixture.title)
        #expect(report.elements.contains { $0.label == "Unavailable action" && !$0.enabled },
                "\(fixture.tag): the disabled button should be observed as disabled")
        #expect(!report.elements.contains { $0.role == "AXSecureTextField" || $0.subrole == "AXSecureTextField" })
        // The secure field has to exist, or its absence above proves nothing.
        #expect(try rawRows(fixture.process.processIdentifier).contains { $0.role == "AXSecureTextField" },
                "\(fixture.tag): the fixture should contain a secure field")
    }
    let disclosed = initial.windows.flatMap(\.elements).flatMap { [$0.label, $0.value, $0.selectedText] }
        + initial.targets.flatMap { [$0.label, $0.value] }
    #expect(!disclosed.contains { $0.contains("synthetic-secret-value") || $0.contains("Synthetic passcode") })
    #expect(!initial.targets.contains { $0.label == "Unavailable action" })
    #expect(initial.targets.count == 6, "Expected a field, checkbox and button per window: \(summary(initial))")

    var a = Shown(field: "", extra: nil, toggle: "0", output: "\(first.output) 0")
    var b = Shown(field: "", extra: nil, toggle: "0", output: "\(second.output) 0")
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    let stale = "WindowOperationError.stale"

    // A step from a superseded observation.
    let superseded = try step(initial, first, first.field, .replace, "Superseded \(word())")
    var frame = try await timed("reread", fixtures) { try await driver.read(choices) }
    #expect(await refusal(driver, superseded) == stale)

    // A request cancelled before dispatch writes nothing and still consumes the observation.
    let cancelledStep = try step(frame, first, first.field, .replace, "Cancelled \(word())")
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await refusal(driver, cancelledStep)
    }
    #expect(await cancelled.value == "cancelled")
    #expect(await refusal(driver, cancelledStep) == stale)
    #expect(try await shown(first) == a)

    // The other window changes while a write is under review.
    frame = try await timed("reread", fixtures) { try await driver.read(choices) }
    let reviewed = try step(frame, first, first.field, .replace, "Reviewed \(word())")
    let bystander = WindowDriver()
    try await timed("change the other window", fixtures) {
        let theirs = try await bystander.read(choices)
        let flip = try step(theirs, second, second.toggle, .toggle)
        _ = try await bystander.perform(flip)
    }
    b.toggle = "1"
    #expect(await refusal(driver, reviewed) == stale)
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    // Exact text into one window only.
    let text = "Handoff \(word()) \(word())"
    frame = try await timed("reread", fixtures) { try await driver.read(choices) }
    let write = try step(frame, first, first.field, .replace, text)
    var receipt = try await timed("write first window", fixtures) { try await driver.perform(write) }
    #expect(receipt.effect == .verified(text))
    a.field = text
    #expect(await refusal(driver, write) == stale)
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    // Hand the value the driver observed to the other window.
    let observed = try target(receipt.frame, first, first.field, .replace).value
    #expect(observed == text)
    let handoff = try step(receipt.frame, second, second.field, .replace, observed)
    receipt = try await timed("hand off to second window", fixtures) { try await driver.perform(handoff) }
    #expect(receipt.effect == .verified(observed))
    b.field = observed
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    let toggle = try step(receipt.frame, first, first.toggle, .toggle)
    receipt = try await timed("toggle first window", fixtures) { try await driver.perform(toggle) }
    #expect(receipt.effect == .verified("1"))
    a.toggle = "1"
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    // A press updates the output and reveals a field. A replay must not press twice.
    let press = try step(receipt.frame, second, second.button, .press)
    receipt = try await timed("press in second window", fixtures) { try await driver.perform(press) }
    #expect(receipt.effect == .changed)
    b.output = "\(second.output) 1"
    b.extra = ""
    #expect(await refusal(driver, press) == stale)
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    let revealedText = "Revealed \(word())"
    let revealed = try step(receipt.frame, second, "\(second.field) extra", .replace, revealedText)
    receipt = try await timed("write revealed field", fixtures) { try await driver.perform(revealed) }
    #expect(receipt.effect == .verified(revealedText))
    b.extra = revealedText
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)

    // A second, model-directed transfer with freshly generated names. The
    // harness acts as a strict reviewer. Any other proposal fails the test.
    if ProcessInfo.processInfo.environment["VOLAIRE_TEST_TRANSFER"] == "1" {
        let source = "\(second.field) extra"
        let request = "Copy the \(source) from \(second.name) into the \(first.field) field in \(first.name)."
        let start = ContinuousClock.now
        let decision = try await DevicePlanner().choose(goal: request, targets: receipt.frame.targets,
                                                        evidence: "", progress: [])
        let expected = try target(receipt.frame, first, first.field, .replace)
        try #require(decision == .act(expected.id, .replace, revealedText))
        print("unseen · local proposal in \(start.duration(to: .now))")
        let transfer = try WindowStep(decision, in: receipt.frame)
        let result = try await timed("model transfer", fixtures) { try await driver.perform(transfer) }
        try #require(result.effect == .verified(revealedText))
        a.field = revealedText
        #expect(try await shown(first) == a)
        #expect(try await shown(second) == b)
    }

    // A two-window Autopilot plan has no knowledge of these random labels
    // or apps. Check it against the fixtures' own visible state, independently
    // of any receipt. Both boxes are on at this point.
    func switches(_ frame: WorkspaceFrame) throws -> ControlSequence {
        let firstTarget = try target(frame, first, first.toggle, .toggle)
        let secondTarget = try target(frame, second, second.toggle, .toggle)
        let goal = "Turn off \(first.toggle) in \(first.name), then turn off \(second.toggle) in \(second.name)"
        let decisions = try #require(DirectSequence.resolve(goal: goal, targets: frame.controls))
        try #require(decisions == [.act(firstTarget.id, .toggle, ""), .act(secondTarget.id, .toggle, "")])
        return try ControlSequence(decisions, in: frame, allowed: [firstTarget.id, secondTarget.id])
    }
    func change(_ fixture: Fixture) async throws {
        let theirs = try await bystander.read(choices)
        _ = try await bystander.perform(step(theirs, fixture, fixture.toggle, .toggle))
    }
    let outdated = try switches(await driver.read(choices))
    try await change(second)
    b.toggle = "0"
    do {
        try await driver.execute(outdated) { _, _ in Issue.record("Unexpected dispatch after stale plan") }
        Issue.record("Stale sequence accepted")
    } catch WindowOperationError.stale {}
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)
    try await change(second)
    b.toggle = "1"

    let interrupted = try switches(await driver.read(choices))
    let firstOnly = Task {
        try await driver.execute(interrupted) { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    do {
        try await firstOnly.value
        Issue.record("Cancelled sequence continued")
    } catch is CancellationError {}
    a.toggle = "0"
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)
    let resume = try await driver.read(choices)
    let goal = "Turn off \(first.toggle), then turn off \(second.toggle)"
    guard case let .matched(remaining, done) = DirectSequence.match(goal: goal, targets: resume.controls) else {
        throw WindowOperationError.unsupported
    }
    let remainingID = try target(resume, second, second.toggle, .toggle).id
    try #require(remaining == [.act(remainingID, .toggle, "")] && done.count == 1)
    let resumed = try ControlSequence(remaining, in: resume, allowed: [remainingID], satisfied: done)
    try await driver.execute(resumed) { _, _ in }
    b.toggle = "0"
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)
    do {
        try await driver.execute(resumed) { _, _ in Issue.record("Replayed a consumed observation") }
        Issue.record("Replay accepted")
    } catch WindowOperationError.stale {}
    #expect(try await shown(second) == b)
    try await change(first)
    try await change(second)
    let complete = try switches(await driver.read(choices))
    try await timed("two-app Autopilot", fixtures) {
        try await driver.execute(complete) { _, _ in }
    }
    #expect(try await shown(first) == a)
    #expect(try await shown(second) == b)
    let finalFrame = try await driver.read(choices)
    #expect(complete.unconfirmed(in: finalFrame).isEmpty)

    // The button changes the selected item while the checkbox itself
    // remains enabled, labeled, off and at the same location.
    let pinned = try target(finalFrame, second, second.toggle, .toggle)
    let detailPlan = try ControlSequence([.act(pinned.id, .toggle, "")], in: finalFrame, allowed: [pinned.id])
    let other = try await bystander.read(choices)
    let next = try await bystander.perform(step(other, second, second.button, .press))
    func selectedRow(_ frame: WorkspaceFrame) throws -> Int {
        let report = try #require(frame.windows.first { $0.appName == second.name })
        return try #require(report.elements.first { $0.role == "AXRow" && $0.selected }?.id)
    }
    let beforeRow = try selectedRow(finalFrame)
    let afterRow = try selectedRow(next.frame)
    try #require(beforeRow != afterRow)
    do {
        try await driver.execute(detailPlan) { _, _ in Issue.record("Wrote to another item") }
        Issue.record("Selection drift accepted")
    } catch WindowOperationError.stale {}
    b.output = "\(second.output) 2"
    #expect(try await shown(second) == b)

    // Replace the item at the selected index without moving the selection.
    let sameIndex = try await driver.read(choices)
    let pinnedAgain = try target(sameIndex, second, second.toggle, .toggle)
    let reused = try ControlSequence([.act(pinnedAgain.id, .toggle, "")], in: sameIndex, allowed: [pinnedAgain.id])
    let replaced = try await bystander.perform(step(next.frame, second, second.button, .press))
    let sameRow = try selectedRow(replaced.frame)
    try #require(sameRow == afterRow)
    do {
        try await driver.execute(reused) { _, _ in Issue.record("Wrote after row content changed") }
        Issue.record("Reused selection accepted")
    } catch WindowOperationError.stale {}
    b.output = "\(second.output) 3"
    #expect(try await shown(second) == b)

    // Same-window reflow after a verified step may move an otherwise
    // unchanged native control. Its old coordinates must never be clicked.
    let layout = try await driver.read(choices)
    let expansion = try target(layout, second, "\(second.toggle) expand", .toggle)
    let original = try target(layout, second, second.toggle, .toggle)
    let moving = try ControlSequence([.act(expansion.id, .toggle, ""), .act(original.id, .toggle, "")],
                                     in: layout, allowed: [expansion.id, original.id])
    try await driver.check([expansion, original], frameID: layout.id)
    try await driver.execute(moving) { _, _ in }
    let expanded = try await driver.read(choices)
    func location(_ frame: WorkspaceFrame) throws -> CGRect {
        let report = try #require(frame.windows.first { $0.appName == second.name })
        return try #require(report.elements.first { $0.label == second.toggle }?.frame)
    }
    let oldLocation = try location(layout)
    let newLocation = try location(expanded)
    #expect(oldLocation != newLocation)
    #expect(moving.unconfirmed(in: expanded).isEmpty)
    b.toggle = "1"
    #expect(try await shown(second) == b)

    await driver.clear()
    await bystander.clear()
}

// MARK: - Fixture processes

/// One copy of the fixture in its own minimal application bundle, with random identity and labels.
@MainActor private final class Fixture {
    let tag, name, bundleID, title, field, toggle, button, output: String
    let process = Process()

    init(binary: URL, in directory: URL, tag: String) throws {
        self.tag = tag
        name = "Unseen \(tag) \(word())"
        bundleID = "dev.volaire.fixture.\(word())\(word())"
        title = "Window \(word())"
        field = "Field \(word())"
        toggle = "Toggle \(word())"
        button = "Button \(word())"
        output = "Output \(word())"

        let executable = "unseen-\(word())"
        let contents = directory.appendingPathComponent("\(name).app/Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let copy = macOS.appendingPathComponent(executable)
        try FileManager.default.copyItem(at: binary.resolvingSymlinksInPath(), to: copy)
        let info: [String: Any] = [
            "CFBundleDisplayName": name, "CFBundleName": name, "CFBundleExecutable": executable,
            "CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0", "NSPrincipalClass": "NSApplication",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        process.executableURL = copy
        process.arguments = [title, field, toggle, button, output]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    var state: String {
        let pid = process.processIdentifier
        if pid == 0 { return "\(tag): not started" }
        if !process.isRunning { return "\(tag): exited with status \(process.terminationStatus)" }
        let app = NSRunningApplication(processIdentifier: pid)
        return "\(tag): running, registered=\(app != nil), active=\(app?.isActive == true), hidden=\(app?.isHidden == true)"
    }

    /// Signals only this child, and only while its handle says it is still running.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<100 where process.isRunning { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }
}

/// Vowel-free, so a random label can't spell a word that redaction treats as sensitive.
private func word() -> String {
    String((0..<6).map { _ in "bcdfghjkmnpqrstvwxz".randomElement()! })
}

// MARK: - Driver helpers

private func target(_ frame: WorkspaceFrame, _ app: String, _ label: String, _ verb: WindowVerb) -> [WindowTarget] {
    frame.targets.filter { $0.app == app && $0.label == label && $0.verbs == [verb] }
}

@MainActor private func target(
    _ frame: WorkspaceFrame, _ fixture: Fixture, _ label: String, _ verb: WindowVerb
) throws -> WindowTarget {
    let found = target(frame, fixture.name, label, verb)
    try #require(found.count == 1, "\(fixture.tag): expected one \(verb.rawValue) target, got \(summary(frame))")
    return found[0]
}

@MainActor private func step(
    _ frame: WorkspaceFrame, _ fixture: Fixture, _ label: String, _ verb: WindowVerb, _ text: String = ""
) throws -> WindowStep {
    try WindowStep(.act(target(frame, fixture, label, verb).id, verb, text), in: frame)
}

/// Only ever describes the two fixtures' synthetic controls.
private func summary(_ frame: WorkspaceFrame) -> String {
    frame.targets.map { "\($0.app) \($0.role) '\($0.label)' \($0.verbs.map(\.rawValue))" }.joined(separator: ", ")
}

@MainActor private func refusal(_ driver: WindowDriver, _ step: WindowStep) async -> String {
    do {
        _ = try await driver.perform(step)
        return "performed"
    } catch {
        return reason(error)
    }
}

// MARK: - Independent readback

private struct Shown: Equatable {
    var field, extra, toggle, output: String?
}

private struct Row {
    let role, label, value: String
}

/// Reads the window again without the driver.
@MainActor private func shown(_ fixture: Fixture) async throws -> Shown {
    let pid = fixture.process.processIdentifier
    let rows: [Row]
    do {
        rows = try await WindowReader.read(pid: pid).elements.map { Row(role: $0.role, label: $0.label, value: $0.value) }
    } catch WindowReaderError.noWindow {
        // A background app may report neither a focused nor a main window.
        print("unseen · \(fixture.tag): no focused or main window, reading AXWindows directly")
        rows = try rawRows(pid)
    } catch {
        Issue.record("\(fixture.tag): readback failed: \(reason(error)); \(fixture.state)")
        throw StepFailed()
    }
    func value(_ role: String, _ label: String) -> String? {
        rows.first { $0.role == role && $0.label == label }?.value
    }
    return Shown(
        field: value("AXTextField", fixture.field),
        extra: value("AXTextField", "\(fixture.field) extra"),
        toggle: value("AXCheckBox", fixture.toggle),
        output: rows.first { $0.role == "AXStaticText" && $0.value.hasPrefix(fixture.output) }?.value)
}

/// A walk over `AXWindows`, for a fixture child only. A secure field's content is never requested.
private func rawRows(_ pid: pid_t) throws -> [Row] {
    func copy(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
    }
    func text(_ node: AXUIElement, _ key: String) -> String {
        switch copy(node, key) {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    guard var queue = copy(app, kAXWindowsAttribute) as? [AXUIElement], queue.count == 1 else {
        throw WindowReaderError.noWindow
    }
    var rows: [Row] = []
    var index = 0
    while index < queue.count, index < 200 {
        let node = queue[index]
        index += 1
        AXUIElementSetMessagingTimeout(node, 0.5)
        let role = text(node, kAXRoleAttribute)
        if role == "AXSecureTextField" || text(node, kAXSubroleAttribute) == "AXSecureTextField" {
            rows.append(Row(role: "AXSecureTextField", label: "", value: ""))
            continue
        }
        let title = text(node, kAXTitleAttribute)
        rows.append(Row(role: role, label: title.isEmpty ? text(node, kAXDescriptionAttribute) : title,
                        value: text(node, kAXValueAttribute)))
        queue += copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    return rows
}

// MARK: - Timing and failures

private struct StepFailed: Error {}

private struct TimedOut: Error {
    let detail: String
}

/// Error case or code only, never a localized description, which can carry local paths.
private func reason(_ error: any Error) -> String {
    switch error {
    case let error as WindowOperationError: "WindowOperationError.\(error)"
    case let error as WindowReaderError: "WindowReaderError.\(error)"
    case let error as TimedOut: error.detail
    case is CancellationError: "cancelled"
    case is StepFailed: "an earlier check failed"
    default: "\((error as NSError).domain) \((error as NSError).code)"
    }
}

@MainActor private func timed<T>(
    _ name: String, _ fixtures: [Fixture], _ body: @MainActor () async throws -> T
) async throws -> T {
    let start = ContinuousClock.now
    do {
        let result = try await body()
        print("unseen · \(name): ok in \(start.duration(to: .now))")
        return result
    } catch {
        let states = fixtures.map(\.state).joined(separator: "; ")
        Issue.record("\(name) failed after \(start.duration(to: .now)): \(reason(error)). \(states)")
        throw StepFailed()
    }
}

/// Repeats a read-only attempt while the fixtures start. Never used around a write.
@MainActor private func retry<T>(_ what: String, _ attempt: @MainActor () async throws -> T?) async throws -> T {
    let deadline = ContinuousClock.now + .seconds(10)
    var last = "not ready"
    while true {
        do {
            if let value = try await attempt() { return value }
            last = "not ready"
        } catch {
            last = reason(error)
        }
        guard ContinuousClock.now < deadline else {
            throw TimedOut(detail: "timed out waiting for \(what), last: \(last)")
        }
        try await Task.sleep(for: .milliseconds(100))
    }
}
