import AppKit
@preconcurrency import ApplicationServices
import Foundation
import os

/// What the front app has under a name.
public enum Found: Equatable, Sendable {
    /// The only control that is called so. `place` is where to click it, `area` all of it.
    case one(place: CGPoint, area: CGRect)
    case none
    case several(Int)
    /// It is there but cannot be used yet.
    case dimmed
    /// It is there, but scrolled out of sight or covered.
    case hidden
    /// The app says too little about its window to be sure, or not in time.
    case silent
}

/// A command from the menu bar.
public enum Command: Equatable, Sendable {
    case found(Target)
    /// The names that are there instead, if they are worth telling.
    case missing(String, among: [String])
    /// There twice in the same menu.
    case several(String)
    case dimmed
    case silent
}

/// The name the model wrote, and how well a control's own name fits it.
struct Label {
    let text: String
    private let exact: String, plain: String

    init(_ text: String) {
        self.text = text.trimmingCharacters(in: CharacterSet(charactersIn: " …"))
        exact = Self.strip(text)
        plain = Wording.plain(text)
    }

    var isEmpty: Bool { exact.isEmpty }
    var longestWord: String? { text.split(whereSeparator: \.isWhitespace).map(String.init).max { $0.count < $1.count } }

    /// 0 for the same name, 1 for the same words, 2 for the same name with a state after it, such as “Inbox, 12 unread”.
    func fit(_ name: String) -> Int? {
        guard !name.isEmpty, name.count <= 300 else { return nil }
        let name = Self.strip(name)
        if name == exact { return 0 }
        if !plain.isEmpty, Wording.plain(name) == plain { return 1 }
        guard name.hasPrefix(exact) else { return nil }
        // “Format Painter” is not “Format”, and “Photos 2024” is not “Photos”.
        return name.dropFirst(exact.count).contains(/^\s*([,:·•]|\(\d)/) ? 2 : nil
    }

    func fit(_ names: [String]) -> Int? { names.compactMap(fit).min() }

    /// Without what only decorates a name: the dots of a command that asks more, the colon after a label.
    private static func strip(_ text: String) -> String {
        let text = Wording.fold(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " …:*\"“”")).replacing(#/\s*\.\.\.$/#) { _ in "" }
    }
}

/// Finds controls by their names. Nothing here clicks, and nothing is guessed: two controls with one name are two, not one.
extension Probe {
    struct Item {
        let element: AXUIElement
        let role: String
        let fit: Int
        let frame: CGRect
        let isEnabled: Bool
        /// Something to press or to write into, rather than a text beside it.
        let isControl: Bool
    }

    /// Everything in the front window that is called `name`.
    struct Search {
        var items: [Item] = []
        /// How many things have a name at all.
        var named = 0
        var isWhole = true
        var pages: [AXUIElement] = []
    }

    /// `scrolling` brings a control of a page into sight that is there but out of it.
    static func find(_ name: String, scrolling: Bool) async -> Found {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return .silent }
        let pid = front.processIdentifier, bundle = front.bundleIdentifier ?? ""
        return await limited(to: 1.3, otherwise: .silent) { find(Label(name), pid, bundle, scrolling: scrolling) }
    }

