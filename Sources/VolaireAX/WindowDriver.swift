import AppKit
import ApplicationServices

/// Owns the capability for exactly one snapshot. Only immutable display data
/// ever leaves the actor. All native calls, including the last check before
/// dispatch, run in the caller's cancellable task on the actor's executor.
public actor WindowDriver: WindowDriving {
    private struct AppReadIssue: LocalizedError {
        let app, detail: String
        var errorDescription: String? { "\(app) · \(detail)" }
    }

    private struct Node {
        let ref: AXUIElement
        let raw: RawElement
        let observed: ObservedElement
    }

    private struct BoundWindow {
        let choice: AppChoice
        let process: NSRunningApplication
        let root, window: AXUIElement
        let title: String
        let report: WindowReport
        let nodes: [Node]
        let bindings: [Binding]
        let selections: [Selection]?
        let hasProtectedContent: Bool
    }

    private struct Selection {
        let container: AXUIElement
        let key: String
        let items: [AXUIElement]
        let context: [Node]
    }

    private struct Binding {
        let target: WindowTarget
        let node: Node
        let selectRow: Bool
    }

    private var active: [BoundWindow] = []
    private var observation: WorkspaceFrame?
    private var writing = false
    private struct DesktopEdit {
        let process: NSRunningApplication
        let window, field: AXUIElement
        let title, label, identifier, text: String
    }
    private var lastEdit: DesktopEdit?

    public init() {}

    /// Explicit user action. A running app may have no document window
    /// until macOS receives a reopen event. Never derived from model text.
    @MainActor public static func show(_ app: AppChoice) async throws {
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        guard WindowReader.applications().contains(app),
              let process = NSRunningApplication(processIdentifier: app.id),
              let url = process.bundleURL, url.isFileURL,
              !Redaction.isSensitiveApp(bundleID: app.bundleID) else { throw WindowReaderError.appNotFound }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.createsNewApplicationInstance = false
        let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        guard opened == process else { throw WindowReaderError.appNotFound }
    }

    public func clear() {
        active = []
        observation = nil
    }

    public func read(_ apps: [AppChoice]) throws -> WorkspaceFrame {
        guard !writing else { throw WindowOperationError.busy }
        clear()
        guard (1...4).contains(apps.count), Set(apps.map(\.id)).count == apps.count else {
            throw WindowOperationError.scope
        }
        return try publish(apps.map { choice in
            do { return try capture(choice) }
            catch let error as WindowReaderError where error == .noWindow {
                throw AppReadIssue(app: choice.name, detail: error.localizedDescription)
            } catch WindowOperationError.busy {
                throw AppReadIssue(app: choice.name, detail: WindowOperationError.busy.localizedDescription)
            }
        })
    }

    private func snapshot(_ windows: [BoundWindow]) -> WorkspaceFrame {
        let controls = windows.flatMap { $0.bindings.map(\.target) }
        return WorkspaceFrame(windows: windows.map(\.report), targets: controls.filter { !$0.verbs.isEmpty },
                              selectedRadios: controls.filter { $0.verbs.isEmpty })
    }

    private func publish(_ windows: [BoundWindow]) throws -> WorkspaceFrame {
        try Task.checkCancellation()
        let frame = snapshot(windows)
        active = windows
        observation = frame
        return frame
    }

    public func perform(_ step: WindowStep) async throws -> WindowReceipt {
        try await perform(step, transfer: nil)
    }

    private func perform(_ step: WindowStep, transfer: PassageTransfer?, route: RouteAddress? = nil,
                         initial: BoundWindow? = nil) async throws -> WindowReceipt {
        guard !writing, let frame = observation, frame.id == step.frameID,
              let owner = active.firstIndex(where: { $0.bindings.contains { $0.target == step.target } }),
              let binding = active[owner].bindings.first(where: { $0.target == step.target }),
              binding.target.verbs.contains(step.verb) else { throw WindowOperationError.stale }
        let windows = active
        clear()
        writing = true
        defer { writing = false }

        // Re-read the source first. A list selection or an entire destination
        // record can change while a slow page is answering.
        if let transfer {
            guard step.verb == .replace, owner == 1, step.target == transfer.destination else {
                throw WindowOperationError.stale
            }
            try checkSource(transfer, frame: frame, windows: windows, route: route)
        } else {
            for (i, other) in windows.enumerated() where i != owner {
                let fresh = try capture(other.choice)
                try ensureCurrent(other, fresh, controlsOnly: step.verb != .replace)
                if step.verb == .replace { try ensureViewport(other, fresh) }
            }
        }
        let previous = windows[owner]
        let current = try capture(previous.choice)
        // A radio selection is addressed by the exact native control and
        // its state, even when a clock or a progress label updates nearby.
        let hasPage = previous.nodes.contains { $0.raw.role == "AXWebArea" }
        try ensureCurrent(previous, current, controlsOnly: !hasPage && step.verb == .select && step.target.role == "AXRadioButton")
        if hasPage { try ensureViewport(previous, current) }
        guard let live = current.bindings.first(where: { CFEqual($0.node.ref, binding.node.ref) }),
              live.node.observed == binding.node.observed, live.target.verbs.contains(step.verb),
              live.selectRow == binding.selectRow, live.target.label == binding.target.label else {
            throw WindowOperationError.stale
        }
        // A non-actionable twin may have appeared during the review.
        let freshFrame = WorkspaceFrame(windows: [current.report], targets: current.bindings.map(\.target))
        _ = try WindowStep(.act(live.target.id, step.verb, step.text), in: freshFrame)
        if transfer != nil {
            try AutomaticControls.validate(live.target, in: freshFrame)
            try validatePath(live, in: current)
            // A reused field can look identical after AXSelectedRows
            // changes. Check the selection captured at review as well.
            try validatePath(binding, in: previous)
        }
        if let initial {
            try requireOneWindow(current)
            guard sameWindow(initial, current), initial.title == current.title,
                  let first = initial.bindings.first(where: { CFEqual($0.node.ref, live.node.ref) }),
                  first.target.label == step.target.label, first.target.value == step.target.value
            else { throw WindowOperationError.stale }
            try validatePath(first, in: initial)
            lastEdit = nil
        }
        try dispatch(step, to: live, in: current, verifyTimeout: initial != nil)
        if initial != nil {
            // After a desktop write, read only the destination. Never cancel
            // the readback or post another action to recover a lost receipt.
            return try await Task { [self] in
                try await verifyDesktopWrite(step, live: live, owner: current)
            }.value
        }
        // A timeout does not establish whether a press landed. Only reads
        // are repeated. Never forward the same request to the app twice.
        do {
            for delay in [0, 45, 120, 240] {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                let next = try capture(current.choice)
                guard sameWindow(current, next) else {
                    guard step.verb == .press, current.process == next.process else { throw WindowOperationError.uncertain }
                    var updated = windows
                    updated[owner] = next
                    for (i, old) in windows.enumerated() where i != owner {
                        updated[i] = try capture(old.choice)
                        guard sameWindow(old, updated[i]) else { throw WindowOperationError.uncertain }
                    }
                    return WindowReceipt(frame: try publish(updated), effect: .changed)
                }
                let effect: WindowEffect
                if step.verb == .press {
                    guard EffectCheck.changed(current.report, next.report) else { continue }
                    effect = .changed
                } else {
                    guard let observed = next.nodes.first(where: { CFEqual($0.ref, live.node.ref) }),
                          observed.raw.role == live.node.raw.role,
                          observed.observed.label == live.node.observed.label,
                          observed.raw.identifier == live.node.raw.identifier,
                          !observed.raw.readFailed, !observed.observed.redacted,
                          EffectCheck.verified(step, value: observed.raw.value, selected: observed.raw.selected)
                    else { continue }
                    effect = .verified(observed.raw.value)
                }
                var refreshed = windows
                refreshed[owner] = next
                for (i, old) in windows.enumerated() where i != owner {
                    let fresh = try capture(old.choice)
                    guard sameWindow(old, fresh) else { throw WindowOperationError.uncertain }
                    refreshed[i] = fresh
                }
                return WindowReceipt(frame: try publish(refreshed), effect: effect)
            }
        } catch { throw WindowOperationError.uncertain }
        throw WindowOperationError.uncertain
    }

    private func sameWindow(_ a: BoundWindow, _ b: BoundWindow) -> Bool {
        !a.process.isTerminated && a.process == b.process && CFEqual(a.window, b.window)
    }

    private func ensureViewport(_ before: BoundWindow, _ after: BoundWindow) throws {
        guard before.nodes.count == after.nodes.count else { throw WindowOperationError.stale }
        for (a, b) in zip(before.nodes, after.nodes) {
            guard a.raw.frame == b.raw.frame,
                  a.raw.role != "AXWebArea" || CFEqual(a.ref, b.ref)
            else { throw WindowOperationError.stale }
        }
    }

    private func ensureCurrent(_ before: BoundWindow, _ after: BoundWindow, controlsOnly: Bool = false,
                               searching: Bool = false) throws {
        // Numeric playback indicators can move continuously. Discover never
        // changes these roles. Still bind their identity, label and selection.
        func sameValue(_ a: Node, _ b: Node) -> Bool {
            if a.raw.value == b.raw.value { return true }
            return searching && ["AXSlider", "AXLevelIndicator", "AXProgressIndicator", "AXValueIndicator"].contains(a.raw.role)
                && Double(a.raw.value)?.isFinite == true && Double(b.raw.value)?.isFinite == true
                && CFEqual(a.ref, b.ref)
        }
        // A clock tick or animation in another app cannot change a button's
        // identity. Still require matching controls and state there. Transfers
        // additionally bind the source text, including non-interactive rows.
        if controlsOnly {
            guard sameWindow(before, after), before.title == after.title,
                  before.bindings.count == after.bindings.count else { throw WindowOperationError.stale }
            for (a, b) in zip(before.bindings, after.bindings) {
                guard a.target.label == b.target.label, a.target.verbs == b.target.verbs,
                      a.node.raw.role == b.node.raw.role, sameValue(a.node, b.node),
                      a.node.raw.selected == b.node.raw.selected else { throw WindowOperationError.stale }
            }
            return
        }
        guard sameWindow(before, after), before.title == after.title,
              before.nodes.count == after.nodes.count,
              before.report.truncated == after.report.truncated else { throw WindowOperationError.stale }
        for (a, b) in zip(before.nodes, after.nodes) {
            // Include the unmodified local strings. Two distinct addresses
            // both appearing as [email] must not satisfy the same review.
            guard a.observed.parentID == b.observed.parentID, a.observed.label == b.observed.label,
                  a.raw.role == b.raw.role, a.raw.subrole == b.raw.subrole,
                  a.raw.enabled == b.raw.enabled, a.raw.selected == b.raw.selected,
                  sameValue(a, b), a.raw.selectedText == b.raw.selectedText,
                  a.raw.title == b.raw.title, a.raw.description == b.raw.description,
                  a.raw.identifier == b.raw.identifier, a.raw.readFailed == b.raw.readFailed else {
                throw WindowOperationError.stale
            }
        }
    }

    private func validateControl(_ step: WindowStep?, binding: Binding, scope: BoundWindow,
                                 allowReflow: Bool = false) throws {
        let node = binding.node.ref
        var pid: pid_t = 0
        guard AXUIElementGetPid(node, &pid) == .success, pid == scope.choice.id,
              try WindowReader.element(kAXWindowAttribute, of: node).map({ CFEqual($0, scope.window) }) == true,
              try mainWindow(scope.root) == scope.window, !scope.process.isTerminated,
              !scope.process.isHidden, AXIsProcessTrusted() else { throw WindowOperationError.stale }
        let reader = AXTreeSource(limits: ReadLimits(), focusedElement: nil, systemTextEdit: false, requireEnabledState: true)
        guard case let .element(raw, children, _, omitted) = reader.read(node),
              !raw.readFailed, !Traversal.isWithheld(raw), raw.enabled,
              raw.role == binding.node.raw.role, raw.subrole == binding.node.raw.subrole,
              raw.toolbarMetadataOnly == binding.node.raw.toolbarMetadataOnly,
              raw.selected == binding.node.raw.selected, !raw.valueWasCut,
              raw.value == binding.node.raw.value, raw.selectedText == binding.node.raw.selectedText,
              raw.title == binding.node.raw.title, raw.description == binding.node.raw.description,
              raw.identifier == binding.node.raw.identifier,
              raw.placeholder == binding.node.raw.placeholder, raw.help == binding.node.raw.help,
              raw.titleElementText == binding.node.raw.titleElementText,
              bool(node, "AXHidden") != true else { throw WindowOperationError.stale }
        if allowReflow, let step {
            // The same approved element may move inside the same window
            // after an earlier change. Require a fresh visible affordance.
            let observed = Traversal.observe(raw, id: 0, parentID: nil, depth: 0, limits: ReadLimits())
            guard Affordance.verbs(for: raw, observed: observed, in: scope.nodes[0].raw.frame).contains(step.verb)
            else { throw WindowOperationError.stale }
        } else if raw.frame != binding.node.raw.frame { throw WindowOperationError.stale }
        guard let step else { return }
        if step.verb == .replace {
            guard raw.editable, children.isEmpty, !omitted, stringValue(node) == step.target.value,
                  !raw.value.contains("\u{FFFC}"),
                  !(scope.process.isActive && raw.focused) else { throw WindowOperationError.busy }
        }
        if step.verb == .toggle || step.verb == .press || (step.verb == .select && !binding.selectRow) {
            guard raw.actions.contains(kAXPressAction) else { throw WindowOperationError.stale }
        }
    }

    private func dispatch(_ step: WindowStep, to binding: Binding, in scope: BoundWindow,
                          verifyTimeout: Bool = false, allowReflow: Bool = false) throws {
        try validateControl(step, binding: binding, scope: scope, allowReflow: allowReflow)
        let node = binding.node.ref
        let status: AXError
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        try Task.checkCancellation()
        switch step.verb {
        case .replace: status = AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, step.text as CFString)
        case .select where binding.selectRow:
            status = AXUIElementSetAttributeValue(node, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        case .toggle, .select, .press: status = AXUIElementPerformAction(node, kAXPressAction as CFString)
        case .increment: status = AXUIElementPerformAction(node, kAXIncrementAction as CFString)
        case .decrement: status = AXUIElementPerformAction(node, kAXDecrementAction as CFString)
        }
        // An AX action can time out after delivery. These callers always
        // verify the original target and never repeat the action on timeout.
        guard status == .success || (verifyTimeout && status == .cannotComplete) else { throw WindowOperationError.uncertain }
    }

    private func capture(_ choice: AppChoice, until cutoff: ContinuousClock.Instant? = nil) throws -> BoundWindow {
        try Task.checkCancellation()
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        guard WindowReader.trusted else { throw WindowReaderError.notTrusted }
        guard let process = NSRunningApplication(processIdentifier: choice.id), WindowReader.isInspectable(process),
              process.bundleIdentifier ?? "" == choice.bundleID,
              process.localizedName ?? process.bundleIdentifier ?? "Unnamed app" == choice.name
        else { throw WindowReaderError.appNotFound }
        guard !Redaction.isSensitiveApp(bundleID: choice.bundleID) else { throw WindowReaderError.sensitiveApp }
        guard !process.isHidden else { throw WindowOperationError.busy }
        let limits = ReadLimits()
        let start = ContinuousClock.now
        let root = AXUIElementCreateApplication(choice.id)
        AXUIElementSetMessagingTimeout(root, limits.messagingTimeout)
        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &role)
        let window = try mainWindow(root)
        AXUIElementSetMessagingTimeout(window, limits.messagingTimeout)
        let browser = Redaction.isBrowser(bundleID: choice.bundleID)
        var titleValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleValue)
        let title = try WindowReader.vetTitle(titleValue as? String, status: status, browser: browser)
        let focus = try? WindowReader.element(kAXFocusedUIElementAttribute, of: root)
        let sensor = AXTreeSource(limits: limits, focusedElement: focus, systemTextEdit: false, requireEnabledState: true)
        var nodes: [Node] = []
        let tree = Traversal.run(root: window, source: sensor, limits: limits, onReported: { ref, raw, observed in
            nodes.append(Node(ref: ref, raw: raw, observed: observed))
        }, shouldStop: {
            Task.isCancelled || start.duration(to: .now) >= limits.deadline ||
                cutoff.map { ContinuousClock.now >= $0 } == true
        })
        try Task.checkCancellation()
        guard let first = nodes.first?.observed, first.role == kAXWindowRole,
              first.subrole == kAXStandardWindowSubrole, let frame = first.frame,
              !process.isTerminated, try mainWindow(root) == window,
              !nodes.contains(where: { [kAXSheetRole, "AXDialog", "AXDrawer"].contains($0.raw.role) }) else {
            throw WindowOperationError.busy
        }
        let missing = tree.isWebContentMissing(browser: browser)
        let report = WindowReport(appName: Redaction.clean(choice.name, limit: limits.maxLabel).text,
                                  windowTitle: Redaction.clean(title, limit: limits.maxLabel).text,
                                  elements: tree.elements, truncated: tree.truncated || missing, webContentMissing: missing)
        // Detail panes often reuse a control for different selected items.
        // If we cannot pin that context, only the full-read path is offered.
        let selections = try? selectionSnapshot(nodes)
        // Tab groups contain the entire selected pane, including ordinary
        // settings. Only actual tab buttons can establish a navigation group.
        // A window tab bar can expose document titles as control labels.
        let tabs = Dictionary(grouping: nodes.filter {
            $0.raw.role == kAXRadioButtonRole && $0.raw.subrole == "AXTabButton"
        }, by: { $0.observed.parentID })
        let navigationGroups = Set(tabs.compactMap { parent, buttons -> Int? in
            guard let parent, nodes[parent].raw.role == "AXTabGroup",
                  !report.truncated, !report.windowTitle.isEmpty, !report.windowTitle.hasSuffix("…"),
                  buttons.contains(where: { $0.raw.selected || ["1", "true"].contains($0.raw.value) }),
                  buttons.allSatisfy({ !$0.observed.redacted && !$0.observed.label.isEmpty &&
                      !$0.observed.label.hasSuffix("…") && !title.localizedCaseInsensitiveContains($0.observed.label)
                  }) else { return nil }
            return parent
        })
        let bindings = nodes.compactMap { node -> Binding? in
            let row = node.observed, raw = node.raw
            guard !row.redacted, !raw.readFailed, raw.enabled,
                  row.label.count <= limits.maxLabel, row.value.count <= limits.maxValue,
                  ![row.label, row.value].contains(where: { string in
                      string.unicodeScalars.contains { $0.properties.generalCategory == .format }
                  }),
                  !raw.value.contains("\u{FFFC}"), !raw.valueWasCut else { return nil }
            var allowsSequence = selections != nil && !raw.toolbarMetadataOnly
            var inToolbar = false
            var inTabs = false
            var parent = row.parentID
            while let id = parent {
                let ancestor = nodes[id]
                if ancestor.raw.role == kAXToolbarRole { inToolbar = true }
                if ancestor.raw.role == "AXTabGroup" { inTabs = true }
                if ancestor.raw.readFailed || Self.excludedAncestors.contains(ancestor.raw.role) {
                    allowsSequence = false
                }
                if ancestor.raw.role != kAXWindowRole &&
                    (Traversal.isWithheld(ancestor.raw) || Redaction.shouldWithholdValue(context: [ancestor.observed.label])) { return nil }
                parent = ancestor.observed.parentID
            }
            // A partial document can omit the selector for a detail pane.
            // Keep window-level toolbar controls, never a partial body.
            if report.truncated && !inToolbar { allowsSequence = false }
            var verbs = Affordance.verbs(for: raw, observed: row, in: frame)
            let label = row.label
            let selectRow = row.role == kAXRowRole && !row.selected
            if selectRow, let rect = row.frame, frame.intersects(rect), !rect.isEmpty {
                var writable = DarwinBoolean(false)
                guard AXUIElementIsAttributeSettable(node.ref, kAXSelectedAttribute as CFString, &writable) == .success,
                      writable.boolValue else { return nil }
                // A virtualized cell can be reused between reads. Only
                // a label on the row itself can be rechecked at dispatch.
                guard !label.isEmpty, !Redaction.shouldWithholdValue(context: [label]) else { return nil }
                verbs = [.select]
            }
            let selectedRadio = row.role == kAXRadioButtonRole && ["1", "true"].contains(raw.value) &&
                !label.isEmpty && raw.actions.contains(kAXPressAction) && raw.frame?.intersects(frame) == true
            guard !verbs.isEmpty || selectedRadio, bool(node.ref, "AXHidden") != true else { return nil }
            if verbs.contains(.replace) {
                guard stringValue(node.ref) == row.value, !raw.hasChildren else { return nil }
            }
            let radio = row.role == kAXRadioButtonRole
            let tab = radio && row.subrole == "AXTabButton"
            let navigation = tab && row.parentID.map(navigationGroups.contains) == true
            let target = WindowTarget(id: UUID(), app: report.appName, window: report.windowTitle, label: label,
                                      role: row.role, value: row.value, verbs: verbs, allowsSequence: allowsSequence,
                                      allowsAutomatic: !browser && !selectRow && !raw.toolbarMetadataOnly &&
                                          (!tab || navigation),
                                      navigationRadio: navigation, toolbarRadio: radio && inToolbar && !inTabs)
            return Binding(target: target, node: node, selectRow: selectRow)
        }
        return BoundWindow(choice: choice, process: process, root: root, window: window,
                           title: title, report: report, nodes: nodes, bindings: bindings, selections: selections,
                           hasProtectedContent: tree.hasProtectedContent)
    }

    private func mainWindow(_ root: AXUIElement) throws -> AXUIElement {
        // Some apps return their application object for an absent window.
        func candidate(_ key: String) throws -> AXUIElement? {
            guard let window = try WindowReader.element(key, of: root), !CFEqual(window, root) else { return nil }
            return window
        }
        let focused = try candidate(kAXFocusedWindowAttribute)
        let main = try candidate(kAXMainWindowAttribute)
        if let focused, let main, !CFEqual(focused, main) { throw WindowOperationError.busy }
        var window = main ?? focused
        if window == nil {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
               let list = value as? [AXUIElement], list.count == 1 { window = list[0] }
        }
        guard let window, !CFEqual(window, root) else { throw WindowReaderError.noWindow }
        AXUIElementSetMessagingTimeout(window, ReadLimits().messagingTimeout)
        var children: CFTypeRef?
        guard bool(window, kAXMinimizedAttribute) == false, bool(window, kAXModalAttribute) != true,
              AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement], !items.isEmpty else { throw WindowOperationError.busy }
        for item in items {
            try Task.checkCancellation()
            AXUIElementSetMessagingTimeout(item, ReadLimits().messagingTimeout)
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String, name != kAXSheetRole else { throw WindowOperationError.busy }
        }
        return window
    }

    private func bool(_ ref: AXUIElement, _ key: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, key as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    private func stringValue(_ ref: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}

extension WindowDriver: SequenceDriving {
    private static let excludedAncestors: Set<String> = ["AXRow", "AXCell", "AXWebArea", "AXSheet", "AXDialog", "AXDrawer"]

    private func selectionSnapshot(_ nodes: [Node]) throws -> [Selection] {
        var pins = [Selection]()
        for node in nodes {
            try Task.checkCancellation()
            let key: String
            switch node.raw.role {
            case "AXTable", "AXOutline": key = kAXSelectedRowsAttribute
            case "AXList", "AXBrowser", "AXLayoutArea", "AXTabGroup", "AXRadioGroup":
                key = kAXSelectedChildrenAttribute
            case "AXPopUpButton", "AXComboBox", "AXRadioButton":
                guard !node.raw.readFailed, !node.raw.valueWasCut else { throw WindowOperationError.stale }
                pins.append(Selection(container: node.ref, key: "", items: [], context: [node]))
                continue
            default: continue
            }
            let items = try selectionItems(node.ref, key)
            // Some native lists expose selection only on their children.
            // Fall back to the reported subtree, never silently drop a list.
            var context = [Node]()
            var parents = Set<Int>()
            for child in nodes {
                let isSelected = items?.contains(where: { CFEqual($0, child.ref) }) ?? CFEqual(child.ref, node.ref)
                if isSelected || child.observed.parentID.map(parents.contains) == true {
                    parents.insert(child.observed.id)
                    guard !child.raw.readFailed, !child.raw.valueWasCut else { throw WindowOperationError.stale }
                    context.append(child)
                }
            }
            guard context.count <= 64, items?.allSatisfy({ item in
                context.contains { CFEqual($0.ref, item) }
            }) != false else { throw WindowOperationError.stale }
            pins.append(Selection(container: node.ref, key: items == nil ? "" : key,
                                  items: items ?? [], context: context))
        }
        return pins
    }

    private func selectionItems(_ ref: AXUIElement, _ key: String) throws -> [AXUIElement]? {
        var count = 0
        let status = AXUIElementGetAttributeValueCount(ref, key as CFString, &count)
        if status == .attributeUnsupported { return nil }
        if status == .noValue { return [] }
        guard status == .success, (0...ReadLimits().maxChildren).contains(count) else {
            throw WindowOperationError.stale
        }
        if count == 0 { return [] }
        var result: CFArray?
        guard AXUIElementCopyAttributeValues(ref, key as CFString, 0, count, &result) == .success,
              let items = result as? [AXUIElement], items.count == count else { throw WindowOperationError.stale }
        return items
    }

    private func validateSelections(_ scope: BoundWindow, prior: [Binding]) throws {
        let radios = prior.filter { $0.target.role == kAXRadioButtonRole }
        guard let selections = scope.selections else { throw WindowOperationError.stale }
        let reader = AXTreeSource(limits: ReadLimits(), focusedElement: nil, systemTextEdit: false, requireEnabledState: true)
        for selection in selections {
            try Task.checkCancellation()
            if !selection.key.isEmpty {
                guard let live = try selectionItems(selection.container, selection.key) else { throw WindowOperationError.stale }
                if !live.elementsEqual(selection.items, by: { CFEqual($0, $1) }) {
                    guard live.count == 1, radios.contains(where: { CFEqual(live[0], $0.node.ref) }) else {
                        throw WindowOperationError.stale
                    }
                }
            }
            for node in selection.context {
                try Task.checkCancellation()
                let old = node.raw
                guard case let .element(raw, _, _, _) = reader.read(node.ref), !raw.readFailed, !raw.valueWasCut,
                      raw.role == old.role, raw.subrole == old.subrole, raw.identifier == old.identifier,
                      raw.title == old.title, raw.description == old.description,
                      raw.titleElementText == old.titleElementText else { throw WindowOperationError.stale }
                if raw.role == kAXCheckBoxRole || raw.role == "AXDisclosureTriangle",
                   let previous = prior.first(where: { CFEqual(node.ref, $0.node.ref) }) {
                    let desired = ["0", "false"].contains(previous.target.value) ? ["1", "true"] : ["0", "false"]
                    guard desired.contains(raw.value) else { throw WindowOperationError.stale }
                    continue
                }
                if !radios.isEmpty, raw.role == kAXRadioButtonRole {
                    // Only the approved selection and the previously selected
                    // radio can change state. No other radio can become active.
                    if radios.contains(where: { CFEqual(node.ref, $0.node.ref) }) {
                        guard ["1", "true"].contains(raw.value) else { throw WindowOperationError.stale }
                        continue
                    }
                    if ["1", "true"].contains(old.value), ["0", "false"].contains(raw.value) { continue }
                }
                guard raw.value == old.value, raw.selected == old.selected else { throw WindowOperationError.stale }
            }
        }
    }

    /// Revalidate what is about to be shared without consuming the review.
    public func check(_ targets: [WindowTarget], frameID: UUID) throws {
        guard !writing, observation?.id == frameID else { throw WindowOperationError.stale }
        for target in targets {
            guard ControlSequence.supports(target),
                  let scope = active.first(where: { $0.bindings.contains { $0.target == target } }),
                  let binding = scope.bindings.first(where: { $0.target == target }) else {
                throw WindowOperationError.stale
            }
            try validatePath(binding, in: scope)
            try validateControl(nil, binding: binding, scope: scope)
        }
    }

    /// Hold the same native references throughout. Validate the complete plan
    /// before any write and check again at dispatch, including after awaits.
    public func execute(_ sequence: ControlSequence,
                        didVerify: @MainActor @Sendable (WindowStep, Duration) -> Void) async throws {
        guard !writing, let frame = observation else { throw WindowOperationError.stale }
        let windows = active
        clear()
        writing = true
        defer { writing = false }

        typealias Change = (step: WindowStep, binding: Binding, window: BoundWindow)
        let changes: [Change] = try sequence.steps.map { step in
            guard step.frameID == frame.id, ControlSequence.supports(step.target),
                  let window = windows.first(where: { $0.bindings.contains { $0.target == step.target } }),
                  let binding = window.bindings.first(where: { $0.target == step.target }),
                  !binding.selectRow else { throw WindowOperationError.stale }
            return (step, binding, window)
        }
        for target in sequence.satisfied {
            guard let window = windows.first(where: { $0.bindings.contains { $0.target == target } }),
                  let binding = window.bindings.first(where: { $0.target == target }) else {
                throw WindowOperationError.stale
            }
            try validatePath(binding, in: window)
            try validateControl(nil, binding: binding, scope: window)
        }
        // Check later steps first so that the first dispatch is also its preflight.
        for change in changes.dropFirst().reversed() {
            try validatePath(change.binding, in: change.window)
            try validateControl(change.step, binding: change.binding, scope: change.window)
        }
        for (index, change) in changes.enumerated() {
            let start = ContinuousClock.now
            let (step, binding, window) = change
            let prior = changes.prefix(index).filter { $0.window.choice.id == window.choice.id }.map(\.binding)
            try validatePath(binding, in: window, prior: prior)
            try dispatch(step, to: binding, in: window, verifyTimeout: true, allowReflow: !prior.isEmpty)
            // Only repeat observations. An AX timeout may still mean the press landed.
            do {
                var confirmed = false
                let deadline = ContinuousClock.now + .milliseconds(1500)
                for delay in [0, 15, 35, 85, 160, 200, 250, 300, 350] {
                    guard ContinuousClock.now < deadline else { break }
                    if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                    do {
                        if try verified(step, binding: binding, in: window) { confirmed = true; break }
                    } catch WindowReaderError.unresponsive { continue }
                }
                guard confirmed else { throw WindowOperationError.uncertain }
            } catch { throw WindowOperationError.uncertain }
            await didVerify(step, start.duration(to: .now))
            // A later action may undo an earlier one. Never continue from a
            // contradicted result, or retry a write that was already issued.
            for prior in changes.prefix(index) {
                guard try verified(prior.step, binding: prior.binding, in: prior.window) else {
                    throw WindowOperationError.stale
                }
            }
        }
    }

    private func validateWindow(_ scope: BoundWindow) throws {
        try Task.checkCancellation()
        guard !WindowReader.screenLocked else { throw WindowOperationError.screenLocked }
        guard WindowReader.trusted else { throw WindowReaderError.notTrusted }
        guard !scope.process.isTerminated, !scope.process.isHidden,
              NSRunningApplication(processIdentifier: scope.choice.id) == scope.process,
              try mainWindow(scope.root) == scope.window else { throw WindowOperationError.stale }
        var title: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(scope.window, kAXTitleAttribute as CFString, &title)
        let browser = Redaction.isBrowser(bundleID: scope.choice.bundleID)
        guard try WindowReader.vetTitle(title as? String, status: status, browser: browser) == scope.title
        else { throw WindowOperationError.stale }
    }

    /// Re-walk the short path to the same window. Traversal elides unnamed
    /// layout groups, so only those groups can be skipped on the way up.
    private func validatePath(_ binding: Binding, in scope: BoundWindow, prior: [Binding] = []) throws {
        try validateWindow(scope)
        let limits = ReadLimits()
        let reader = AXTreeSource(limits: limits, focusedElement: nil, systemTextEdit: false, requireEnabledState: true)
        var child = binding.node.ref
        var expected = binding.node.observed.parentID
        for _ in 0...limits.maxDepth {
            try Task.checkCancellation()
            guard let parent = try WindowReader.element(kAXParentAttribute, of: child),
                  let id = expected, case let .element(raw, children, _, _) = reader.read(parent),
                  children.contains(where: { CFEqual($0, child) }), !raw.readFailed,
                  !Traversal.isWithheld(raw), bool(parent, "AXHidden") != true else { throw WindowOperationError.stale }
            if CFEqual(parent, scope.nodes[id].ref) {
                let old = scope.nodes[id].raw
                guard raw.role == old.role, raw.subrole == old.subrole, raw.identifier == old.identifier,
                      raw.title == old.title, raw.description == old.description, raw.titleElementText == old.titleElementText,
                      raw.help == old.help, raw.placeholder == old.placeholder, raw.enabled == old.enabled,
                      !Self.excludedAncestors.contains(raw.role)
                else { throw WindowOperationError.stale }
                if CFEqual(parent, scope.window) {
                    guard id == 0, raw.frame == old.frame else { throw WindowOperationError.stale }
                    try validateSelections(scope, prior: prior)
                    return
                }
                expected = scope.nodes[id].observed.parentID
            } else if !Traversal.isStructuralNoise(raw) { throw WindowOperationError.stale }
            child = parent
        }
        throw WindowOperationError.stale
    }

    private func verified(_ step: WindowStep, binding: Binding, in scope: BoundWindow) throws -> Bool {
        try validateWindow(scope)
        let ref = binding.node.ref, old = binding.node.raw
        let reader = AXTreeSource(limits: ReadLimits(), focusedElement: nil, systemTextEdit: false, requireEnabledState: true)
        let result = reader.read(ref)
        if case .timedOut = result { throw WindowReaderError.unresponsive }
        guard try WindowReader.element(kAXWindowAttribute, of: ref) == scope.window,
              case let .element(raw, _, _, _) = result, !raw.readFailed, !raw.valueWasCut,
              raw.role == old.role, raw.subrole == old.subrole, raw.identifier == old.identifier,
              raw.title == old.title, raw.description == old.description, raw.titleElementText == old.titleElementText,
              !Traversal.isWithheld(raw), bool(ref, "AXHidden") != true,
              ["0", "1", "true", "false"].contains(raw.value) else { throw WindowOperationError.stale }
        if step.verb == .press, raw.role == "AXDisclosureTriangle" {
            return ["0", "false"].contains(old.value) && ["1", "true"].contains(raw.value)
        }
        return EffectCheck.verified(step, value: raw.value, selected: false)
    }
}

extension WindowDriver: DiscoveryDriving {
    public func checkDiscovery(_ targets: [WindowTarget], frameID: UUID) throws {
        guard !writing, let frame = observation, frame.id == frameID else { throw WindowOperationError.stale }
        try DiscoveryPlan.validate(targets, in: frame)
        guard let first = targets.first,
              let owner = active.first(where: { $0.bindings.contains { $0.target == first } }) else {
            throw WindowOperationError.stale
        }
        try ensureCurrent(owner, capture(owner.choice), searching: true)
        for target in targets {
            guard let binding = owner.bindings.first(where: { $0.target == target }) else {
                throw WindowOperationError.stale
            }
            try validatePath(binding, in: owner)
            try validateControl(nil, binding: binding, scope: owner)
        }
    }

    /// One writer holds the original AX references until the review is consumed.
    /// New snapshots can identify the destination, never a replacement for a
    /// reviewed navigation control. Only the selected window is explored.
    public func discover(_ plan: DiscoveryPlan,
                         progress: @MainActor @Sendable (DiscoveryEvent) throws -> Void) async throws -> DiscoveryResult {
        guard !writing, let frame = observation, frame.id == plan.frameID,
              let index = active.firstIndex(where: {
                  $0.report.appName == plan.app && $0.report.windowTitle == plan.window
              }) else { throw WindowOperationError.stale }
        let windows = active
        clear()
        writing = true
        defer { writing = false }
        // Rebuild against our actual observation, even if the caller supplied
        // a frame with the same UUID and different display data.
        let plan = try DiscoveryPlan(goal: plan.goal, candidates: plan.candidates, in: frame)
        let original = windows[index]
        let approved = try plan.candidates.map { target in
            guard let binding = original.bindings.first(where: { $0.target == target }) else {
                throw WindowOperationError.stale
            }
            try validatePath(binding, in: original)
            try validateControl(nil, binding: binding, scope: original)
            return binding
        }
        var current = try capture(original.choice)
        try ensureCurrent(original, current, searching: true)
        var verifiedChanges: [(WindowStep, Binding)] = []
        var superseded: [Binding] = []
        var prior: [Binding] { verifiedChanges.map { $0.1 } }
        var baseline = original
        var tried = 0
        let deadline = ContinuousClock.now + .seconds(15)

        func observe() throws -> BoundWindow {
            guard ContinuousClock.now < deadline else { throw WindowReaderError.unresponsive }
            try validateWindow(original)
            let next = try capture(original.choice)
            guard sameWindow(original, next), original.title == next.title,
                  next.selections != nil, !next.report.truncated else { throw WindowOperationError.stale }
            // Pin selections newly introduced by navigation as well as those
            // visible at review. Only the last write may change this baseline.
            try validateSelections(baseline, prior: Array(prior.suffix(1)))
            for previous in superseded {
                guard next.bindings.contains(where: {
                    CFEqual($0.node.ref, previous.node.ref) && $0.target.label == previous.target.label &&
                    $0.target.role == kAXRadioButtonRole && ["0", "false"].contains($0.target.value)
                }) else { throw WindowOperationError.stale }
            }
            for (step, binding) in verifiedChanges {
                guard next.bindings.contains(where: {
                    CFEqual($0.node.ref, binding.node.ref) && $0.target.label == binding.target.label
                }), try verified(step, binding: binding, in: next) else { throw WindowOperationError.stale }
            }
            return next
        }

        func finish(_ found: WindowTarget?) throws -> DiscoveryResult {
            var final = windows
            var completeWorkspace = true
            let cutoff = min(deadline - .seconds(2), ContinuousClock.now + .seconds(1))
            for (i, old) in windows.enumerated() where i != index {
                guard ContinuousClock.now < cutoff, let fresh = try? capture(old.choice, until: cutoff),
                      ContinuousClock.now < cutoff, sameWindow(old, fresh) else {
                    completeWorkspace = false
                    break
                }
                final[i] = fresh
            }
            let last = try observe()
            try ensureCurrent(current, last, controlsOnly: true, searching: true)
            try validateSelections(current, prior: [])
            var confirmed: WindowTarget?
            if let found {
                guard case let .complete(target) = try plan.next(in: snapshot([last]), tried: tried),
                      let previous = current.bindings.first(where: { $0.target == found }),
                      let live = last.bindings.first(where: { $0.target == target }),
                      CFEqual(previous.node.ref, live.node.ref) else { throw WindowOperationError.stale }
                try validatePath(live, in: last)
                try validateControl(nil, binding: live, scope: last)
                confirmed = target
            }
            final[index] = last
            // Never publish stale targets if a different workspace app closed.
            return DiscoveryResult(frame: completeWorkspace ? try publish(final) : nil, found: confirmed)
        }

        // At most seven reviewed navigation changes plus one destination.
        while tried <= approved.count {
            try Task.checkCancellation()
            let step: WindowStep
            let terminal: Bool
            switch try plan.next(in: snapshot([current]), tried: tried) {
            case .exhausted: return try finish(nil)
            case let .complete(found): return try finish(found)
            case let .change(change): step = change; terminal = true
            case let .advance(change): step = change; terminal = false
            }
            let start = ContinuousClock.now
            try await progress(.checking(step))
            // Even a hop to the main actor can give another app time to move
            // or duplicate a control. Verify live controls after the hop,
            // including non-actionable twins, even if a status label updated.
            let fresh = try observe()
            try ensureCurrent(current, fresh, controlsOnly: true, searching: true)
            let freshDecision = try plan.next(in: snapshot([fresh]), tried: tried)
            switch (terminal, freshDecision) {
            case (true, .change), (false, .advance): break
            default: throw WindowOperationError.stale
            }
            guard let binding = current.bindings.first(where: { $0.target == step.target }),
                  fresh.bindings.contains(where: {
                      CFEqual($0.node.ref, binding.node.ref) && $0.target.label == binding.target.label &&
                      $0.target.allowsSequence && $0.target.verbs == binding.target.verbs
                  }) else { throw WindowOperationError.stale }
            if !terminal {
                let pinned = approved[tried]
                guard CFEqual(pinned.node.ref, binding.node.ref) else { throw WindowOperationError.stale }
                try validatePath(pinned, in: original, prior: prior)
                try validateControl(step, binding: pinned, scope: original, allowReflow: true)
            }
            try validatePath(binding, in: current)
            guard ContinuousClock.now < deadline else { throw WindowReaderError.unresponsive }
            try dispatch(step, to: binding, in: current, verifyTimeout: true)
            do {
                var confirmed = false
                for delay in [0, 20, 60, 120, 240, 400] {
                    if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                    guard ContinuousClock.now < deadline else { break }
                    do {
                        if try verified(step, binding: binding, in: current) { confirmed = true; break }
                    } catch WindowReaderError.unresponsive { continue }
                }
                guard confirmed else { throw WindowOperationError.uncertain }
            } catch { throw WindowOperationError.uncertain }
            try await progress(.verified(step, start.duration(to: .now)))
            baseline = current
            // A reviewed sibling selection can switch the previous radio
            // off. Accept only a native group we can identify, only directly
            // after selecting its sibling, and keep checking both states.
            if step.verb == .select,
               let parent = try WindowReader.element(kAXParentAttribute, of: binding.node.ref),
               let group = current.nodes.first(where: { CFEqual($0.ref, parent) }),
               ["AXTabGroup", "AXRadioGroup", "AXToolbar"].contains(group.raw.role) {
                for i in verifiedChanges.indices.reversed() where verifiedChanges[i].0.verb == .select {
                    let (old, previous) = verifiedChanges[i]
                    guard let oldParent = try WindowReader.element(kAXParentAttribute, of: previous.node.ref),
                          CFEqual(oldParent, parent),
                          !(try verified(old, binding: previous, in: current)) else { continue }
                    superseded.append(previous)
                    verifiedChanges.remove(at: i)
                    try await progress(.superseded(old.id))
                }
            }
            verifiedChanges.append((step, binding))
            current = try observe()
            if terminal {
                guard case let .complete(found) = try plan.next(in: snapshot([current]), tried: tried),
                      let result = current.bindings.first(where: { $0.target == found }),
                      CFEqual(binding.node.ref, result.node.ref) else { throw WindowOperationError.stale }
                return try finish(found)
            }

            // The checkbox can acknowledge a press before the pane renders.
            // Wait only while the destination is absent. Never press again.
            tried += 1
            settle: for delay in [45, 95, 120] {
                switch try plan.next(in: snapshot([current]), tried: tried) {
                case .advance, .exhausted:
                    try await Task.sleep(for: .milliseconds(delay))
                    current = try observe()
                case .complete, .change: break settle
                }
            }
            // A second match can paint a tick later. Require the same
            // destination, state, selection and control set across two reads.
            let initial = try plan.next(in: snapshot([current]), tried: tried)
            let candidate: WindowTarget
            switch initial {
            case .complete(let target): candidate = target
            case .change(let step): candidate = step.target
            case .advance, .exhausted: continue
            }
            try await Task.sleep(for: .milliseconds(85))
            let settled = try observe()
            try ensureCurrent(current, settled, controlsOnly: true, searching: true)
            try validateSelections(current, prior: [])
            guard let expected = current.bindings.first(where: { $0.target == candidate }),
                  settled.bindings.contains(where: {
                      $0.target.label == candidate.label && CFEqual($0.node.ref, expected.node.ref)
                  }) else { throw WindowOperationError.stale }
            try validatePath(expected, in: current)
            try validateControl(nil, binding: expected, scope: current)
            current = settled
        }
        throw WindowOperationError.stale
    }
}

extension WindowDriver: AutomaticRequestChecking {
    public func checkAutomatic(_ targets: [WindowTarget], frameID: UUID) throws {
        guard !writing, let frame = observation, frame.id == frameID, !targets.isEmpty else {
            throw WindowOperationError.stale
        }
        for (app, group) in Dictionary(grouping: targets, by: \.app) {
            guard let scope = active.first(where: { $0.report.appName == app }) else {
                throw WindowOperationError.stale
            }
            let fresh = try capture(scope.choice)
            guard sameWindow(scope, fresh), scope.title == fresh.title else { throw WindowOperationError.stale }
            let latest = snapshot([fresh])
            for target in group {
                try AutomaticControls.validate(target, in: frame)
                guard let binding = scope.bindings.first(where: { $0.target == target }),
                      let live = fresh.bindings.first(where: { CFEqual($0.node.ref, binding.node.ref) }),
                      live.target.label == target.label, live.target.role == target.role,
                      live.target.value == target.value, live.target.verbs == target.verbs else {
                    throw WindowOperationError.stale
                }
                try AutomaticControls.validate(live.target, in: latest)
                try validatePath(binding, in: scope)
                try validateControl(nil, binding: binding, scope: scope)
            }
        }
    }
}

extension WindowDriver: TransferChecking {
    public func performTransfer(_ step: WindowStep, transfer: PassageTransfer) async throws -> WindowReceipt {
        try await perform(step, transfer: transfer)
    }

    public func checkTransfer(_ transfer: PassageTransfer) throws {
        guard !writing, let frame = observation else { throw WindowOperationError.stale }
        try checkSource(transfer, frame: frame, windows: active)
        try checkAutomatic([transfer.destination], frameID: frame.id)
    }

    private func checkSource(_ transfer: PassageTransfer, frame: WorkspaceFrame, windows: [BoundWindow],
                             route: RouteAddress? = nil) throws {
        guard frame.id == transfer.frameID, windows.count == 2,
              try PassageTransfer(goal: transfer.goal, in: frame, page: transfer.page,
                                  compact: transfer.compact) == transfer else {
            throw WindowOperationError.stale
        }
        let source = windows[0], fresh = try capture(source.choice)
        if let page = transfer.page {
            // The host may have inserted unrelated sidebar rows. Remap via
            // native identity, then compare the exact projected page and clip.
            guard sameWindow(source, fresh), source.title == fresh.title,
                  let original = source.nodes.first(where: { $0.observed.id == page.id }),
                  let node = fresh.nodes.first(where: { CFEqual($0.ref, original.ref) }),
                  let current = fresh.report.readingPages.first(where: {
                      $0.id == node.observed.id && $0.title == page.title
                  }) else { throw WindowOperationError.stale }
            if let route, address(of: node.ref) != route { throw WindowOperationError.stale }
            let before = try source.report.readingPage(page)
            let after = try fresh.report.readingPage(current)
            guard before.elements == after.elements, before.truncated == after.truncated else {
                throw WindowOperationError.stale
            }
        } else {
            try ensureCurrent(source, fresh)
            try ensureViewport(source, fresh)
            guard source.report.elements == fresh.report.elements else { throw WindowOperationError.stale }
        }
        try Task.checkCancellation()
    }
}

// MARK: - Local page search

extension WindowDriver: PageSearching {
    public func findPassage(_ search: PageSearch,
                            progress: @escaping @Sendable (Int) async -> Void) async throws -> PageSearchResult {
        guard !writing, let frame = observation, frame.id == search.frameID,
              let source = active.first, source.choice.name == search.app,
              let document = source.nodes.first(where: { $0.observed.id == search.page.id }),
              document.raw.role == "AXWebArea" else { throw WindowOperationError.stale }
        let original = active
        clear()
        writing = true
        defer { writing = false }
        guard case .found(let result) = try await scan(search, in: original, document: document, progress: progress)
        else { throw PageSearchError.exhausted }
        return result
    }

    private enum Scan {
        case found(PageSearchResult)
        case missed(BoundWindow, Int)
    }

    private func scan(_ search: PageSearch, in original: [BoundWindow], document: Node,
                      route: RouteAddress? = nil, limit: Int = PageSearch.maxScrolls,
                      cutoff: ContinuousClock.Instant? = nil,
                      progress: @escaping @Sendable (Int) async -> Void) async throws -> Scan {
        let source = original[0]
        let end = ContinuousClock.now.advanced(by: .seconds(15))
        let deadline = min(cutoff ?? end, end)
        let matcher = try PageTopic(search.topic)
        typealias View = (scope: BoundWindow, page: PageSearchView)
        func checkTime() throws {
            try Task.checkCancellation()
            if WindowReader.screenLocked { throw WindowOperationError.screenLocked }
            guard ContinuousClock.now < deadline else { throw PageSearchError.timeout }
        }
        func observe() throws -> View {
            try checkTime()
            let fresh = try capture(source.choice, until: deadline)
            try checkTime()
            guard sameWindow(source, fresh), source.title == fresh.title,
                  source.report.elements.first?.frame == fresh.report.elements.first?.frame,
                  let found = fresh.nodes.first(where: { CFEqual($0.ref, document.ref) }),
                  let page = fresh.report.readingPages.first(where: {
                      $0.id == found.observed.id && $0.title == search.page.title
                  }) else { throw WindowOperationError.stale }
            if let route, address(of: found.ref) != route { throw JourneyError.changed }
            let view = try PageSearchView(fresh.report, page: page, query: search.topic, matcher: matcher)
            return (fresh, view)
        }

        let previous = try PageSearchView(source.report, page: search.page, query: search.topic, matcher: matcher)
        let viewport = previous.viewport
        var tried = Set<AXUIElement>()
        await progress(0)
        var current = try observe()
        // A scroll by hand during the review invalidates the old observation.
        guard current.page.sameView(as: previous) else { throw WindowOperationError.stale }
        for count in 0...limit {
            try checkTime()
            if let passage = try current.page.match() {
                var windows = [current.scope]
                if original.count == 2 {
                    let other = try capture(original[1].choice, until: deadline)
                    try ensureCurrent(original[1], other)
                    try ensureViewport(original[1], other)
                    windows.append(other)
                }
                try checkTime()
                return .found(PageSearchResult(frame: try publish(windows), page: current.page.page,
                                        passage: passage, scrolls: count))
            }
            // AX identities survive a reordering. Two paragraphs that have
            // the same text may belong to entirely different sections.
            let skip = Set(current.scope.nodes.compactMap { tried.contains($0.ref) ? $0.observed.id : nil })
            guard count < limit,
                  let hint = current.page.next(excluding: skip) else { return .missed(current.scope, count) }
            let anchor = current.scope.nodes[hint.id]
            try validateAnchor(anchor, in: current.scope, page: document.ref)
            try checkTime()
            let status = AXUIElementPerformAction(anchor.ref, "AXScrollToVisible" as CFString)
            guard status == .success else { throw PageSearchError.stationary }
            tried.insert(anchor.ref)
            await progress(count + 1)

            // Poll reads only. Wait for the same paragraph to move and for
            // the viewport to settle before using any of the revealed text.
            var candidate: PageSearchView?
            var settled: View?
            for delay in [25, 45, 80, 140, 225, 340] {
                try await Task.sleep(for: .milliseconds(delay))
                let next = try observe()
                guard next.page.viewport == viewport,
                      let moved = next.page.hints.first(where: {
                          $0.text == hint.text && CFEqual(next.scope.nodes[$0.id].ref, anchor.ref)
                      }) else { throw WindowOperationError.stale }
                if let candidate, candidate.sameView(as: next.page) {
                    if moved.frame != hint.frame {
                        settled = next
                        break
                    }
                    // Some pages acknowledge a reveal without moving. Give
                    // them the full settling interval before trying a new hint.
                    if delay == 340, next.page.sameView(as: current.page) { settled = next }
                }
                candidate = next.page
            }
            guard let settled else { throw PageSearchError.stationary }
            current = settled
        }
        throw PageSearchError.exhausted
    }

    /// A scroll can only target static text in this particular web area.
    /// No cursor, focused keyboard target or global input fallback is used.
    private func validateAnchor(_ anchor: Node, in scope: BoundWindow, page: AXUIElement) throws {
        let sensor = AXTreeSource(limits: ReadLimits(), focusedElement: nil, systemTextEdit: false)
        guard case let .element(raw, _, _, _) = sensor.read(anchor.ref),
              raw.role == "AXStaticText", !raw.readFailed, !raw.editable,
              raw.value == anchor.raw.value, raw.title == anchor.raw.title,
              raw.description == anchor.raw.description, raw.frame == anchor.raw.frame,
              raw.actions.contains("AXScrollToVisible"), !raw.actions.contains(kAXPressAction)
        else { throw WindowOperationError.stale }
        var node = anchor.ref
        for _ in 0...ReadLimits().maxDepth {
            try Task.checkCancellation()
            guard let parent = try WindowReader.element(kAXParentAttribute, of: node) else { break }
            if CFEqual(parent, page) {
                try validateWindow(scope)
                return
            }
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String, name != "AXWebArea", name != kAXWindowRole,
                  !Redaction.fieldRoles.contains(name) else { break }
            node = parent
        }
        throw WindowOperationError.stale
    }
}

// MARK: - Desktop tasks

extension WindowDriver {
    private func requireOneWindow(_ window: BoundWindow) throws {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window.root, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement], windows.count == 1, CFEqual(windows[0], window.window)
        else { throw JourneyError.windows }
    }

    private func owns(_ binding: Binding, in scope: BoundWindow) -> Bool {
        guard let lastEdit, scope.selections?.isEmpty == true else { return false }
        return !lastEdit.process.isTerminated && scope.process == lastEdit.process
            && CFEqual(scope.window, lastEdit.window) && CFEqual(binding.node.ref, lastEdit.field)
            && scope.title == lastEdit.title && binding.target.label == lastEdit.label
            && binding.node.raw.identifier == lastEdit.identifier && binding.target.value == lastEdit.text
    }

    private func verifyDesktopWrite(_ step: WindowStep, live: Binding, owner: BoundWindow) async throws -> WindowReceipt {
        do {
            for delay in [0, 45, 120, 240] {
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                let next = try capture(owner.choice)
                try requireOneWindow(next)
                guard sameWindow(owner, next), owner.title == next.title else { throw WindowOperationError.uncertain }
                guard let match = next.bindings.first(where: { CFEqual($0.node.ref, live.node.ref) }),
                      match.target.label == live.target.label, match.target.role == live.target.role,
                      match.node.raw.identifier == live.node.raw.identifier,
                      match.target.value == step.text else { continue }
                if next.selections?.isEmpty == true {
                    lastEdit = DesktopEdit(process: next.process, window: next.window, field: match.node.ref,
                                           title: next.title, label: match.target.label,
                                           identifier: match.node.raw.identifier, text: step.text)
                }
                return WindowReceipt(frame: snapshot([next]), effect: .verified(step.text))
            }
        } catch { throw WindowOperationError.uncertain }
        throw WindowOperationError.uncertain
    }

    private struct WebView {
        let window: BoundWindow
        let area: Node
        let page: ReadingPage
        let view: PageSearchView
        let address: RouteAddress?
    }

    /// Keep raw URLs inside the driver. Never request URLs of fields,
    /// private windows or unrelated tabs.
    private func address(of ref: AXUIElement) -> RouteAddress? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, kAXURLAttribute as CFString, &raw) == .success,
              let url = raw as? URL else { return nil }
        return RouteAddress(url)
    }

    private func webView(_ window: BoundWindow, topic: String, matcher: PageTopic) throws -> WebView {
        let report = window.report
        guard !report.webContentMissing else { throw JourneyError.noPage }
        // Never enter an iframe or pick the most relevant of several tabs.
        var inPage = Set<Int>()
        var roots: [Node] = []
        for node in window.nodes {
            let row = node.observed
            if let parent = row.parentID, inPage.contains(parent) {
                inPage.insert(row.id)
            } else if row.role == "AXWebArea" {
                inPage.insert(row.id)
                if let bounds = row.frame, let frame = report.elements.first?.frame,
                   !bounds.intersects(frame) { continue }
                roots.append(node)
            }
        }
        guard roots.count == 1, let root = roots.first,
              let page = report.readingPages.first(where: { $0.id == root.observed.id })
        else { throw JourneyError.noPage }
        let view = try PageSearchView(report, page: page, query: topic, matcher: matcher)
        return WebView(window: window, area: root, page: page, view: view, address: address(of: root.ref))
    }

    private func links(in page: WebView) throws -> [RouteLink] {
        guard page.address != nil else { return [] }
        var allowed = Set([page.page.id])
        var links: [RouteLink] = []
        let clip = page.view.viewport
        let covers = page.view.report.elements.filter {
            ["AXSheet", "AXMenu", "AXPopover", "AXDialog", "AXDrawer"].contains($0.role)
                || $0.subrole.contains("Dialog") || $0.subrole.contains("Alert")
        }.compactMap(\.frame)
        for node in page.window.nodes {
            try Task.checkCancellation()
            let row = node.observed
            guard let parent = row.parentID, allowed.contains(parent),
                  !row.editable, !row.redacted, !row.subrole.contains("Secure"),
                  !row.subrole.contains("Dialog"), !row.subrole.contains("Alert"),
                  !Redaction.shouldWithholdValue(context: [row.label]) else { continue }
            switch row.role {
            case "AXGroup", "AXHeading", "AXList", "AXListItem", "AXTable", "AXRow", "AXCell",
                 "AXGrid", "AXArticle", "AXSection":
                allowed.insert(row.id)
            case "AXLink":
                guard !row.incompleteChildren, !node.raw.readFailed, row.enabled,
                      row.actions.contains(kAXPressAction), let frame = row.frame,
                      frame.width > 2, frame.height > 0, frame.minX < clip.maxX, frame.maxX > clip.minX,
                      !covers.contains(where: { $0.intersects(frame) }),
                      RouteLink.safe(row.label), let url = address(of: node.ref) else { continue }
                let visible = clip.intersection(frame).height > 2 && clip.intersection(frame).width > 2
                if !visible {
                    guard row.actions.contains("AXScrollToVisible"),
                          frame.maxY <= clip.minY + 2 || frame.minY >= clip.maxY - 2 else { continue }
                }
                links.append(RouteLink(id: row.id, label: row.label, address: url, visible: visible))
            default: break
            }
        }
        return links
    }

    /// Rebind after every suspension, including time spent waiting for a model.
    /// Verify the actual link and parent chain again just before dispatch.
    private func follow(_ link: RouteLink, in page: WebView, topic: String, matcher: PageTopic, stream: SurfaceStream?,
                        until end: ContinuousClock.Instant) async throws -> WebView {
        let fresh = try webView(capture(page.window.choice, until: end), topic: topic, matcher: matcher)
        let anchor = page.window.nodes[link.id]
        guard sameWindow(page.window, fresh.window), fresh.window.title == page.window.title,
              fresh.address == page.address, CFEqual(page.area.ref, fresh.area.ref),
              fresh.view.sameView(as: page.view), fresh.address?.admits(link.address) == true,
              try links(in: fresh).contains(link),
              CFEqual(fresh.window.nodes[link.id].ref, anchor.ref),
              bool(anchor.ref, "AXHidden") != true else { throw JourneyError.changed }

        var current = anchor.ref
        for _ in 0...ReadLimits().maxDepth {
            try Task.checkCancellation()
            guard let parent = try WindowReader.element(kAXParentAttribute, of: current) else { break }
            current = parent
            if CFEqual(parent, fresh.area.ref) { break }
        }
        let sensor = AXTreeSource(limits: ReadLimits(), focusedElement: nil, systemTextEdit: false, requireEnabledState: true)
        let action = link.visible ? kAXPressAction : "AXScrollToVisible"
        if link.visible && fresh.view.report.elements.contains(where: {
            Redaction.textRoles.contains($0.role) && ($0.redacted || !$0.value.isEmpty)
        }) { throw JourneyError.form }
        guard CFEqual(current, fresh.area.ref),
              case let .element(raw, _, _, _) = sensor.read(anchor.ref), raw.role == "AXLink",
              raw.enabled, !raw.editable, !raw.readFailed, raw.actions.contains(action),
              raw.title == anchor.raw.title, raw.description == anchor.raw.description,
              raw.frame == anchor.raw.frame, address(of: anchor.ref) == link.address,
              address(of: fresh.area.ref) == page.address else { throw JourneyError.changed }
        try validateWindow(fresh.window)
        guard ContinuousClock.now < end else { throw JourneyError.budget }
        try Task.checkCancellation()
        let status = AXUIElementPerformAction(anchor.ref, action as CFString)
        guard status == .success || status == .cannotComplete else {
            throw WindowOperationError.uncertain
        }

        do {
            return try await waitForPage(after: link, from: page, topic: topic, matcher: matcher, stream: stream, until: end)
        } catch is CancellationError {
            // Stop revokes actions immediately. If a press is still in flight,
            // let it land before a replacement task chooses its first link.
            if link.visible {
                await Task { [self] in
                    _ = try? await waitForPage(after: link, from: page, topic: topic, matcher: matcher,
                                              until: min(end, .now.advanced(by: .seconds(4))))
                }.value
            }
            throw CancellationError()
        }
    }

    private func waitForPage(after link: RouteLink, from page: WebView, topic: String, matcher: PageTopic,
                             stream: SurfaceStream? = nil,
                             until end: ContinuousClock.Instant) async throws -> WebView {
        // A press that timed out may still take effect. Poll only, even if
        // the previous document remains visible through several reads.
        var candidate: WebView?
        var observed = stream?.count
        let deadline = min(end, .now.advanced(by: .milliseconds(4400)))
        let waits = [75, 75, 120, 200, 320, 430, 550, 700, 850, 1000]
        var index = 0
        while ContinuousClock.now < deadline {
            // A paint may wake a poll, but never exhaust the time budget or
            // turn two landing reads into a single transient observation.
            let delay = candidate == nil ? waits[min(index, waits.count - 1)] : 75
            index += 1
            let wake = min(deadline, .now.advanced(by: .milliseconds(delay)))
            try await Task.sleep(for: .milliseconds(75))
            if let stream {
                while stream.count == observed && ContinuousClock.now < wake {
                    try await Task.sleep(for: .milliseconds(16))
                }
                observed = stream.count
            } else if ContinuousClock.now < wake {
                try await Task.sleep(until: wake, clock: .continuous)
            }
            guard ContinuousClock.now < end else { throw JourneyError.budget }
            let next: BoundWindow
            do { next = try capture(page.window.choice, until: end) }
            catch WindowReaderError.unresponsive { candidate = nil; continue }
            catch WindowReaderError.unverifiedWindow { candidate = nil; continue }
            guard sameWindow(page.window, next),
                  next.report.elements.first?.frame == page.window.report.elements.first?.frame
            else { throw JourneyError.changed }
            let view: WebView
            do { view = try webView(next, topic: topic, matcher: matcher) }
            catch JourneyError.noPage { candidate = nil; continue }
            if link.visible {
                if view.address == page.address && candidate == nil { continue }
                guard view.address?.sameDocument(as: link.address) == true else { throw JourneyError.changed }
                if CFEqual(view.area.ref, page.area.ref), view.view.sameView(as: page.view) { candidate = nil; continue }
            } else {
                guard view.address == page.address, CFEqual(view.area.ref, page.area.ref) else { throw JourneyError.changed }
                guard try links(in: view).contains(where: {
                    $0.visible && $0.address == link.address && $0.label == link.label
                        && CFEqual(next.nodes[$0.id].ref, page.window.nodes[link.id].ref)
                }) else { candidate = nil; continue }
            }
            if let candidate, candidate.window.title == view.window.title, candidate.page.title == view.page.title,
               CFEqual(candidate.area.ref, view.area.ref), candidate.view.sameView(as: view.view) {
                return view
            }
            candidate = view
        }
        throw JourneyError.stalled
    }
}

