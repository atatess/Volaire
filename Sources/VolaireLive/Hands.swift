import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Foundation
import UniformTypeIdentifiers
import os

public enum HandsIssue: Error, LocalizedError, Equatable {
    case accessibility, offscreen, unknownKey(String), notFound(String), missing(String), notAllowed(String), moved, ownPanel, failed

    public var errorDescription: String? {
        switch self {
        case .accessibility: "macOS does not let Volaire use other apps yet"
        case .offscreen: "that point is outside the picture"
        case .unknownKey(let key): "this keyboard layout has no key for \(key)"
        case .notFound(let name): "no app named \(name) was found"
        case .missing(let path): "there is no \(path)"
        case .notAllowed(let what): "Volaire does not open \(what)"
        case .moved: "another app came to the front while typing"
        case .ownPanel: "the user is writing to Volaire"
        case .failed: "macOS did not accept the input"
        }
    }
}

/// Posts mouse and keyboard events like hardware. Every event is tagged, so the user's own
/// input can always be told apart.
final class Hands: @unchecked Sendable {
    static let tag: Int64 = 0x564F_4C41_4952

    private let source: CGEventSource?
    private let keys: OSAllocatedUnfairLock<KeyMap>
    /// Where a drag is now and where it began, while the mouse button is down.
    private let held = OSAllocatedUnfairLock<(at: CGPoint, from: CGPoint)?>(initialState: nil)
    private var layout: (any NSObjectProtocol)?
    /// Where the user left the pointer, and where a step has put it since. `turn` counts those steps, and `stays` is for one that points at something.
    private let pointer = OSAllocatedUnfairLock<(home: CGPoint?, left: CGPoint, turn: Int, stays: Bool)>(initialState: (nil, .zero, 0, false))