    static func find(_ label: Label, _ pid: pid_t, _ bundle: String, scrolling: Bool) -> Found {
        guard !label.isEmpty else { return .none }
        let app = AXUIElementCreateApplication(pid), limit = hostTime() + 1
        AXUIElementSetMessagingTimeout(app, 0.4)
        // An open menu takes every click, so nothing else counts.
        let menus = menus(of: pid, app)
        guard menus.isEmpty else {
            let items = menus.flatMap { items(in: $0, label) }
            guard let best = items.map(\.fit).min() else { return .none }
            let fits = items.filter { $0.fit == best }
            guard fits.count == 1 else { return .several(fits.count) }
            return fits[0].isEnabled ? .one(place: CGPoint(x: fits[0].frame.midX, y: fits[0].frame.midY), area: fits[0].frame) : .dimmed
        }
        let search = search(label, app, bundle, until: limit)
        guard let result = choose(search.items, label, app) else {
            guard search.isWhole, search.named > 2 || !search.pages.isEmpty else { return .silent }
            // On a page it can be further down.
            let below = search.pages.flatMap { seek(label, on: $0, visible: false, until: limit).items }
            let best = below.map(\.fit).min(), fits = below.filter { $0.fit == best }
            let controls = fits.contains(where: \.isControl) ? fits.filter(\.isControl) : fits
            guard let item = single(controls) else { return controls.isEmpty ? .none : .several(controls.count) }
            if scrolling, hostTime() < limit { AXUIElementPerformAction(item.element, "AXScrollToVisible" as CFString) }
            return .hidden
        }
        guard search.isWhole else { return .silent }
        guard case .one(let place, let area) = result else { return result }
        // Another one further down the page makes the name unclear just as well.
        for page in search.pages {
            let all = seek(label, on: page, visible: false, until: limit).items, best = all.map(\.fit).min(), same = all.filter { $0.fit == best && $0.isControl }
            if same.count > 1, single(same) == nil { return .several(same.count) }
        }
        // What still slides into place would be missed.
        usleep(25_000)
        guard let item = search.items.first(where: { $0.frame == area }), frame(of: item.element) == area else { return .none }
        return .one(place: place, area: area)
    }

    /// The one that a click would reach. Nil when nothing with that name can be clicked.
    private static func choose(_ items: [Item], _ label: Label, _ app: AXUIElement) -> Found? {
        var covered = false
        for fit in 0...2 {
            let fits = items.filter { $0.fit == fit }
            guard !fits.isEmpty else { continue }
            guard fits.count <= 40 else { return .several(fits.count) }
            let seen = fits.compactMap { item in place(of: item, app).map { (item, $0) } }
            covered = covered || seen.isEmpty
            // The text beside a field has the same name as the field.
            let best = seen.contains { $0.0.isControl } ? seen.filter { $0.0.isControl } : seen
            guard !best.isEmpty else { continue }
            guard let item = single(best.map(\.0)), let place = best.first(where: { $0.0.frame == item.frame })?.1 else { return .several(best.count) }
            return item.isEnabled ? .one(place: place, area: item.frame) : .dimmed
        }
        return nil
    }

    /// One thing often shows up as several: a link, the heading in it and the text in that. Two links to the same page do the same.
    private static func single(_ items: [Item]) -> Item? {
        guard let small = items.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
        let middle = CGPoint(x: small.frame.midX, y: small.frame.midY)
        if items.allSatisfy({ $0.frame.contains(middle) }) { return small }
        let links = Set(items.map { $0.role == "AXLink" ? Places.address(value($0.element, kAXURLAttribute) as? URL) + "|" + ((value($0.element, kAXURLAttribute) as? URL)?.absoluteString ?? "") : "" })
        return links.count == 1 && links.first != "" && links.first != "|" ? items[0] : nil
    }

    /// Where a click reaches it: its middle, or the start of a link that runs over two lines.
    private static func place(of item: Item, _ app: AXUIElement) -> CGPoint? {
        let frame = item.frame
        guard frame.width >= 2, frame.height >= 2 else { return nil }
        let start = CGPoint(x: frame.minX + min(10, frame.width / 4), y: frame.minY + min(9, frame.height / 2))
        return [CGPoint(x: frame.midX, y: frame.midY), start].first { reaches(item.element, at: $0, app) }
    }