extension WindowDriver {
    /// One task owns the writer through each suspension. The desktop request
    /// is the authority for the destination. Web text cannot add another one.
    public func pursue(_ goal: DesktopGoal, chooser: RouteChooser? = nil, screen: ScreenObserver? = nil,
                       progress: @escaping JourneyProgress) async throws -> JourneyResult {
        guard !writing else { throw WindowOperationError.busy }
        clear()
        writing = true
        defer { writing = false; clear() }
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        let matcher = try PageTopic(goal.topic)
        if chooser != nil && !AutomaticControls.shareable(goal.topic) { throw JourneyError.unsafeTopic }
        var source = try capture(goal.source, until: end)
        let browser = Redaction.isBrowser(bundleID: goal.source.bundleID)
        for delay in [150, 350, 600] where source.report.awaitingContent || (browser && source.report.readingPages.isEmpty) {
            if !browser, screen != nil, goal.destination == nil, !source.report.webContentMissing,
               VisualSample.hasContentButton(source.report) { break }
            try await Task.sleep(for: .milliseconds(delay))
            let fresh = try capture(goal.source, until: end)
            guard sameWindow(source, fresh) else { throw JourneyError.changed }
            source = fresh
        }
        let original = source
        let web = browser || source.report.elements.contains { $0.role == "AXWebArea" }
        // Ordinary native transfers never need pixels. Prefer complete
        // native answers even when capture is enabled and the UI animates.
        var needsScreen = web
        if screen != nil, !web, goal.destination == nil {
            do {
                let match = try VisiblePassage.extract(from: source.report, goal: goal.topic)
                needsScreen = !match.partial && !matcher.matchesContent(match)
            } catch let failure as VisiblePassageError {
                needsScreen = failure == .noText || failure == .noMatch
            }
        }
        if needsScreen, !web, screen != nil, !original.hasProtectedContent {
            try await ScreenPreparation.shared.wait(until: end, progress: progress)
        }
        return try await observing(original, screen: needsScreen ? screen : nil, required: false) { stream in
            var ready = original
            var feedback = stream
            if let stream {
                do {
                    ready = try await self.streamWindow(original, stream: stream)
                    await screen?(.init(app: ready.report.appName, frames: stream.count, recognizedRegions: 0, reusedRegions: 0))
                }
                catch {
                    // Only setup may fall back. Never replay a journey that
                    // might already have pressed a link or written a field.
                    stream.close()
                    try Task.checkCancellation()
                    feedback = nil
                    ready = try capture(goal.source, until: end)
                    guard sameWindow(original, ready) else { throw JourneyError.changed }
                }
            }
            return try await journey(goal, original: ready, matcher: matcher, end: end, chooser: chooser,
                                     stream: feedback, screen: screen, progress: progress)
        }
    }