    @MainActor init() {
        source = CGEventSource(stateID: .hidSystemState)
        // Otherwise macOS ignores the user's mouse for a moment after each posted event.
        source?.localEventsSuppressionInterval = 0
        keys = OSAllocatedUnfairLock(initialState: KeyMap())
        // The user can switch layouts at any time, and text input sources may only be read on the main thread.
        layout = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [keys] _ in
            MainActor.assumeIsolated { let map = KeyMap(); keys.withLock { $0 = map } }
        }
    }

    deinit { if let layout { DistributedNotificationCenter.default().removeObserver(layout) } }

    private func post(_ event: CGEvent?, flags: CGEventFlags = []) throws {
        guard let event else { throw HandsIssue.failed }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        event.post(tap: .cghidEventTap)
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 0, flags: CGEventFlags = []) throws {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        if clicks > 0 { event?.setIntegerValueField(.mouseEventClickState, value: clicks) }
        try post(event, flags: flags)
    }

    private func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    // MARK: The user's pointer

    /// Clicks need the one pointer the Mac has. It is borrowed for them and goes back to where the user left it.
    private func borrow(for point: CGPoint, staying: Bool = false) {
        pointer.withLock { pointer in
            pointer.turn += 1
            pointer.stays = staying
            guard let now = CGEvent(source: nil)?.location else { return }
            // The user may have moved it since the last step.
            if pointer.home == nil || !Self.isSame(now, pointer.left) { pointer.home = now }
            pointer.left = point
        }
    }

    private func left(at point: CGPoint) { pointer.withLock { $0.left = point } }

    /// Puts the pointer back where the user left it, unless they have moved it since or it points at something. Nobody waits for this.
    func giveBack() {
        let turn = pointer.withLock { $0.turn }
        Task.detached(priority: .userInitiated) { [pointer] in
            // Some apps ask where the pointer is only when they get to the click.
            try? await Task.sleep(for: .milliseconds(60))
            pointer.withLock { pointer in
                // The next step already has it.
                guard pointer.turn == turn, !pointer.stays, let home = pointer.home else { return }
                pointer.home = nil
                guard let now = CGEvent(source: nil)?.location, Self.isSame(now, pointer.left) else { return }
                CGWarpMouseCursorPosition(home)
                // Without this, macOS ignores the mouse for a moment after such a jump.
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
    }

    private static func isSame(_ one: CGPoint, _ other: CGPoint) -> Bool { abs(one.x - other.x) < 2 && abs(one.y - other.y) < 2 }

    /// It stays there, because whatever it brings up goes away with it.
    func move(to point: CGPoint) throws {
        borrow(for: point, staying: true)
        try mouse(.mouseMoved, at: point)
    }

    func click(at point: CGPoint, button: Step.Button, count: Int, holding held: Set<Chord.Modifier> = []) async throws {
        borrow(for: point)
        let flags = Self.flags(held)
        let (down, up, which): (CGEventType, CGEventType, CGMouseButton) =
            button == .left ? (.leftMouseDown, .leftMouseUp, .left) : (.rightMouseDown, .rightMouseUp, .right)
        try mouse(.mouseMoved, at: point)
        for number in 1...max(1, count) {
            // Some apps drop a press that follows a move with no gap.
            await pause(12)
            try Task.checkCancellation()
            try mouse(down, at: point, button: which, clicks: Int64(number), flags: flags)
            await pause(12)
            // The release is always sent, even if the task was cancelled in between.
            try mouse(up, at: point, button: which, clicks: Int64(number), flags: flags)
        }
    }

    func drag(from start: CGPoint, to end: CGPoint) async throws {
        borrow(for: start)
        // An interrupted one ends where it began.
        var last = start
        defer { left(at: last) }
        try mouse(.mouseMoved, at: start)
        await pause(30)
        try Task.checkCancellation()
        try mouse(.leftMouseDown, at: start, clicks: 1)
        held.withLock { $0 = (start, start) }
        defer { release() }
        await pause(60)
        let steps = max(8, Int(hypot(end.x - start.x, end.y - start.y) / 24))
        for step in 1...steps {
            try Task.checkCancellation()
            let part = Double(step) / Double(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
            // Inside the lock, so nothing is dragged on after an interruption let go.
            let going = held.withLock { grip in
                guard grip != nil else { return false }
                try? mouse(.leftMouseDragged, at: point)
                grip = (point, start)
                return true
            }
            guard going else { throw CancellationError() }
            await pause(8)
        }
        await pause(60)
        try Task.checkCancellation()
        guard held.withLock({ grip in defer { grip = nil }; return grip != nil }) else { throw CancellationError() }
        last = end
        try mouse(.leftMouseUp, at: end, clicks: 1)
    }

    /// Lets go of a held mouse button, back where the drag began, so nothing is dropped halfway. Safe to call at any time.
    func release() {
        held.withLock { grip in
            guard let from = grip?.from else { return }
            grip = nil
            try? mouse(.leftMouseDragged, at: from)
            try? mouse(.leftMouseUp, at: from, clicks: 1)
        }
    }

    func scroll(at point: CGPoint, dx: Double, dy: Double) async throws {
        // These events go to whatever is under the pointer.
        borrow(for: point)
        try mouse(.mouseMoved, at: point)
        await pause(8)
        var (x, y) = (dx, dy)
        // Large single steps are clipped by some apps.
        while (abs(x) >= 1 || abs(y) >= 1), !Task.isCancelled {
            let (partX, partY) = (max(-240, min(240, x)), max(-240, min(240, y)))
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(partY.rounded()), wheel2: Int32(partX.rounded()), wheel3: 0)
            try post(event)
            x -= partX; y -= partY
            await pause(8)
        }
    }

    private static func flags(_ modifiers: Set<Chord.Modifier>) -> CGEventFlags {
        modifiers.reduce(into: CGEventFlags()) { flags, modifier in
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            case .shift: flags.insert(.maskShift)
            }
        }
    }

    func press(_ chord: Chord) async throws {
        guard let key = keys.withLock({ $0.key(for: chord.key, command: !chord.modifiers.isDisjoint(with: [.command, .control])) }) else {
            throw HandsIssue.unknownKey(chord.key)
        }
        let flags = key.flags.union(Self.flags(chord.modifiers))
        try Task.checkCancellation()
        try post(CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: true), flags: flags)
        await pause(6)
        try post(CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: false), flags: flags)
    }

    /// Types characters by value, so the keyboard layout does not matter. Line breaks and tabs are
    /// keys with effects of their own, so they are pressed as separate steps.
    func type(_ text: String) async throws {
        guard !text.contains(where: { $0.isNewline || $0 == "\t" }) else { throw HandsIssue.failed }
        let front = Probe.frontPID
        for (count, character) in text.enumerated() {
            try Task.checkCancellation()
            if count > 0, count.isMultiple(of: 24), Probe.frontPID != front { throw HandsIssue.moved }
            let units = Array(character.utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                try post(event)
            }
            if count % 6 == 5 { await pause(2) }
        }
    }

    // MARK: Opening

    /// Returns the app that comes to the front. `folder` is the one Finder shows, for a file that is only named.
    @MainActor
    func open(_ name: String, in folder: String? = nil) async throws -> pid_t {
        try Task.checkCancellation()
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        let workspace = NSWorkspace.shared
        var (thing, chosen) = Self.split(name)
        if let url = Self.webAddress(thing) {
            guard let chosen else { return try await workspace.open(url, configuration: options).processIdentifier }
            guard let app = Self.application(named: chosen) else { throw HandsIssue.notFound(chosen) }
            guard Places.isBrowser(Bundle(url: app)?.bundleIdentifier ?? "") else { throw HandsIssue.notAllowed("web addresses in \(chosen)") }
            return try await workspace.open([url], withApplicationAt: app, configuration: options).processIdentifier
        }
        guard !thing.contains("://") else { throw HandsIssue.notAllowed("that kind of link") }
        if !thing.hasPrefix("~"), !thing.hasPrefix("/"), let folder, chosen != nil || Self.isDocument(thing) { thing = folder + "/" + thing }
        if thing.hasPrefix("~") || thing.hasPrefix("/") {
            // A link can point at something that runs.
            let url = URL(filePath: (thing as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            guard let kind = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isApplicationKey, .contentTypeKey]) else { throw HandsIssue.missing(thing) }
            if kind.isApplication != true {
                let plainFolder = kind.isDirectory == true && kind.isPackage != true
                // Keys and settings of other programs live in these places.
                let parts = url.path.dropFirst(url.path.hasPrefix(NSHomeDirectory()) ? NSHomeDirectory().count : 0).split(separator: "/")
                guard !parts.contains(where: { $0.hasPrefix(".") }), parts.first != "Library" else { throw HandsIssue.notAllowed("that place") }
                let app = plainFolder ? nil : try chosen.map { name in
                    guard let app = Self.application(named: name) else { throw HandsIssue.notFound(name) }
                    return app
                }
                let bundle = app.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
                guard !Places.takesCommands(bundle) else { throw HandsIssue.notAllowed("files in \(chosen ?? "that app")") }
                guard plainFolder || kind.contentType.map({ Self.isSafe($0, in: bundle) }) == true else { throw HandsIssue.notAllowed("that kind of file directly. Open it in Finder") }
                guard let app else { return try await workspace.open(url, configuration: options).processIdentifier }
                return try await workspace.open([url], withApplicationAt: app, configuration: options).processIdentifier
            }
        }
        guard let url = Self.application(named: name) else { throw HandsIssue.notFound(name) }
        return try await workspace.openApplication(at: url, configuration: options).processIdentifier
    }

    /// `~/sales.csv in Numbers` names a file and an app. Without an app the whole text is the thing.
    static func split(_ name: String) -> (thing: String, app: String?) {
        for word in [" in ", " with "] {
            guard let place = name.range(of: word, options: .backwards) else { continue }
            let thing = name[..<place.lowerBound].trimmingCharacters(in: .whitespaces), app = name[place.upperBound...].trimmingCharacters(in: .whitespaces)
            let isThing = thing.hasPrefix("/") || thing.hasPrefix("~") || isDocument(thing) || (!thing.contains(where: \.isWhitespace) && thing.contains("."))
            // A slash or an ending means that the word belongs to a file's own name.
            if isThing, !app.isEmpty, !app.contains("/"), !isDocument(app) { return (thing, app) }
        }
        return (name, nil)
    }

    private static let endings: Set<String> = ["csv", "tsv", "txt", "rtf", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "numbers", "key", "keynote", "pages", "png", "jpg", "jpeg",
                                               "gif", "heic", "tiff", "svg", "mov", "mp4", "m4a", "mp3", "wav", "json", "xml", "html", "htm", "epub", "log", "eml", "ics"]
    static func isDocument(_ name: String) -> Bool { !name.contains("://") && endings.contains((name as NSString).pathExtension.lowercased()) && !name.contains("?") }

    /// Data that an app shows. A script, a program or a web page with code of its own is opened by hand, except as text in an editor.
    static func isSafe(_ type: UTType, in app: String = "") -> Bool {
        if type.conforms(to: .text), app == "com.apple.TextEdit" || Places.isEditor(app) { return true }
        if [UTType.script, .executable, .html, .shellScript, .sourceCode, .application, .diskImage, .archive, .internetLocation, .bookmark, .aliasFile, .propertyList, .calendarEvent, .vCard]
            .contains(where: type.conforms) || type.identifier.contains("mobileconfig") { return false }
        return [UTType.text, .image, .pdf, .audiovisualContent, .spreadsheet, .presentation, .epub, .rtfd, .compositeContent, .json]
            .contains(where: type.conforms) || type.identifier.hasPrefix("com.apple.iwork.") || type.identifier.hasPrefix("org.openxmlformats.")
    }

    static func webAddress(_ name: String) -> URL? {
        let text = split(name).thing
        guard !text.contains(where: \.isWhitespace) else { return nil }
        if text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            guard let url = URL(string: text), url.host()?.isEmpty == false else { return nil }
            return url
        }
        // A bare domain such as example.com/path, but not an app name such as Pages.app.
        guard !text.contains(":"), !text.hasPrefix("/"), !text.hasPrefix("~"), !text.lowercased().hasSuffix(".app") else { return nil }
        let host = text.prefix { $0 != "/" && $0 != "?" }
        // sales.csv is a file, although nothing keeps anyone from calling a site that.
        if host.count == text.count, isDocument(text) { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, last.count >= 2, last.allSatisfy(\.isLetter),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) else { return nil }
        return URL(string: "https://" + text)
    }

    @MainActor
    static func application(named name: String) -> URL? {
        let wanted = plain(name.lowercased().hasSuffix(".app") ? String(((name as NSString).lastPathComponent as NSString).deletingPathExtension) : name)
        guard !wanted.isEmpty else { return nil }
        var found: [(name: String, url: URL)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let name = app.localizedName, let url = app.bundleURL else { return nil }
            return (plain(name), url)
        }
        let files = FileManager.default
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"] {
            for item in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where item.hasSuffix(".app") {
                let url = URL(filePath: folder + "/" + item)
                found.append((plain(String(item.dropLast(4))), url))
                let shown = plain(files.displayName(atPath: url.path))
                found.append((shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown, url))
            }
        }
        if let exact = found.first(where: { $0.name == wanted }) { return exact.url }
        // “Chrome” means Google Chrome. The shortest match is the least surprising one.
        let words = found.filter { app in app.name.split(separator: " ").contains { $0 == wanted } || app.name.hasPrefix(wanted + " ") }
        return words.min { $0.name.count < $1.name.count }?.url
    }

    /// Everything `application(named:)` would find, except by a short word of a longer name.
    static func applicationNames() -> Set<String> {
        var names = Set<String>()
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where item.hasSuffix(".app") {
                let name = plain(String(item.dropLast(4)))
                names.insert(name)
                names.formUnion(name.split(separator: " ").filter { $0.count > 4 }.map(String.init))
            }
        }
        return names
    }

    static func plain(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Finds the physical key for a character in the user's current keyboard layout.
struct KeyMap: Sendable {
    struct Key: Equatable, Sendable { var code: CGKeyCode; var flags: CGEventFlags }

    private let characters: [String: Key]

    private static let named: [String: Int] = [
        "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "escape": kVK_Escape, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    /// Shortcuts in a layout without Latin letters use the keys of this one, as macOS does.
    private let latin: [String: Key]

    /// Text input sources may only be read on the main thread.
    @MainActor init() {
        characters = Self.read(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
        latin = Self.read(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    private static func read(_ layout: TISInputSource?) -> [String: Key] {
        var characters: [String: Key] = [:]
        guard let layout, let property = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        data.withUnsafeBytes { bytes in
            guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            let states: [(UInt32, CGEventFlags)] = [(0, []), (UInt32(shiftKey >> 8), .maskShift),
                                                    (UInt32(optionKey >> 8), .maskAlternate)]
            for (state, flags) in states {
                for code in UInt16(0)..<UInt16(kVK_ANSI_Grave + 1) {
                    var dead: UInt32 = 0, length = 0
                    var typed = [UniChar](repeating: 0, count: 4)
                    guard UCKeyTranslate(table, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, typed.count, &length, &typed) == noErr,
                          length > 0 else { continue }
                    let text = String(utf16CodeUnits: typed, count: length)
                    if characters[text] == nil { characters[text] = Key(code: code, flags: flags) }
                }
            }
        }
        return characters
    }

    func key(for name: String, command: Bool = false) -> Key? {
        if let code = Self.named[name] { return Key(code: CGKeyCode(code), flags: []) }
        return characters[name] ?? latin[name]
    }
}

/// Reads what is under a point and what has the keyboard, within a strict time limit.
enum Probe {
    /// The windows of other apps at `point`, topmost first. Volaire's own panel never counts.
    static func windows(at point: CGPoint) -> [(pid: pid_t, app: String)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.contains(point), (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            // Full-screen helper overlays sit above everything and pass clicks through.
            if layer > 24, layer != 25, layer != 101 { return nil }
            return (pid, window[kCGWindowOwnerName as String] as? String ?? "")
        }
    }

    /// The app's topmost window, unless it is only the size of an icon.
    static func window(of pid: pid_t) -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.lazy.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowLayer as String] as? Int ?? 0 < 20,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.width > 120, bounds.height > 60, window[kCGWindowAlpha as String] as? Double ?? 1 > 0.05 else { return nil }
            return bounds
        }.first
    }

    /// A window behind others takes the first click only as a sign to come forward, and the button under it never hears of it.
    static func raise(at point: CGPoint) async -> Bool {
        let limit = hostTime() + 0.45
        return await limited(to: 0.5, otherwise: false) {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.2)
            var found: AXUIElement?, pid: pid_t = 0
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found, AXUIElementGetPid(found, &pid) == .success,
                  pid != getpid(), NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return false }
            // Menus, panels and the desktop take a click as they are.
            guard let window = string(found, kAXRoleAttribute) == kAXWindowRole ? found : element(found, kAXWindowAttribute),
                  string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole else { return false }
            guard pid != frontPID || value(window, kAXMainAttribute) as? Bool == false else { return false }
            // A slow app must not come forward after the click.
            guard hostTime() < limit else { return false }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard pid != frontPID else { return true }
            // This brings one window forward, as a click does. macOS may decline it, and the other way brings all windows of the app.
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            while frontPID != pid, hostTime() < limit - 0.2 { usleep(5_000) }
            if frontPID != pid { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            return true
        }
    }

    /// The innermost thing at `point`, which belongs to one of `windows`.
    private static func reach(_ point: CGPoint, _ windows: [pid_t], _ dock: pid_t?) -> (error: AXError, element: AXUIElement?, pid: pid_t) {
        func hit(_ element: AXUIElement) -> (error: AXError, element: AXUIElement?, pid: pid_t) {
            AXUIElementSetMessagingTimeout(element, 0.2)
            var found: AXUIElement?, pid: pid_t = 0
            let error = AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &found)
            if let found { AXUIElementGetPid(found, &pid) }
            return (error, found, pid)
        }
        // macOS itself knows which window takes a click, except when Volaire's panel is above it.
        var answer = hit(AXUIElementCreateSystemWide())
        if answer.error != .cannotComplete, answer.element == nil || answer.pid == getpid() {
            for window in windows {
                answer = hit(AXUIElementCreateApplication(window))
                if answer.element != nil || window != dock { break }
            }
        }
        return answer
    }

    /// What a click at `point` would reach. The app always counts, even when it is too busy to say more.
    static func target(at point: CGPoint) async -> Target {
        let windows = windows(at: point)
        // The Dock keeps an invisible window over the whole screen, and only its own items take clicks.
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        guard let top = windows.first(where: { $0.pid != dock }) ?? windows.first else { return Target() }
        var known = base(top.pid, name: top.app)
        known.unread = true
        return await limited(to: 0.35, otherwise: known) { [known] in
            let answer = reach(point, windows.map(\.pid), dock)
            guard let element = answer.element, answer.pid != 0 else {
                var target = known
                target.unread = answer.error == .cannotComplete
                return target
            }
            var target = answer.pid == known.pid ? known : base(answer.pid, name: "")
            // An open or save panel runs in a program of its own, for the app that shows it.
            if target.bundle == "com.apple.appkit.xpc.openAndSavePanelService" { target = known; target.sheet = true }
            target.unread = false
            let parts = describe(element, into: &target)
            // Finder gives a file no title, only its name.
            if target.bundle == "com.apple.finder", target.names.isEmpty {
                target.names = ["AXFilename", kAXValueAttribute].map { string(element, $0) }.filter { !$0.isEmpty }
            }
            if target.bundle == "com.apple.finder", target.role != "AXMenuItem" { target.path = place(of: element)?.path(percentEncoded: false) }
            if target.names.isEmpty, Places.isText(target.role), let field = parts.last { target.caption = caption(of: field) }
            target.frame = frame(of: element)
            target.extent = parts.reversed().lazy.compactMap(frame(of:)).first { $0.height < 160 }
            if target.role == "AXMenuItem", let item = parts.last { menu(around: item, &target) }
            if target.bundle == "com.apple.finder", target.role == "AXMenuItem" { select(in: AXUIElementCreateApplication(answer.pid), &target) }
            if let window = Self.element(element, kAXWindowAttribute) {
                target.window = string(window, kAXTitleAttribute)
                target.settings = target.role == "AXCheckBox" && isSettings(window)
            }
            if Places.isBrowser(target.bundle) {
                target.page = page(around: element, until: hostTime() + 0.1).address
                target.suggested = target.page.isEmpty && isSuggested(element)
            }
            if let top = Self.element(element, kAXTopLevelUIElementAttribute) {
                target.sheet = target.sheet || string(top, kAXRoleAttribute) == kAXSheetRole || string(top, kAXSubroleAttribute) == kAXDialogSubrole
            }
            return target
        }
    }

    /// The control that has the keyboard. A panel such as Spotlight can have it without being the front app.
    static func focus(submitting: Bool = false) async -> Target {
        guard let front = NSWorkspace.shared.frontmostApplication else { return Target(unread: true) }
        var known = base(front.processIdentifier, name: front.localizedName ?? "")
        known.unread = true
        known.secure = IsSecureEventInputEnabled()
        return await limited(to: submitting ? 0.5 : 0.3, otherwise: known) { [known] in
            var target = known
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.1)
            var pid = known.pid
            if let owner = element(system, kAXFocusedApplicationAttribute) { AXUIElementGetPid(owner, &pid) }
            if pid != known.pid, pid != getpid(), pid != 0 { target = base(pid, name: "") } else { pid = known.pid }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.2)
            var focused: CFTypeRef?
            let answer = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
            target.unread = answer == .cannotComplete
            target.secure = false
            if let window = element(app, kAXFocusedWindowAttribute) {
                target.window = string(window, kAXTitleAttribute)
                // A sheet belongs to its window, and its own button is the one Return presses.
                let sheet = string(window, kAXRoleAttribute) == kAXSheetRole ? window
                    : (value(window, kAXChildrenAttribute) as? [AXUIElement])?.prefix(30).first { string($0, kAXRoleAttribute) == kAXSheetRole }
                target.sheet = sheet != nil || string(window, kAXSubroleAttribute) == kAXDialogSubrole
                if let button = element(sheet ?? window, kAXDefaultButtonAttribute) { target.defaultButton = string(button, kAXTitleAttribute) }
            }
            if answer == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
                let control = focused as! AXUIElement
                describe(control, into: &target)
                if !target.secure { target.text = text(of: control) }
                if target.role == "AXCheckBox", let window = element(control, kAXWindowAttribute) { target.settings = isSettings(window) }
                if Places.isBrowser(target.bundle) {
                    let page = page(around: control, until: hostTime() + 0.1)
                    target.page = page.address
                    target.outsidePage = page.area == nil && page.isWhole && Places.isText(target.role)
                    if submitting, Places.isText(target.role) { target.submits = target.outsidePage ? "" : page.area.flatMap { button(around: control, in: $0, target) } }
                }
                if target.bundle == "com.apple.finder", !Places.isText(target.role) { select(in: app, &target) }
            }
            // Without a field to look at, the system's own signal for password entry decides.
            target.secure = target.secure || IsSecureEventInputEnabled() && (target.role.isEmpty || target.unread)
            return target
        }
    }

    /// The page a control stands on. `area` is the whole page, `address` that of the innermost one that has an address, because a frame
    /// is a page of its own. `isWhole` means that the search got as far as the window.
    static func page(around control: AXUIElement, until limit: TimeInterval) -> (area: AXUIElement?, address: String, isWhole: Bool) {
        let wanted = [kAXRoleAttribute, kAXParentAttribute, kAXURLAttribute] as CFArray
        var node = control, area: AXUIElement?, address = ""
        for _ in 0..<200 {
            var answer: CFArray?
            guard hostTime() < limit, AXUIElementCopyMultipleAttributeValues(node, wanted, [], &answer) == .success,
                  let parts = answer as? [AnyObject], parts.count == 3 else { break }
            let role = parts[0] as? String ?? ""
            if role == kAXWindowRole || role == kAXApplicationRole { return (area, address, true) }
            if role == "AXWebArea" {
                area = node
                if address.isEmpty { address = Places.address(parts[2] as? URL) }
            }
            guard CFGetTypeID(parts[1]) == AXUIElementGetTypeID() else { break }
            node = parts[1] as! AXUIElement
        }
        return (area, address, false)
    }

    /// The button that Return in a web field can press, when it calls for a yes. No app says which one it is, so the names of the
    /// buttons around the field have to. Empty when there is none, nil when the page could not be read in time.
    static func button(around field: AXUIElement, in page: AXUIElement, _ target: Target) -> String? {
        let limit = hostTime() + 0.2, reach = Consequence.reach(target)
        func read(_ forwards: Bool, _ count: Int) -> (names: [[String]], isWhole: Bool) {
            let (found, isWhole) = buttons(from: field, in: page, forwards: forwards, count, until: limit)
            var names: [[String]] = []
            for button in found {
                guard hostTime() < limit else { return (names, false) }
                names.append(self.names(of: button))
            }
            return (names, isWhole)
        }
        // Those in front are only a few, except where money is paid.
        let before = read(false, reach.before), after = read(true, reach.after)
        return Consequence.pressed(after.names, before.names, isWhole: after.isWhole && before.isWhole, on: target)
    }

    /// The nearest buttons behind or in front of a field, in reading order. `isWhole` means that nothing cut the search short.
    private static func buttons(from field: AXUIElement, in page: AXUIElement, forwards: Bool, _ count: Int, until limit: TimeInterval) -> (found: [AXUIElement], isWhole: Bool) {
        // Browsers can list them in one answer.
        let query: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXDirection": forwards ? "AXDirectionNext" : "AXDirectionPrevious", "AXStartElement": field,
                                    "AXResultsLimit": count, "AXImmediateDescendantsOnly": false, "AXVisibleOnly": false]
        var answer: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &answer) == .success,
           let found = answer as? [AXUIElement] { return (found, true) }
        return climb(from: field, in: page, forwards: forwards, count, until: limit)
    }

    /// The same for a browser that cannot search: whatever stands beside the field, then beside what holds it, and so on.
    static func climb(from field: AXUIElement, in page: AXUIElement, forwards: Bool, _ count: Int, until limit: TimeInterval) -> (found: [AXUIElement], isWhole: Bool) {
        func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        var found: [AXUIElement] = [], node = field
        while !CFEqual(node, page) {
            guard hostTime() < limit, let parent = element(node, kAXParentAttribute) else { return (found, false) }
            let all = children(parent)
            guard let place = all.firstIndex(where: { CFEqual($0, node) }) else { return (found, false) }
            // The last of these is looked at next.
            var open = forwards ? all[(place + 1)...].reversed() : Array(all[..<place])
            while let next = open.popLast() {
                guard hostTime() < limit else { return (found, false) }
                let role = string(next, kAXRoleAttribute)
                if role == "AXButton" {
                    found.append(next)
                    if found.count >= count { return (found, true) }
                } else if !["AXStaticText", "AXImage", "AXLink"].contains(role) {
                    open += forwards ? children(next).reversed() : children(next)
                }
            }
            node = parent
        }
        return (found, true)
    }

    /// The title and the description of a control, in one question to its app.
    private static func names(of control: AXUIElement) -> [String] {
        var answer: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(control, [kAXTitleAttribute, kAXDescriptionAttribute] as CFArray, [], &answer) == .success else { return [] }
        return (answer as? [AnyObject] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var frame = CGRect.zero
        guard let value = value(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &frame) else { return nil }
        return frame
    }

    /// Where a file in Finder is. In a list, only the name in its row knows.
    private static func place(of element: AXUIElement) -> URL? {
        func address(_ element: AXUIElement) -> URL? { (value(element, kAXURLAttribute) as? NSURL)?.filePathURL }
        var node = element
        for _ in 0..<4 {
            if let found = address(node) { return found }
            if string(node, kAXRoleAttribute) == kAXRowRole {
                let cells = value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
                return cells.prefix(2).lazy.flatMap { value($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }.compactMap(address).first
            }
            guard let parent = Self.element(node, kAXParentAttribute) else { break }
            node = parent
        }
        return nil
    }

    /// The files that are selected in Finder.
    static func select(in app: AXUIElement, _ target: inout Target) {
        if let list = element(app, kAXFocusedUIElementAttribute) { read(chosen(in: list), into: &target) }
    }

    private static func chosen(in list: AXUIElement) -> [AXUIElement] {
        [kAXSelectedChildrenAttribute, kAXSelectedRowsAttribute].lazy.compactMap { value(list, $0) as? [AXUIElement] }.first { !$0.isEmpty } ?? []
    }

    /// The files that go along when the one at `point` is dragged: all that are selected in its list, if it is one of them. Its window
    /// need not be in front, and it can be any of a hundred, so neither the keyboard nor its name can answer this.
    static func selection(at point: CGPoint) async -> Target? {
        let windows = windows(at: point).map(\.pid), dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        return await limited(to: 0.4, otherwise: nil) {
            guard let element = reach(point, windows, dock).element else { return nil }
            return along(element)
        }
    }

    static func along(_ item: AXUIElement) -> Target? {
        var target = Target(), way = [item]
        while way.count < 8, let parent = element(way[way.count - 1], kAXParentAttribute) { way.append(parent) }
        for list in way.dropFirst() {
            let chosen = chosen(in: list)
            guard !chosen.isEmpty else { continue }
            // Depending on the view, what is selected can be another part of the same file.
            let limit = hostTime() + 0.1, own = place(of: item)
            if chosen.contains(where: { one in way.contains { CFEqual($0, one) } })
                || own != nil && chosen.contains(where: { hostTime() < limit && place(of: $0) == own }) { read(chosen, into: &target) }
            else if hostTime() >= limit { return nil }
            break
        }
        return target
    }

    private static func read(_ chosen: [AXUIElement], into target: inout Target) {
        let limit = hostTime() + 0.08
        let words = chosen.prefix(8).map { item -> [String] in
            var queue = [item], next = 0, names: [String] = []
            while next < queue.count, next < 12, hostTime() < limit {
                names += ["AXFilename", kAXTitleAttribute, kAXValueAttribute].map { string(queue[next], $0) }.filter { !$0.isEmpty }
                queue += value(queue[next], kAXChildrenAttribute) as? [AXUIElement] ?? []
                next += 1
            }
            return names
        }
        target.selected = words.flatMap(\.self)
        target.files = words.compactMap(\.first)
        target.fileCount = chosen.count
    }

    /// The front app, its window title and the file or folder it shows, for the model's orientation.
    static func front() async -> (pid: pid_t, text: String) {
        guard let front = NSWorkspace.shared.frontmostApplication else { return (0, "") }
        let (pid, name) = (front.processIdentifier, clean(front.localizedName ?? ""))
        let shown = await limited(to: 0.08, otherwise: name) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.06)
            guard let window = element(app, kAXFocusedWindowAttribute) else { return name }
            let title = string(window, kAXTitleAttribute), file = string(window, kAXDocumentAttribute)
            let path = file.hasPrefix("file://") ? URL(string: file).map { ", file " + short($0.path(percentEncoded: false)) } ?? "" : ""
            return (title.isEmpty || title == name ? name : "\(name) — \(title.prefix(80))") + path
        }
        guard front.bundleIdentifier == "com.apple.finder", let folder = await folder() else { return (pid, shown) }
        return (pid, shown + ", folder " + short(folder))
    }

    /// The home folder as `~`, which also keeps the user's account name out of it.
    private static func short(_ path: String) -> String {
        let home = NSHomeDirectory(), path = clean(path)
        return String((path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path).prefix(200))
    }

    /// The folder in Finder's front window. Finder does not name it, but each file in the list knows its place.
    static func folder() async -> String? {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
        let pid = finder.processIdentifier
        return await limited(to: 0.08, otherwise: nil) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.06)
            guard let list = element(app, kAXFocusedUIElementAttribute), Places.isList(string(list, kAXRoleAttribute)),
                  let window = element(app, kAXFocusedWindowAttribute) else { return nil }
            var queue = [list], next = 0
            while next < queue.count, next < 30 {
                if let url = (value(queue[next], kAXURLAttribute) as? NSURL)?.filePathURL {
                    // A search or an opened subfolder shows files of other folders.
                    let folder = url.deletingLastPathComponent().path
                    return FileManager.default.displayName(atPath: folder) == string(window, kAXTitleAttribute) ? folder : nil
                }
                queue += (value(queue[next], kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(6)
                next += 1
            }
            return nil
        }
    }

    /// Titles come from pages and files, so one must not be able to start a line of its own.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.union(.newlines).contains(scalar) ? " " : scalar
        })).trimmingCharacters(in: .whitespaces)
    }

    /// The last part of a field's text. A terminal's field holds everything it ever showed.
    private static func text(of element: AXUIElement) -> String {
        guard let count = value(element, kAXNumberOfCharactersAttribute) as? Int else { return "" }
        if count <= 2000 { return value(element, kAXValueAttribute) as? String ?? "" }
        var range = CFRange(location: count - 1000, length: 1000), result: CFTypeRef?
        guard let place = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, place, &result) == .success
        else { return "" }
        return result as? String ?? ""
    }

    static var frontPID: pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }

    /// The window with an app's settings can be closed but not minimised. That was so in all seven apps that were looked at.
    /// A floating panel, such as the one for colours, belongs to the document.
    private static func isSettings(_ window: AXUIElement) -> Bool {
        guard [kAXStandardWindowSubrole, kAXDialogSubrole].contains(string(window, kAXSubroleAttribute)),
              element(window, kAXCloseButtonAttribute) != nil, let button = element(window, kAXMinimizeButtonAttribute) else { return false }
        return value(button, kAXEnabledAttribute) as? Bool == false && value(window, "AXFullScreen") as? Bool != true
    }

    /// Chrome draws the list with a window of its own, which is neither a normal window nor a dialog.
    private static func isSuggested(_ start: AXUIElement) -> Bool {
        guard let window = element(start, kAXWindowAttribute), string(window, kAXSubroleAttribute) == kAXUnknownSubrole else { return false }
        var node: AXUIElement? = start
        for _ in 0..<10 {
            guard let current = node else { return false }
            if [kAXListRole, "AXListBox"].contains(string(current, kAXRoleAttribute)) { return true }
            node = element(current, kAXParentAttribute)
        }
        return false
    }

    static func base(_ pid: pid_t, name: String) -> Target {
        let app = NSRunningApplication(processIdentifier: pid)
        return Target(pid: pid, app: clean(app?.localizedName ?? name), bundle: app?.bundleIdentifier ?? "")
    }

    /// A label is often on a parent: the text inside a button, or an image inside a link.
    /// Returns what it went through, from the innermost part to the control itself.
    @discardableResult static func describe(_ start: AXUIElement, into target: inout Target) -> [AXUIElement] {
        var node: AXUIElement? = start, parts: [AXUIElement] = []
        for depth in 0..<4 {
            guard let current = node else { return parts }
            let role = string(current, kAXRoleAttribute)
            if depth > 0, ["AXWindow", "AXWebArea", "AXScrollArea", "AXApplication", "AXGroup", ""].contains(role), !target.names.isEmpty { return parts }
            parts.append(current)
            let subrole = string(current, kAXSubroleAttribute)
            if subrole == kAXSecureTextFieldSubrole { target.secure = true }
            if subrole == kAXFullScreenButtonSubrole || subrole == kAXZoomButtonSubrole { target.enlarges = true }
            var names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute]
                .map { string(current, $0) }
                + (role == "AXStaticText" ? [string(current, kAXValueAttribute)] : [])
            // The switches in System Settings have no name of their own, only a label beside them.
            if role == "AXCheckBox", names[0].isEmpty, names[1].isEmpty { names[0] = caption(of: current) }
            target.names += names.filter { !$0.isEmpty && $0.count <= 200 && !target.names.contains($0) }
            let control = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                           "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXTabGroup", "AXMenuBarItem"].contains(role)
            if target.role.isEmpty || control { target.role = subrole == kAXSearchFieldSubrole ? "AXSearchField" : role }
            if role == "AXLink" { target.link = value(current, kAXURLAttribute) as? URL }
            if subrole == "AXTabButton" { target.tab = true }
            if role == "AXCheckBox" { target.isOn = (value(current, kAXValueAttribute) as? NSNumber).map { $0.intValue == 1 } }
            if control { return parts }
            node = element(current, kAXParentAttribute)
        }
        return parts
    }

    static func caption(of field: AXUIElement) -> String {
        element(field, kAXTitleUIElementAttribute).map { title in [kAXValueAttribute, kAXTitleAttribute].map { string(title, $0) }.first { !$0.isEmpty } ?? "" } ?? ""
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func string(_ element: AXUIElement, _ name: String) -> String {
        (value(element, name) as? String).map(clean) ?? ""
    }

    static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = value(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Another app can hang while it answers. The work is left behind when time runs out.
    static func limited<T: Sendable>(to seconds: TimeInterval, otherwise: T, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let open = OSAllocatedUnfairLock(initialState: true)
            let finish: @Sendable (T) -> Void = { value in
                if open.withLock({ state in defer { state = false }; return state }) { continuation.resume(returning: value) }
            }
            DispatchQueue.global(qos: .userInteractive).async { finish(work()) }
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds) { finish(otherwise) }
        }
    }
}

