import AppKit
import Testing
@testable import VolaireAX

/// Opt-in only. The caller compiles Scripts/CanvasFixture.swift. Each test
/// only addresses the child process it launched and reads its independent log.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_CANVAS_FIXTURE"] != nil))
@MainActor
struct ScreenLiveTests {
    final class Fixture {
        let process = Process()
        let pipe = Pipe()
        let seed = Int.random(in: 1...99999)
        init(_ mode: String) throws {
            let path = try #require(ProcessInfo.processInfo.environment["VOLAIRE_CANVAS_FIXTURE"])
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["--seed", String(seed), "--mode", mode, "--timeout", "25"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
        func stop() { if process.isRunning { process.terminate() } }
        func records() throws -> [[String:Any]] {
            stop()
            let data = try #require(try pipe.fileHandleForReading.readToEnd())
            return try data.split(separator: 10).map {
                try #require(try JSONSerialization.jsonObject(with: Data($0)) as? [String:Any])
            }
        }
        @MainActor func app() async throws -> AppChoice {
            try await Task.sleep(for: .milliseconds(600))
            return try #require(WindowReader.applications().first { $0.id == process.processIdentifier })
        }
    }

    @Test func changingSurface() async throws {
        _ = NSApplication.shared
        let fixture = try Fixture("changing")
        defer { fixture.stop() }
        let app = try await fixture.app()
        let report = try await WindowReader.read(pid: app.id)
        let rect = try #require(report.elements.first?.frame)
        let controls = report.elements.filter { $0.role == "AXButton" && $0.subrole.isEmpty && $0.actions.contains("AXPress") }
        print("Canvas AX", rect, controls.count, "buttons, truncated:", report.truncated)
        #expect(controls.count == 2)
        #expect(report.elements.allSatisfy { !$0.label.contains("Show details") && !$0.value.contains("Harbor arrivals") })
        let start = ContinuousClock.now
        let feed = try await SurfaceStream.start(.init(pid: app.id, bounds: rect, title: report.windowTitle))
        do {
            let first = try await feed.next(until: .now.advanced(by: .seconds(3)))
            let elapsed = start.duration(to: .now)
            var ocr = ScreenText()
            let words = try ocr.read(first.1, excluding: [])
            print("First frame", elapsed, first.1.width, first.1.height, "pixels, lines", words.count)
            #expect(words.contains { $0.text == "Show details" })
            let next = try await feed.next(after: first.0, until: .now.advanced(by: .seconds(3)))
            let secondWords = try ocr.read(next.1, excluding: [])
            #expect(words != secondWords)
            #expect(next.0 > first.0)
            let reads = ocr.regionsRead
            let repeated = try ocr.read(next.1, excluding: [])
            #expect(repeated == secondWords)
            #expect(ocr.regionsRead == reads && ocr.regionsReused > 0)
            feed.close()
            #expect(!feed.current(next.0))
            let events = try fixture.records()
            #expect(!events.contains { $0["event"] as? String == "press" })
        } catch {
            feed.close()
            throw error
        }
    }

    @Test(arguments: ["normal", "duplicate", "delayed", "private", "cancel", "read", "unverified",
                      "noTopic", "cancelAfter", "moving", "replace", "retitle", "privateAfter", "loading"])
    func visualTask(_ mode: String) async throws {
        _ = NSApplication.shared
        let fixtureMode = switch mode {
        case "cancel", "read", "unverified", "noTopic": "normal"
        case "cancelAfter": "delayed"
        case "moving": "onDemand"
        default: mode
        }
        let fixture = try Fixture(fixtureMode)
        defer { fixture.stop() }
        let app = try await fixture.app()
        let driver = WindowDriver()
        let check = "Museum admission costs \(11 + fixture.seed % 89) crowns for each adult."
        let start = ContinuousClock.now
        if mode == "read" {
            let goal = try DesktopGoal("Find harbor arrivals", apps: [app], front: app)
            let answer = try await driver.pursue(goal, screen: { _ in }, progress: { _ in })
            #expect(answer.optical && answer.passage.text.contains("Harbor arrivals start at 8 am"))
        } else {
            let topic = mode == "unverified" ? "summer ticket prices" : "museum admission"
            let command = "Click Show details in Canvas" + (mode == "noTopic" ? "" : ", then find " + topic)
            let request = try #require(try VisualRequest.parse(command, apps: [app], front: app))
            do {
                let result = try await driver.reveal(request, screen: { activity in
                    print("Stream", mode, activity.frames, activity.recognizedRegions, activity.reusedRegions)
                }, progress: { message in
                    if mode == "moving", message.hasPrefix("Checking “") {
                        // The disposable child moves only after OCR has
                        // matched the button. No race with Vision warm-up.
                        #expect(kill(app.id, SIGUSR1) == 0)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    if (mode == "cancel" && message.hasPrefix("Checking “"))
                        || (mode == "cancelAfter" && message == "Checking the result…") {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                })
                #expect(["normal", "delayed", "noTopic", "replace", "retitle", "loading"].contains(mode))
                #expect(result == check)
            } catch {
                switch mode {
                case "duplicate": #expect(error as? SightError == .ambiguous)
                case "private": #expect(error as? WindowReaderError == .privateWindow)
                case "cancel", "cancelAfter": #expect(error is CancellationError)
                case "moving":
                    #expect(error as? WindowOperationError == .stale || error as? SightError == .unstable)
                case "unverified", "privateAfter": #expect(error as? SightError == .unverified)
                default: throw error
                }
            }
        }
        print("Visual trial", mode, start.duration(to: .now))
        let events = try fixture.records()
        let presses = events.filter { $0["event"] as? String == "press" }
        let shouldPress = ["normal", "delayed", "unverified", "cancelAfter", "noTopic", "replace", "retitle",
                           "privateAfter", "loading"].contains(mode)
        if mode == "moving" { #expect(events.contains { $0["reason"] as? String == "changed" }) }
        #expect(presses.count == (shouldPress ? 1 : 0))
        #expect(presses.allSatisfy { $0["control"] as? String == "details" })
        if shouldPress { #expect(events.contains { $0["revealedFact"] as? String == check }) }
    }
}