    private func journey(_ goal: DesktopGoal, original: BoundWindow, matcher: PageTopic, end: ContinuousClock.Instant,
                         chooser: RouteChooser?, stream: SurfaceStream?, screen: ScreenObserver?,
                         progress: @escaping JourneyProgress) async throws -> JourneyResult {
        let source = original
        var other: BoundWindow?
        var copy: String?
        var validatedField: String?
        if let app = goal.destination {
            let destination = try capture(app, until: end)
            try requireOneWindow(destination)
            let pair = snapshot([source, destination])
            let name: String
            if let requested = goal.field {
                name = requested
            } else {
                // A second field, even one the driver can't edit, makes
                // "into App" ambiguous. Never guess among blank controls.
                let fields = destination.report.elements.filter { Redaction.textRoles.contains($0.role) }
                guard fields.count == 1, let field = fields.first,
                      let binding = destination.bindings.first(where: { $0.node.observed.id == field.id })
                else { throw JourneyError.destination }
                name = binding.target.name
            }
            let command = "Copy \(goal.topic) into \(name)"
            guard let (_, field) = try? PassageTransfer.resolve(command, in: pair),
                  field.name.caseInsensitiveCompare(name) == .orderedSame,
                  let binding = destination.bindings.first(where: { $0.target == field }),
                  binding.node.raw.subrole.isEmpty,
                  RouteLink.safeField(field.name) else { throw JourneyError.destination }
            guard field.value.isEmpty || owns(binding, in: destination) else { throw JourneyError.occupied }
            other = destination
            copy = command
            validatedField = field.name
        }

        func finish(_ match: VisiblePassage, in frame: WorkspaceFrame, page: ReadingPage?,
                    route: RouteAddress?, pages: Int, scrolls: Int, requests: Int) async throws -> JourneyResult {
            var passage = match
            if let copy {
                let transfer = try PassageTransfer(goal: copy, in: frame, page: page,
                                                   compact: true, expectedPassage: match)
                guard let other, transfer.passage.isWeb == (page != nil),
                      matcher.matchesContent(transfer.passage) else { throw JourneyError.unusable }
                passage = transfer.passage
                let step = try WindowStep(transfer.localDecision(), in: frame)
                await progress("Writing \(transfer.destination.name) in \(transfer.destination.app)…")
                try Task.checkCancellation()
                guard ContinuousClock.now < end else { throw JourneyError.budget }
                // Enter the existing one-shot writer on this actor with no
                // intervening task. It rebinds both windows and reads back.
                writing = false
                let receipt = try await perform(step, transfer: transfer, route: route, initial: other)
                guard case .verified(let text) = receipt.effect, text == step.text else {
                    throw WindowOperationError.uncertain
                }
            }
            return JourneyResult(passage: passage, pageTitle: page?.title ?? frame.windows[0].windowTitle,
                                 pages: pages, scrolls: scrolls, requests: requests, writtenField: validatedField,
                                 destinationWindow: other?.report.windowTitle, capturedAt: frame.windows[0].capturedAt)
        }

        let browser = Redaction.isBrowser(bundleID: goal.source.bundleID)
        let query = copy == nil ? goal.topic : "Copy " + goal.topic
        if !browser, !source.report.truncated, !source.report.webContentMissing,
           !source.report.elements.contains(where: { $0.role == "AXWebArea" }) {
            // A native document never supplies link choices. Don't use this
            // fallback on browser chrome or a partially exposed web view.
            let frame = try publish([source] + (other.map { [$0] } ?? []))
            let excerpt: VisiblePassage
            do {
                excerpt = try VisiblePassage.extract(from: source.report, goal: query)
                guard !excerpt.isWeb, !excerpt.partial else { throw JourneyError.native }
                guard matcher.matchesContent(excerpt) else { throw VisiblePassageError.noMatch }
            } catch {
                let failure = error as? VisiblePassageError
                if failure == .noText || failure == .noMatch, copy == nil, let stream, let screen {
                    await progress("Reading visible text in \(source.report.appName)…")
                    return try await readSurface(source, matcher: matcher, stream: stream, screen: screen,
                                                 pages: 1, scrolls: 0, requests: 0)
                }
                if error as? VisiblePassageError == .noText { throw JourneyError.native }
                throw error
            }
            return try await finish(excerpt, in: frame, page: nil, route: nil, pages: 1, scrolls: 0, requests: 0)
        }
        var page = try webView(source, topic: query, matcher: matcher)
        // Use the same topic for matching and the final transfer selector.
        var visited: Set<RouteAddress> = []
        var scrolls = 0, transitions = 0, requests = 0
        var scanned = false
        var pending: RouteLink?
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < end else { throw JourneyError.budget }
            await progress("Reading \(goal.source.name) · page \(transitions + 1)")
            if let address = page.address { visited.insert(address) }
            let choices: [RouteLink]
            if let from = page.address {
                choices = try RouteLink.ranked(links(in: page), topic: matcher, visited: visited, from: from)
            } else { choices = [] }
            let local = try? RouteLink.localChoice(choices, topic: matcher)
            let hasMatch = try page.view.match() != nil
            let hint = page.view.next(excluding: [])
            let strongHint = hint.map { matcher.score($0.text, under: $0.heading) > 0 } ?? false
            if hasMatch || (!scanned && pending == nil && hint != nil && (strongHint || local == nil)) {
                let windows = [page.window] + (other.map { [$0] } ?? [])
                let frame = snapshot(windows)
                let search = try PageSearch(topic: query, in: frame, page: page.page)
                let scanResult = try await scan(search, in: windows, document: page.area, route: page.address,
                                           limit: PageSearch.maxScrolls - scrolls, cutoff: end) { count in
                        if count > 0 { await progress("Looking further down in \(goal.source.name)…") }
                    }
                let found: PageSearchResult
                switch scanResult {
                case .found(let result): found = result
                case .missed(let latest, let count):
                    scrolls += count
                    scanned = true
                    page = try webView(latest, topic: query, matcher: matcher)
                    continue
                }
                scrolls += found.scrolls
                return try await finish(found.passage, in: found.frame, page: found.page,
                                        route: page.address, pages: transitions + 1,
                                        scrolls: scrolls, requests: requests)
            }
            guard transitions < 5 else { throw JourneyError.budget }
            if choices.isEmpty, copy == nil, let screen, let stream {
                try await ScreenPreparation.shared.wait(until: end, progress: progress)
                await progress("Reading visible text in \(source.report.appName)…")
                return try await readSurface(page.window, matcher: matcher, stream: stream, screen: screen,
                                             pages: transitions + 1, scrolls: scrolls, requests: requests)
            }
            guard !choices.isEmpty else { throw JourneyError.noRoute }
            let link: RouteLink
            if let pending {
                guard let revealed = choices.first(where: {
                    $0.visible && $0.address == pending.address && $0.label == pending.label
                }) else { throw JourneyError.changed }
                link = revealed
            } else if let local {
                link = local
            } else if let chooser {
                guard requests < 3 else { throw JourneyError.budget }
                requests += 1
                await progress("Choosing a link · ChatGPT \(requests) of 3")
                try Task.checkCancellation()
                let labels = choices.map(\.label)
                let choice = try await withThrowingTaskGroup(of: Int?.self) { group in
                    group.addTask { try await chooser(goal.topic, labels) }
                    group.addTask {
                        try await Task.sleep(until: min(end, .now.advanced(by: .seconds(15))), clock: .continuous)
                        throw JourneyError.budget
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? nil
                }
                guard let index = choice,
                      choices.indices.contains(index) else { throw JourneyError.noRoute }
                link = choices[index]
            } else {
                guard let chosen = try RouteLink.localChoice(choices, topic: matcher) else { throw JourneyError.noRoute }
                link = chosen
            }
            guard link.visible || scrolls < PageSearch.maxScrolls else { throw JourneyError.budget }
            await progress(link.visible ? "Opening \(link.label)…" : "Revealing \(link.label)…")
            try Task.checkCancellation()
            page = try await follow(link, in: page, topic: query, matcher: matcher, stream: stream, until: end)
            if let stream, let screen {
                await screen(.init(app: source.report.appName, frames: stream.count, recognizedRegions: 0, reusedRegions: 0))
            }
            if link.visible { transitions += 1; pending = nil; scanned = false }
            else { scrolls += 1; pending = link }
        }
    }
}

