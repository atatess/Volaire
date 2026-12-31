import AppKit
import ApplicationServices
import os

/// Read-only accessibility sensor. It never writes to another app, posts input or prompts.
public enum WindowReader {
    /// One read at a time, off the main thread, because AX calls block.
    private static let queue = DispatchQueue(label: "volaire.ax.reader", qos: .userInitiated)

    /// Whether this process already has Accessibility access. Never shows a prompt.
    public static var trusted: Bool { AXIsProcessTrusted() }

    /// Whether that goes for every app. Since macOS 27.3 the user can keep it to some, and `trusted` is true for one already.
    public static var trustedEverywhere: Bool {
        guard trusted, #available(macOS 27.3, *) else { return trusted }
        return AXIsProcessTrustedWithOptions(everyApp as CFDictionary)
    }

    /// macOS asks the user, and puts this app on its list.
    public static func askForTrust() {
        var question: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if #available(macOS 27.3, *) { question.merge(everyApp) { $1 } }
        _ = AXIsProcessTrustedWithOptions(question as CFDictionary)
    }

    /// `kAXTrustedCheckOptionTargetBundleIdentifier` and `kAXTrustedCheckTargetAllApplications`, which older systems do not have.
    private static let everyApp: [String: any Sendable] = ["AXTrustedCheckOptionTargetBundleIdentifier": "*"]

    public static var screenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Regular GUI apps other than this process, sorted by name.
    @MainActor public static func applications() -> [AppChoice] {
        NSWorkspace.shared.runningApplications
            .filter(isInspectable)
            .map { app in
                AppChoice(
                    id: app.processIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? "Unnamed app",
                    bundleID: app.bundleIdentifier ?? "")
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads the focused window, or failing that the main window, of one explicitly chosen app.
    public static func read(pid: Int32) async throws -> WindowReport {
        var report = try await readOnce(pid: pid)
        for delay in [120, 320] {
            guard report.awaitingContent else { break }
            try await Task.sleep(for: .milliseconds(delay))
            report = try await readOnce(pid: pid)
        }
        return report
    }

    private static func readOnce(pid: Int32) async throws -> WindowReport {
        try Task.checkCancellation()
        guard pid != ProcessInfo.processInfo.processIdentifier else { throw WindowReaderError.selfInspection }
        // The instance is kept so a reused process identifier can be detected after the read.
        let target = await MainActor.run {
            () -> (app: NSRunningApplication, name: String, bundleID: String)? in
            guard let app = NSRunningApplication(processIdentifier: pid), isInspectable(app) else { return nil }
            return (app, app.localizedName ?? app.bundleIdentifier ?? "Unnamed app", app.bundleIdentifier ?? "")
        }
        guard let target else { throw WindowReaderError.appNotFound }
        guard !Redaction.isSensitiveApp(bundleID: target.bundleID) else { throw WindowReaderError.sensitiveApp }
        guard trusted else { throw WindowReaderError.notTrusted }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let browser = Redaction.isBrowser(bundleID: target.bundleID)
        let systemTextEdit = target.bundleID == "com.apple.TextEdit"
            && target.app.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/TextEdit.app"
        let report = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try snapshot(pid: pid, appName: target.name, browser: browser, systemTextEdit: systemTextEdit, limits: ReadLimits()) {
                            cancelled.withLock { $0 }
                        }
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        let unchanged = await MainActor.run {
            !target.app.isTerminated && NSRunningApplication(processIdentifier: pid) == target.app
        }
        guard unchanged else { throw WindowReaderError.appNotFound }
        return report
    }

    static func isInspectable(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && !app.isTerminated
            && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }

    private static func snapshot(
        pid: Int32, appName: String, browser: Bool, systemTextEdit: Bool, limits: ReadLimits, isCancelled: () -> Bool
    ) throws -> WindowReport {
        if isCancelled() { throw CancellationError() }
        let start = ContinuousClock.now
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, limits.messagingTimeout)

        // Chromium builds its accessibility tree once a client asks for the application's role.
        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)

        var window: AXUIElement?
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] where window == nil {
            window = try element(name, of: app)
        }
        guard let window, !CFEqual(window, app) else { throw WindowReaderError.noWindow }
        AXUIElementSetMessagingTimeout(window, limits.messagingTimeout)

        var titleValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleValue)
        let title = try vetTitle(titleValue as? String, status: status, browser: browser)

        let focused = try? element(kAXFocusedUIElementAttribute, of: app)
        let tree = Traversal.run(
            root: window,
            source: AXTreeSource(limits: limits, focusedElement: focused, systemTextEdit: systemTextEdit),
            limits: limits,
            shouldStop: { isCancelled() || start.duration(to: .now) >= limits.deadline })
        if isCancelled() { throw CancellationError() }

        let webContentMissing = tree.isWebContentMissing(browser: browser)
        return WindowReport(
            appName: Redaction.clean(appName, limit: limits.maxLabel).text,
            windowTitle: Redaction.clean(title, limit: limits.maxLabel).text,
            elements: tree.elements,
            truncated: tree.truncated || webContentMissing,
            webContentMissing: webContentMissing)
    }

    /// Returns the title only if it was read well enough to rule out an announced private window.
    static func vetTitle(_ title: String?, status: AXError, browser: Bool) throws -> String {
        // An unknown title could belong to a private window, so fail rather than guess.
        switch AXOutcome(status) {
        case .unanswered: throw WindowReaderError.unresponsive
        case .failed: throw WindowReaderError.unverifiedWindow
        case .value, .absent: break
        }
        let title = title ?? ""
        if browser, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw WindowReaderError.unverifiedWindow
        }
        guard !Redaction.isPrivateWindow(title: title, browser: browser) else {
            throw WindowReaderError.privateWindow
        }
        return title
    }

    static func element(_ name: String, of node: AXUIElement) throws -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(node, name as CFString, &value)
        switch status {
        case .success:
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(value, to: AXUIElement.self)
        case .noValue, .attributeUnsupported: return nil
        case .apiDisabled: throw WindowReaderError.notTrusted
        case .cannotComplete: throw WindowReaderError.unresponsive
        case .invalidUIElement: throw WindowReaderError.appNotFound
        default: throw WindowReaderError.accessibility(code: status.rawValue)
        }
    }
}
