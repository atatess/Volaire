import AppKit
import SwiftUI
import VolaireAX
import VolaireCore

@main
struct Launcher {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
#if TRIAL
        // Without a plan it would look like Volaire but hear only recordings. Whoever opens it by hand wants the real one.
        if Trial.plan == nil, !args.dropFirst().contains(where: { $0.hasPrefix("--") && $0 != "--trial" }) { return Trial.handOver() }
#endif
        if args.count == 2, ["--check-access", "--request-screen-access"].contains(args[1]) {
            // The first launch looks this way whether the screen may be seen by now, without a second icon in the Dock.
            if args[1] == "--request-screen-access" { _ = NSApplication.shared }
            let screen = CGPreflightScreenCaptureAccess()
                || (args[1] == "--request-screen-access" && CGRequestScreenCaptureAccess())
            print("Accessibility=\(WindowReader.trustedEverywhere) ScreenRecording=\(screen) SomeApps=\(WindowReader.trusted)")
            return
        }
        if args.count == 3, ["--practice-window", "--practice-focus-test"].contains(args[1]),
           let document = UUID(uuidString: args[2]) {
            PracticeWindow.run(document: document, testFocus: args[1] == "--practice-focus-test")
        } else if args.contains("--check-practice") || args.contains("--measure-practice") {
            PracticeTest.run(measure: args.contains("--measure-practice"))
        } else {
            VolaireApp.main()
        }
    }
}