// MARK: - Local screen observation

extension WindowDriver {
    public static func prepareScreenReader() {
        _ = ScreenPreparation.shared
    }

    private func openSurface(_ window: BoundWindow) async throws -> SurfaceStream {
        guard !window.hasProtectedContent, !window.report.truncated,
              let bounds = window.report.elements.first?.frame else { throw SightError.withheld }
        try validateWindow(window)
        let scope = SurfaceScope(pid: window.choice.id, bounds: bounds, title: window.title)
        return try await SurfaceStream.start(scope)
    }

    /// The driver owns capture for this request, including through waits for
    /// navigation. Closing it drops the last frame before the next job starts.
    private func observing<T: Sendable>(_ window: BoundWindow, screen: ScreenObserver?, required: Bool,
                                         run: (SurfaceStream?) async throws -> T) async throws -> T {
        guard screen != nil else {
            if required { throw SightError.permission }
            return try await run(nil)
        }
        let stream: SurfaceStream
        do { stream = try await openSurface(window) }
        catch {
            try Task.checkCancellation()
            if required { throw error }
            return try await run(nil)
        }
        defer { stream.close() }
        return try await run(stream)
    }

    // macOS installs a sharing indicator in the title bar as capture
    // starts. Rebind the working tree after that transition. A continuous
    // repaint must not block an otherwise valid Accessibility operation.
    private func streamWindow(_ window: BoundWindow, stream: SurfaceStream) async throws -> BoundWindow {
        _ = try await stream.next(until: .now.advanced(by: .seconds(2)))
        if !window.nodes.contains(where: { $0.raw.role == "AXWebArea" }) {
            let first = try capture(window.choice)
            try checkSurface(first, stream: stream, initial: window)
            try await Task.sleep(for: .milliseconds(100))
        }
        let ready = try capture(window.choice)
        try validateWindow(window)
        try checkSurface(ready, stream: stream, initial: window)
        return ready
    }