/// Notices the user's own clicks, keys and scrolling. Pointer movement alone is not a takeover.
public final class UserWatch: @unchecked Sendable {
    public enum Act: String, Sendable { case click, key, scroll, escape }

    private let heard: @Sendable (Act, CGPoint) -> Void
    private let state = OSAllocatedUnfairLock<(tap: CFMachPort?, loop: CFRunLoop?)>(uncheckedState: (nil, nil))

    public init(heard: @escaping @Sendable (Act, CGPoint) -> Void) { self.heard = heard }
    deinit { stop() }

    /// Whether Volaire itself made this event.
    public static func isOwn(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUserData) == Hands.tag }

    /// False when macOS refuses, which means Accessibility access is missing.
    public func start() -> Bool {
        if state.withLockUnchecked({ $0.tap != nil }) { return true }
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let owner = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: { _, type, event, context in
            if let context { Unmanaged<UserWatch>.fromOpaque(context).takeUnretainedValue().receive(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: owner) else { return false }
        state.withLockUnchecked { $0.tap = tap }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            guard let tap = state.withLockUnchecked({ $0.tap }) else { ready.signal(); return }
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            state.withLockUnchecked { $0.loop = loop }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "app.volaire.user"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    public func stop() {
        let (tap, loop) = state.withLockUnchecked { state in
            defer { state = (nil, nil) }
            return state
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop) }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = state.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard !Self.isOwn(event) else { return }
        let act: Act
        switch type {
        case .keyDown:
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            // Volaire's own shortcuts, Option-Shift with Space or Return, are orders and not a takeover.
            if [kVK_Space, kVK_Return].contains(code), event.flags.isSuperset(of: [.maskAlternate, .maskShift]) { return }
            act = code == kVK_Escape ? .escape : .key
        case .scrollWheel: act = .scroll
        default: act = .click
        }
        heard(act, event.location)
    }
}
