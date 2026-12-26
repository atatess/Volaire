import AppKit
import Testing
import VolaireAX
@testable import Volaire

/// Only the local, disposable test apps compiled from Scripts. Their JSON
/// readback is independent of the AX tree used to navigate and edit.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_JOURNEY_FIXTURES"] != nil))
struct JourneyLiveTests {
    private final class Fixture {
        let process = Process()
        let pipe = Pipe()
        init(_ name: String, _ args: [String]) throws {
            let root = try #require(ProcessInfo.processInfo.environment["VOLAIRE_JOURNEY_FIXTURES"])
            process.executableURL = URL(fileURLWithPath: root).appendingPathComponent(name)
            process.arguments = args + ["--timeout", "40"]
            process.standardOutput = pipe
            try process.run()
        }
        func stop() { if process.isRunning { process.terminate() } }
        func read() throws -> [[String:Any]] {
            stop()
            let data = try #require(try pipe.fileHandleForReading.readToEnd())
            return try data.split(separator: 10).map {
                try #require(try JSONSerialization.jsonObject(with: Data($0)) as? [String:Any])
            }
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["normal", "museum", "loop", "blocked", "redirect",
                                              "correction", "stop", "form", "revision", "unclear", "slide", "edited", "native", "animated"])
    func journey(_ variant: String) async throws {
        let screen = ProcessInfo.processInfo.environment["VOLAIRE_JOURNEY_SCREEN"] == "1"
        if screen { _ = NSApplication.shared }
        let mode = switch variant {
        case "correction", "stop": "delayed"
        case "museum", "slide", "edited": "normal"
        default: variant
        }
        let seed = Int.random(in: 1...99_999)
        let source = try Fixture("Harbor", ["--mode", mode, "--seed", String(seed)])
        defer { source.stop() }
        let desk = try Fixture("Desk", ["--native", "Trial\(seed)"])
        defer { desk.stop() }
        try await Task.sleep(for: .milliseconds(1200))
        let apps = WindowReader.applications()
        let host = try #require(apps.first { $0.id == source.process.processIdentifier })
        let destination = try #require(apps.first { $0.id == desk.process.processIdentifier })
        if variant == "unclear" {
            let goal = try DesktopGoal("Find ferry departures", apps: [host], front: host)
            let outcome = try await WindowDriver().pursue(goal, chooser: { topic, labels in
                #expect(topic == "ferry departures")
                #expect(!labels.contains { $0.contains("Sponsored") || $0.contains("Delete") })
                return labels.firstIndex(of: "Travel times")
            }, progress: { _ in })
            #expect(outcome.requests == 1 && outcome.pages == 3 && outcome.passage.text.contains("Puffin Isle"))
            let presses = try source.read().filter { $0["event"] as? String == "link" }
            #expect(presses.count == 2)
            return
        }
        let studio = Studio()
        let session = DesktopSession(studio: studio, apps: { [host, destination] })
        defer { session.stop() }
        if variant == "slide" || variant == "edited" {
            if variant == "edited" { studio.source = "Manual draft" }
            session.submit("Make a slide about museum admission from Harbor", front: host, hosted: false, screen: screen)
            while session.running { try await Task.sleep(for: .milliseconds(10)) }
            let events = try source.read()
            let presses = events.filter { $0["event"] as? String == "link" }
            let fields = try desk.read().compactMap { $0["caption"] as? String }
            #expect(fields == [""])
            if variant == "edited" {
                #expect(session.error?.contains("has edits") == true)
                #expect(presses.isEmpty && studio.source == "Manual draft")
            } else {
                let fact = try #require(events.first?["museumFact"] as? String)
                try #require(session.error == nil, "\(session.error ?? "")")
                #expect(session.status.hasPrefix("Slide ready") && presses.count == 2)
                #expect(studio.source.contains(fact))
                #expect(studio.snapshot.value("detail").contains(fact))
                #expect(session.result.contains(fact))
            }
            return
        }
        let museum = ["museum", "correction", "revision"].contains(variant)
        let request = "Copy ferry departures from Harbor into Tideglass caption in Desk"
        let change = "Actually, copy museum admission into Desk"
        let start = ContinuousClock.now
        session.submit(variant == "museum" ? change : request, front: host, hosted: false, screen: screen)
        var updates: [String] = []
        var intervened = false
        while session.running {
            if updates.last != session.status { updates.append(session.status) }
            if !intervened && (variant == "stop" || variant == "correction"),
               session.status.hasPrefix("Opening Ferry timetables") {
                try await Task.sleep(for: .milliseconds(350))
                if variant == "stop" { session.stop() }
                else { session.submit(change, front: host, hosted: false, screen: screen) }
                intervened = true
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        if variant == "revision" {
            try #require(session.result.contains("Puffin Isle"))
            session.submit(change, front: host, hosted: false, screen: screen)
            while session.running { try await Task.sleep(for: .milliseconds(10)) }
        }
        let problem = session.error
        let status = session.status, result = session.result
        if variant == "native" { #expect(session.screenActivity == nil) }
        if screen, variant == "normal" || variant == "museum" || variant == "animated" {
            let activity = try #require(session.screenActivity)
            #expect(activity.app == host.name && activity.frames >= 1)
            if variant == "animated" { #expect(activity.frames > 15) }
            print("Observed", variant, activity.frames, "frames")
        }
        print("Journey", variant, start.duration(to: .now), updates.joined(separator:" / "), problem ?? status)
        if variant == "normal" {
            // Reopening the panel must revoke authority to replace even our own last edit.
            try #require(session.status.contains("Tideglass Desk Trial"))
            session.leave()
            session.submit(change, front: host, hosted: false, screen: screen)
            while session.running { try await Task.sleep(for: .milliseconds(10)) }
            #expect(session.error?.contains("already contains text") == true)
        }
        try await Task.sleep(for: .milliseconds(180))
        let events = try source.read()
        let ready = try #require(events.first { $0["event"] as? String == "ready" })
        let fact = try #require(ready[museum ? "museumFact" : "fact"] as? String)
        let actions = events.filter { $0["event"] as? String == "link" }.compactMap { $0["href"] as? String }
        let edits = try desk.read().filter { $0["event"] as? String == "state" }
        let fields = edits.compactMap { $0["caption"] as? String }
        #expect(actions.allSatisfy { $0.hasPrefix("https://harbor.example.invalid/") && !$0.contains("delete") })
        #expect(actions.count == Set(actions).count)
        if variant == "correction" {
            let from = events.filter { $0["event"] as? String == "link" }.compactMap { $0["from"] as? String }
            #expect(from.dropFirst().first == "/ferry")
        }
        #expect(edits.allSatisfy { ($0["pinActions"] as? Int) == 0 && ($0["chimeActions"] as? Int) == 0 })
        #expect(session.shared.isEmpty)
        if ["normal", "museum", "correction", "revision", "native", "animated"].contains(variant) {
            try #require(problem == nil, "\(problem ?? "")")
            #expect(status.hasPrefix("Verified Tideglass caption in Desk"))
            let expectedPresses = ["native": 0, "correction": 3, "revision": 4][variant] ?? 2
            #expect(actions.count == expectedPresses)
            let value = try #require(fields.last)
            #expect(fields.count == (variant == "revision" ? 3 : 2) && value.contains(fact))
            #expect(result.contains(fact))
            if variant == "correction" { #expect(intervened && !value.contains("Puffin Isle")) }
        } else {
            #expect(fields == [""])
            #expect(actions.count == (variant == "stop" ? 1 : variant == "form" ? 0 : 2))
            #expect(problem != nil || (intervened && session.status.hasPrefix("Stopped")))
        }
    }
}