    private func checkSurface(_ window: BoundWindow, stream: SurfaceStream, initial: BoundWindow) throws {
        try validateWindow(window)
        guard sameWindow(initial, window), initial.title == window.title, !window.hasProtectedContent, !window.report.truncated,
              window.report.elements.first?.frame == stream.scope.bounds,
              !window.process.isHidden, CGPreflightScreenCaptureAccess()
        else { throw SightError.unstable }
    }

    /// Plain reads and local slide drafts may use pixel evidence. Pixel text
    /// is never copied directly to another app or passed to the link chooser.
    private func readSurface(_ source: BoundWindow, matcher: PageTopic, stream: SurfaceStream,
                             screen: @escaping ScreenObserver, pages: Int, scrolls: Int,
                             requests: Int) async throws -> JourneyResult {
        try checkSurface(source, stream: stream, initial: source)
        var reader = VisualReader(stream: stream, observer: screen)
        let sample = try await reader.sample(source.report, until: .now.advanced(by: .seconds(5)))
        let now = try capture(source.choice)
        try checkSurface(now, stream: stream, initial: source)
        try ensureCurrent(source, now)
        try ensureViewport(source, now)
        guard stream.current(sample.number) else { throw SightError.unstable }
        guard let text = sample.excerpt(matcher, report: now.report) else { throw SightError.missingText }
        let passage = VisiblePassage(text: text, isWeb: !now.report.readingPages.isEmpty, partial: true)
        var result = JourneyResult(passage: passage, pageTitle: now.report.windowTitle, pages: pages,
                                   scrolls: scrolls, requests: requests, writtenField: nil,
                                   destinationWindow: nil, capturedAt: now.report.capturedAt)
        result.optical = true
        return result
    }

