import AppKit
import VolaireAX

/// The two permissions macOS keeps in a list together with the signature of the app.
/// An entry from a copy with another signature still says "on" there, but does not count for this one: “Failed to match existing code requirement”.
/// So Volaire takes its own old entry off the list before it asks. That is only right as long as it has no permission.
enum Grant: String, Sendable {
    case hands = "Accessibility", eyes = "ScreenCapture"

    @MainActor func ask(again: Bool) {
        guard !again else { return openList() }
        Task {
            // This copy can be the only one that has not heard of it yet. So another one looks, and only its clear no counts.
            if let answer = await Self.ofNewCopy(), answer.refuses(self), self == .eyes || !WindowReader.trusted { await leaveList() }
            switch self {
            // Only these questions put Volaire on the lists.
            case .hands: WindowReader.askForTrust()
            case .eyes: _ = CGRequestScreenCaptureAccess()
            }
            // Since macOS 27.3 the first question may show nothing, and the user puts Volaire on the list by hand.
            if self == .hands, Lists.here.everything != nil { openList() }
        }
    }

    @MainActor func openList() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(rawValue)")!)
    }

    func leaveList() async {
        guard let me = Bundle.main.bundleIdentifier else { return }
        // Without this macOS may not know the name, and it takes the signature for the new entry from the copy it knows under that name.
        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        // The last one is for single apps. Only macOS 27.3 and later know it.
        for list in self == .hands ? [rawValue, "AccessibilityPerTarget"] : [rawValue] { _ = await run(URL(filePath: "/usr/bin/tccutil"), ["reset", list, me]) }
    }

    /// What macOS says to a copy of Volaire that opens now.
    struct Answer {
        let allowed: Set<Grant>
        /// Its hands may reach some apps, but not all.
        let someApps: Bool

        /// Nil if it has not said everything.
        init?(_ text: String) {
            let words = text.split(whereSeparator: \.isWhitespace)
            func says(_ name: String) -> Bool? { words.contains("\(name)=true") ? true : words.contains("\(name)=false") ? false : nil }
            guard let hands = says("Accessibility"), let eyes = says("ScreenRecording"), let some = says("SomeApps") else { return nil }
            var allowed: Set<Grant> = []
            if hands { allowed.insert(.hands) }
            if eyes { allowed.insert(.eyes) }
            self.allowed = allowed
            someApps = some && !hands
        }

        /// Nothing would be lost with the entry on the list.
        func refuses(_ grant: Grant) -> Bool { !allowed.contains(grant) && !(grant == .hands && someApps) }
    }

    static func ofNewCopy() async -> Answer? {
        guard let me = Bundle.main.executableURL else { return nil }
        return Answer(await run(me, ["--check-access"]))
    }

    /// What a small program says, if it does so within five seconds.
    private static func run(_ program: URL, _ arguments: [String]) async -> String {
        await Task.detached {
            let process = Process(), pipe = Pipe()
            (process.executableURL, process.arguments, process.standardOutput, process.standardError) = (program, arguments, pipe, FileHandle.nullDevice)
            guard (try? process.run()) != nil else { return "" }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
            let answer = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            return String(decoding: answer, as: UTF8.self)
        }.value
    }
    private func run(_ program: URL, _ arguments: [String]) async -> String { await Self.run(program, arguments) }
}