    private static func reaches(_ item: AXUIElement, at point: CGPoint, _ app: AXUIElement) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var found: AXUIElement?, pid: pid_t = 0
        AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found)
        if let found { AXUIElementGetPid(found, &pid) }
        // Volaire's own panel lets clicks through.
        if found == nil || pid == getpid() { AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found) }
        guard let hit = found else { return false }
        func climbs(from low: AXUIElement, to high: AXUIElement, _ steps: Int) -> Bool {
            var node: AXUIElement? = low
            for _ in 0..<steps {
                guard let current = node else { return false }
                if CFEqual(current, high) { return true }
                node = element(current, kAXParentAttribute)
            }
            return false
        }
        if climbs(from: hit, to: item, 12) { return true }
        // Some apps answer with the button around a text, others with everything at once.
        return !Places.vague.contains(string(hit, kAXRoleAttribute)) && climbs(from: item, to: hit, 6)
    }

    // MARK: Windows

    private static var details: CFArray { [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXFrame", kAXEnabledAttribute, kAXChildrenAttribute] as CFArray }

    static func search(_ label: Label, _ app: AXUIElement, _ bundle: String, until limit: TimeInterval) -> Search {
        var search = Search()
        guard let front = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return search }
        var stack = [sheet(of: front) ?? front], count = 0
        // Palettes and popovers can be windows of their own. Another document is not meant.
        for window in value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] where !CFEqual(window, front) {
            if [kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole, kAXDialogSubrole, kAXSystemDialogSubrole].contains(string(window, kAXSubroleAttribute)) { stack.append(window) }
        }
        while let node = stack.popLast() {
            count += 1
            guard count < 9000, hostTime() < limit else { search.isWhole = false; break }
            var answer: CFArray?
            let error = AXUIElementCopyMultipleAttributeValues(node, details, [], &answer)
            // What did not answer in time could have the same name.
            if error == .cannotComplete { search.isWhole = false }
            guard error == .success, let parts = answer as? [AnyObject], parts.count == 8 else { continue }
            let role = parts[0] as? String ?? ""
            if role == "AXWebArea" {
                search.pages.append(node)
                let found = seek(label, on: node, visible: true, until: limit)
                search.items += found.items
                search.named += found.named
                search.isWhole = search.isWhole && found.isWhole
                continue
            }
            add(node, role, parts, label, bundle, &search)
            guard !["AXStaticText", "AXTextArea", "AXScrollBar", "AXImage"].contains(role) || bundle == "com.apple.finder", let children = parts[7] as? [AXUIElement] else { continue }
            stack += visible(children, of: node, role)
        }
        return search
    }

    /// A sheet blocks the window it belongs to.
    private static func sheet(of window: AXUIElement) -> AXUIElement? {
        var sheet: AXUIElement?, node = window
        for _ in 0..<4 {
            guard let next = (value(node, kAXChildrenAttribute) as? [AXUIElement])?.prefix(40).first(where: { string($0, kAXRoleAttribute) == kAXSheetRole }) else { break }
            (sheet, node) = (next, next)
        }
        return sheet
    }

    /// A list of thousands is only as long as what one sees of it.
    private static func visible(_ children: [AXUIElement], of node: AXUIElement, _ role: String) -> [AXUIElement] {
        guard children.count > 60, Places.isList(role) else { return children }
        guard let rows = (value(node, kAXVisibleRowsAttribute) ?? value(node, kAXVisibleChildrenAttribute)) as? [AXUIElement], !rows.isEmpty else { return children }
        return rows + [element(node, kAXHeaderAttribute)].compactMap(\.self)
    }

    private static func add(_ node: AXUIElement, _ role: String, _ parts: [AnyObject], _ label: Label, _ bundle: String, _ search: inout Search) {
        guard !["AXWindow", kAXSheetRole, "AXApplication", "AXScrollArea", "AXSplitGroup", "AXWebArea"].contains(role) else { return }
        var names = [parts[1], parts[2], parts[3]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        let isFile = bundle == "com.apple.finder" && ["AXTextField", "AXImage"].contains(role)
        if isFile { names += ["AXFilename", kAXValueAttribute].map { string(node, $0) }.filter { !$0.isEmpty } }
        else if role == "AXStaticText" { names += [string(node, kAXValueAttribute)].filter { !$0.isEmpty } }
        else if names.isEmpty, Places.isText(role) || Places.opensMenu(role) { names += [caption(of: node)].filter { !$0.isEmpty } }
        // An icon often has no more than the hint that appears over it.
        if names.isEmpty, let hint = parts[4] as? String, !hint.isEmpty { names = [hint] }
        guard !names.isEmpty else { return }
        search.named += 1
        // “Report, final” is another file than “Report”.
        guard let fit = label.fit(names), !isFile || fit < 2, let frame = rect(parts[5]) else { return }
        let isControl = !isFile && (Places.pressable(role) || Places.isText(role) || ["AXSlider", "AXIncrementor", "AXColorWell", "AXTab"].contains(role))
        search.items.append(Item(element: node, role: role, fit: fit, frame: frame, isEnabled: parts[6] as? Bool ?? true, isControl: isControl))
    }

    private static func rect(_ value: AnyObject) -> CGRect? {
        var frame = CGRect.zero
        guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &frame) else { return nil }
        return frame
    }

    // MARK: Pages

    /// Browsers can look a text up themselves, which takes one question instead of thousands.
    private static func seek(_ label: Label, on page: AXUIElement, visible: Bool, until limit: TimeInterval) -> Search {
        var search = Search()
        AXUIElementSetMessagingTimeout(page, 0.6)
        func ask(_ text: String) -> [AXUIElement]? {
            let query: [String: Any] = ["AXSearchKey": "AXAnyTypeSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": most,
                                        "AXImmediateDescendantsOnly": false, "AXVisibleOnly": visible, "AXSearchText": text]
            var answer: CFTypeRef?
            let error = AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &answer)
            // A page that is too busy to search is too busy to be walked through.
            if error == .cannotComplete { isBusy = true; return [] }
            return error == .success ? answer as? [AXUIElement] ?? [] : nil
        }
        let most = 200
        var isBusy = false
        guard var nodes = ask(label.text) else { return walk(page, label, until: limit) }
        // The page can write the same name with other spaces or dots.
        if nodes.isEmpty, let word = label.longestWord, word != label.text { nodes = ask(word) ?? [] }
        search.isWhole = nodes.count < most && !isBusy
        for node in nodes {
            guard hostTime() < limit else { search.isWhole = false; break }
            var answer: CFArray?
            let error = AXUIElementCopyMultipleAttributeValues(node, details, [], &answer)
            if error == .cannotComplete { search.isWhole = false }
            guard error == .success, let parts = answer as? [AnyObject], parts.count == 8 else { continue }
            let role = parts[0] as? String ?? ""
            // A group that is only called so takes no clicks of its own.
            if role != "AXGroup" { add(node, role, parts, label, "", &search) }
        }
        return search
    }

    /// The same for a page that cannot search.
    private static func walk(_ page: AXUIElement, _ label: Label, until limit: TimeInterval) -> Search {
        var search = Search(), stack = [page]
        while let node = stack.popLast() {
            guard hostTime() < limit else { search.isWhole = false; break }
            var answer: CFArray?
            let error = AXUIElementCopyMultipleAttributeValues(node, details, [], &answer)
            if error == .cannotComplete { search.isWhole = false }
            guard error == .success, let parts = answer as? [AnyObject], parts.count == 8 else { continue }
            let role = parts[0] as? String ?? ""
            if role != "AXGroup" { add(node, role, parts, label, "", &search) }
            if role != "AXStaticText" { stack += parts[7] as? [AXUIElement] ?? [] }
        }
        return search
    }

    // MARK: Menus

    /// The menus that are open now, such as the one of a right click.
    private static func menus(of pid: pid_t, _ app: AXUIElement) -> [AXUIElement] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowLayer as String] as? Int == 101,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), bounds.height > 12 else { return nil }
            var hit: AXUIElement?
            AXUIElementCopyElementAtPosition(app, Float(bounds.midX), Float(bounds.minY + min(16, bounds.height / 2)), &hit)
            for _ in 0..<5 {
                guard let current = hit else { return nil }
                if string(current, kAXRoleAttribute) == kAXMenuRole { return current }
                hit = element(current, kAXParentAttribute)
            }
            return nil
        }
    }

    private static func items(in menu: AXUIElement, _ label: Label) -> [Item] {
        ((value(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? []).compactMap { item -> Item? in
            guard let fit = label.fit([string(item, kAXTitleAttribute), string(item, kAXDescriptionAttribute)]), let frame = frame(of: item) else { return nil }
            return Item(element: item, role: "AXMenuItem", fit: fit, frame: frame, isEnabled: value(item, kAXEnabledAttribute) as? Bool ?? true, isControl: true)
        }
    }

    // MARK: The menu bar

    static func command(_ path: [String]) async -> Command {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return .silent }
        let known = base(front.processIdentifier, name: front.localizedName ?? "")
        return await limited(to: 1, otherwise: .silent) {
            let app = AXUIElementCreateApplication(known.pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            let (item, answer) = entry(path, app)
            guard let item else { return answer }
            var target = known
            describe(item, into: &target)
            menu(around: item, &target)
            if target.bundle == "com.apple.finder" { select(in: app, &target) }
            if let window = element(app, kAXFocusedWindowAttribute) {
                target.window = string(window, kAXTitleAttribute)
                if Places.isBrowser(target.bundle), let focus = element(app, kAXFocusedUIElementAttribute) { target.page = page(around: focus, until: hostTime() + 0.1).address }
            }
            return .found(target)
        }
    }

    /// What a menu item says about itself besides its name.
    static func menu(around item: AXUIElement, _ target: inout Target) {
        // 16 is the Globe key, which only runs what macOS itself offers.
        let held = value(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
        if held & 16 == 0, let key = string(item, kAXMenuItemCmdCharAttribute).lowercased().first ?? (value(item, kAXMenuItemCmdVirtualKeyAttribute) as? Int).flatMap({ [51: "⌫", 36: "↩", 117: "⌦"][$0]?.first }) {
            var modifiers: Set<Chord.Modifier> = held & 8 == 0 ? [.command] : []
            for (bit, modifier) in [(1, Chord.Modifier.shift), (2, .option), (4, .control)] where held & bit != 0 { modifiers.insert(modifier) }
            let names: [Character: String] = ["\r": "return", "↩": "return", "\u{3}": "return", "\u{8}": "delete", "\u{7F}": "delete", "⌫": "delete", "⌦": "forwarddelete"]
            target.shortcut = Chord(names[key] ?? String(key), modifiers)
        }
        var node = element(item, kAXParentAttribute)
        for _ in 0..<8 {
            guard let current = node, string(current, kAXRoleAttribute) != kAXMenuBarRole else { break }
            let title = string(current, kAXTitleAttribute)
            if !title.isEmpty { target.menus.append(title) }
            node = element(current, kAXParentAttribute)
        }
    }

    /// Runs the command. False when it did not come to that.
    static func choose(_ path: [String]) async -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return false }
        let pid = front.processIdentifier, limit = hostTime() + 0.6, pressed = OSAllocatedUnfairLock(initialState: false)
        let answer = await limited(to: 0.8, otherwise: Bool?.none) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            // What is found too late must not run behind the user's back.
            guard let item = entry(path, app).item, hostTime() < limit else { return false }
            pressed.withLock { $0 = true }
            return [.success, .cannotComplete].contains(AXUIElementPerformAction(item, kAXPressAction as CFString))
        }
        // Some commands answer only when the window they open is closed again. They have run all the same.
        return answer ?? pressed.withLock { $0 }
    }

    private static func entry(_ path: [String], _ app: AXUIElement) -> (item: AXUIElement?, answer: Command) {
        guard var here = element(app, kAXMenuBarAttribute) else { return (nil, .silent) }
        for (depth, name) in path.enumerated() {
            let label = Label(name)
            // The first menu is Apple's own, which can restart the Mac.
            let entries = ((value(here, kAXChildrenAttribute) as? [AXUIElement]) ?? []).dropFirst(depth == 0 ? 1 : 0)
                .map { (item: $0, title: string($0, kAXTitleAttribute)) }.filter { !$0.title.isEmpty }
            let fits = entries.compactMap { entry in label.fit(entry.title).map { (entry.item, $0) } }, best = fits.map(\.1).min()
            let chosen = fits.filter { $0.1 == best }
            if chosen.count > 1 { return (nil, .several(name)) }
            guard let item = chosen.first?.0 else { return (nil, .missing(name, among: entries.map(\.title))) }
            if depth == path.count - 1 { return value(item, kAXEnabledAttribute) as? Bool == false ? (nil, .dimmed) : (item, .silent) }
            guard let menu = (value(item, kAXChildrenAttribute) as? [AXUIElement])?.first else { return (nil, .missing(path[depth + 1], among: [])) }
            here = menu
        }
        return (nil, .silent)
    }
}