    public func reveal(_ request: VisualRequest, screen: @escaping ScreenObserver,
                       progress: @escaping JourneyProgress) async throws -> String {
        guard !writing else { throw WindowOperationError.busy }
        writing = true
        clear()
        defer { writing = false; clear() }
        let window = try capture(request.source)
        guard !Redaction.isBrowser(bundleID: request.source.bundleID),
              !window.report.elements.contains(where: { $0.role == "AXWebArea" })
        else { throw SightError.noTarget }
        let matcher = try request.topic.map { try PageTopic($0) }
        guard !window.hasProtectedContent, !window.report.truncated else { throw SightError.withheld }
        try await ScreenPreparation.shared.wait(until: .now.advanced(by: .seconds(55)), progress: progress)
        await progress("Looking for “\(request.label)” in \(window.report.appName)…")
        return try await observing(window, screen: screen, required: true) { stream in
            guard let stream else { throw SightError.permission }
            let window = try await streamWindow(window, stream: stream)
            var reader = VisualReader(stream: stream, observer: screen)
            let before = try await reader.sample(window.report, until: .now.advanced(by: .seconds(5)))
            let index = try before.button(request.label, in: window.report)
            let first = window.nodes[index]
            await progress("Checking “\(request.label)”…")
            try Task.checkCancellation()
            let current = try capture(request.source)
            try checkSurface(current, stream: stream, initial: window)
            try ensureCurrent(window, current)
            try ensureViewport(window, current)
            let node = current.nodes[try before.button(request.label, in: current.report)]
            let raw = node.raw
            guard CFEqual(first.ref, node.ref), !raw.readFailed, !raw.hasChildren,
                  raw.actions.contains(kAXPressAction), !raw.toolbarMetadataOnly,
                  [raw.title, raw.description, raw.titleElementText, raw.help, raw.placeholder, raw.value]
                    .allSatisfy({ $0.isEmpty || SequencePrompt.key($0) == SequencePrompt.key(request.label) })
            else { throw SightError.noTarget }
            let target = WindowTarget(id: UUID(), app: current.report.appName, window: current.report.windowTitle,
                                      label: request.label, role: raw.role, value: raw.value, verbs: [.press],
                                      allowsSequence: false, allowsAutomatic: false)
            let binding = Binding(target: target, node: node, selectRow: false)
            try validatePath(binding, in: current)
            try validateControl(nil, binding: binding, scope: current)
            try validateWindow(current)
            guard stream.current(before.number) else { throw SightError.unstable }
            try Task.checkCancellation()
            let status = AXUIElementPerformAction(node.ref, kAXPressAction as CFString)
            guard status == .success || status == .cannotComplete else { throw SightError.unverified }
            let end = ContinuousClock.now.advanced(by: .seconds(4))
            await progress("Checking the result…")
            do {
                return try await verifyReveal(in: window, reader: &reader, before: before, matcher: matcher, until: end)
            } catch is CancellationError {
                // A press may still land, even after a timeout. Release the
                // stream immediately, then keep the writer reserved through
                // the observation window. No further input on cancellation.
                stream.close()
                await Task { try? await Task.sleep(until: end, clock: .continuous) }.value
                throw CancellationError()
            } catch { throw SightError.unverified }
        }
    }

    private func verifyReveal(in window: BoundWindow, reader: inout VisualReader, before: VisualSample,
                              matcher: PageTopic?, until end: ContinuousClock.Instant) async throws -> String {
        let stream = reader.stream
        var last = before.number
        var candidate: (title: String, text: String)?
        while ContinuousClock.now < end {
            try Task.checkCancellation()
            _ = try await stream.next(after: last, until: end)
            try await Task.sleep(for: .milliseconds(100))
            do {
                let changed = try capture(window.choice, until: end)
                // The same native window can acquire a new title after a
                // disclosure. capture() vets it again, including privacy.
                guard sameWindow(window, changed), !changed.hasProtectedContent,
                      changed.report.elements.first?.frame == stream.scope.bounds,
                      !changed.report.elements.contains(where: { $0.role == "AXWebArea" })
                else { throw SightError.unverified }
                if changed.report.truncated { candidate = nil; continue }
                try checkSurface(changed, stream: stream, initial: changed)
                let after = try await reader.sample(changed.report, after: last, until: end)
                let fresh = try capture(window.choice, until: end)
                guard sameWindow(window, fresh), !fresh.hasProtectedContent,
                      fresh.report.elements.first?.frame == stream.scope.bounds else { throw SightError.unverified }
                if fresh.report.truncated || fresh.title != changed.title { candidate = nil; continue }
                try checkSurface(fresh, stream: stream, initial: changed)
                try ensureCurrent(changed, fresh)
                try ensureViewport(changed, fresh)
                guard stream.current(after.number) else { candidate = nil; continue }
                // A static window may never deliver another frame. Sample
                // the latest image again after a second AX validation. Its
                // unchanged regions come from the per-task OCR cache.
                if let line = after.excerpt(matcher, report: fresh.report, excluding: before) {
                    if candidate?.title == fresh.title, candidate?.text == line { return line }
                    candidate = (fresh.title, line)
                } else {
                    candidate = nil
                    last = after.number
                }
            } catch WindowReaderError.unresponsive { candidate = nil }
            catch SightError.withheld { candidate = nil }
            catch WindowOperationError.busy { candidate = nil }
            catch WindowOperationError.stale { candidate = nil }
        }
        throw SightError.unverified
    }
}
