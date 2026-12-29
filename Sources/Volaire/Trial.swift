#if TRIAL
import AppKit
import CoreGraphics
import Foundation
import VolaireAuth
import VolaireLive
import VolaireTransport
import VolaireVoice
import os

/// Runs written requests one after another and records every step with its time.
/// Exists only in measurement builds, because it lets a file command the whole Mac.
///
/// `open -n Volaire.app --args --trial plan.json`
@MainActor
enum Trial {
    struct Plan: Decodable {
        struct Later: Decodable {
            /// Seconds after the request, or after the first step if `acted` is set.
            var after: Double
            var acted: Bool?
            /// New words. None means Stop.
            var say: String?
        }
        /// A recording that is played to the recogniser, not to the room. No microphone is used.
        /// On the picture only: somebody says `words`, and later it turns out that they were nothing. Then `next` is typed.
        struct Aside: Decodable { var words: String, next: String? }
        struct Line: Decodable {
            var file: String
            /// Seconds of silence before it.
            var after: Double?
        }
        struct Task: Decodable {
            var name: String
            var request: String
            /// The request is spoken instead of typed.
            var speech: [Line]?
            var aside: Aside?
            /// Seconds before it is stopped.
            var limit: Double?
            /// Run before the request, such as opening a page. Not timed.
            var open: [String]?
            /// A practice program and its arguments. It is closed after the task.
            var fixture: [String]?
            var settle: Double?
            /// Answers steps that wait for the user. No answer means no.
            var allow: Bool?
            /// What the user says or does while it works.
            var later: [Later]?
        }
        /// A folder of request bodies to time, `CASE.TURN.json`, in place of tasks.
        var bench: String?
        /// Cases of a bench that run at the same time. More than one is for answers, not for times.
        var lanes: Int?
        /// Checks the times of the Mac's own sound, which is what the echo filter needs. Plays something nobody can hear.
        var echo: Bool?
        /// A picture that stands in for the Mac, so only the start of each task is timed and nothing is touched.
        var paper: String?
        /// Nobody calls Volaire up. One microphone hears all of a task's speech, talk between people as well, and Volaire has to tell what is for it.
        /// This says what else is heard: “quiet”, “music” or “call”. With `paper`, only the first task counts.
        var room: String?
        var out: String
        var setup: LiveSetup?
        /// Another provider in place of ChatGPT. Its key comes from VOLAIRE_PROVIDER_KEY, never from this file.
        var provider: Service?
        struct Service: Decodable { var base: String, model: String, effort: String? }
        var tasks: [Task]
        /// Fixed replies in place of ChatGPT, to test the app without a sign-in. One that starts with “answer ” is words, the others are steps.
        var replies: [String]?
        /// Seconds the user must have been away from the mouse and keyboard before each task.
        var idle: Double?
        /// Seconds between tasks, for looking at the outcome.
        var rest: Double?
    }

    /// Opens the newest build that is made for use, next to this one.
    static func handOver() {
        let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let builds = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "dist"), includingPropertiesForKeys: nil)) ?? []
        let newest = builds.filter { $0.lastPathComponent.wholeMatch(of: #/\d+\.\d+/#) != nil }
            .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        guard let app = newest?.appending(path: "Volaire.app") else { return }
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)
    }

    nonisolated static let plan: Plan? = {
        let arguments = CommandLine.arguments
        guard let at = arguments.firstIndex(of: "--trial"), arguments.count > at + 1,
              let data = FileManager.default.contents(atPath: arguments[at + 1]) else { return nil }
        do { return try JSONDecoder().decode(Plan.self, from: data) } catch {
            print("trial: \(error)")
            exit(64)
        }
    }()

    static var studio: Studio {
        if plan?.replies != nil { return Studio(connection: Scripted()) }
        guard let service = plan?.provider else { return Studio() }
        do {
            let provider = try Provider(base: service.base, model: service.model, effort: service.effort ?? "")
            let account = ProviderConnection.Account(provider: provider, key: ProcessInfo.processInfo.environment["VOLAIRE_PROVIDER_KEY"] ?? "")
            let data = try JSONEncoder().encode(account)
            // Only in memory, so the user's own sign-in and Keychain stay as they are.
            return Studio(connection: ProviderConnection(plan: Scripted(), vault: ProviderVault(exists: { true }, read: { data }, write: { _ in }, delete: {})))
        } catch {
            print("trial: \(error)")
            exit(64)
        }
    }

    static var mind: Mind? {
        guard let replies = plan?.replies else { return nil }
        let left = OSAllocatedUnfairLock(initialState: replies)
        return { _ in
            let reply = left.withLock { $0.isEmpty ? "done nothing left" : $0.removeFirst() }
            // “answer It was May.” comes as words, a few at a time, like the real ones.
            if reply.hasPrefix("answer ") {
                return AsyncThrowingStream { sink in
                    Task {
                        for word in reply.dropFirst(7).split(separator: " ", omittingEmptySubsequences: false) {
                            try? await Task.sleep(for: .milliseconds(30))
                            sink.yield(.words(word + " ", final: true))
                        }
                        sink.yield(.finished(LiveUsage()))
                        sink.finish()
                    }
                }
            }
            return AsyncThrowingStream { sink in
                sink.yield(.call(id: UUID().uuidString))
                sink.yield(.commands(reply))
                sink.yield(.finished(LiveUsage()))
                sink.finish()
            }
        }
    }

    private static var lines: [Plan.Line] = []
    /// When the spoken request started and when its last word ends.
    nonisolated private static let spoken = OSAllocatedUnfairLock(initialState: (start: 0.0, end: 0.0))

    static var voice: Voice {
        let other = plan?.room == "music" ? OtherSound(playing: ["com.spotify.client"]) : plan?.room == "call" ? OtherSound(recording: ["us.zoom.xos"]) : OtherSound()
        let voice = Voice(defaults: UserDefaults(suiteName: "app.volaire.trial") ?? .standard, othersSound: { other }, ear: {
            let ear = OSAllocatedUnfairLock<[Double]>(initialState: [])
            let file = try FileEar(lines.map { .init(URL(fileURLWithPath: $0.file), after: $0.after ?? 0.3) }, silence: 600) {
                let start = CACurrentMediaTime(), ends = ear.withLock { $0 }
                spoken.withLock { $0 = (start, start + (ends.last ?? 0)) }
                log("speech", "starts, words end after " + ends.map { String(format: "%.2f", $0) }.joined(separator: " "))
            }
            ear.withLock { $0 = file.ends }
            return file
        })
        voice.trace = log
        return voice
    }

    private final class Scripted: PlanConnecting {
        let expiresAt: Date? = Date().addingTimeInterval(3000)
        let renewable = true
        let session = 0
        var ended: (@MainActor () -> Void)?
        func connect() async throws -> [PlanModel] { [PlanModel(id: "gpt-0-terra", name: "Script")] }
        func resume() async throws -> [PlanModel]? { try await connect() }
        func renew() async throws -> Date? { expiresAt }
        func live(after refused: LiveClient?) async throws -> LiveClient { throw ConnectionError.expired }
        func complete(model: String, input: String) async throws -> String { throw ConnectionError.expired }
        func disconnect() {}
        func forget() throws {}
    }

    nonisolated static func log(_ kind: String, _ text: String) {
        guard let plan else { return }
        let entry: [String: Any] = ["t": (CACurrentMediaTime() * 1000).rounded() / 1000, "kind": kind, "text": text]
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        line.append(10)
        lock.withLock {
            if !FileManager.default.fileExists(atPath: plan.out) { FileManager.default.createFile(atPath: plan.out, contents: nil) }
            guard let file = FileHandle(forWritingAtPath: plan.out) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: line)
        }
    }
    nonisolated private static let lock = NSLock()
    /// The user touched the Mac during a task. Measuring must never compete with them.
    nonisolated private static let interrupted = OSAllocatedUnfairLock(initialState: false)

    static func start(_ desktop: Desktop) {
        guard let plan else { return }
        desktop.live.trace = { kind, text in
            log(kind, text)
            if kind == "takeover" { interrupted.withLock { $0 = true } }
        }
        LiveDebug.heard = { log("server", $0) }
        witnessNews { log("news", $0.count > 12 ? "\($0.count) squares" : $0.joined(separator: " ")) }
        Task {
            await run(plan, desktop)
            NSApp.terminate(nil)
        }
    }

    private static func run(_ plan: Plan, _ desktop: Desktop) async {
        if plan.echo == true {
            let found = await EchoCheck.run()
            return log("echo", found.map { $0.sorted { $0.key < $1.key }.map { "\($0.key): \(String(format: "%.1f", $0.value))" }.joined(separator: " · ") } ?? "not possible now")
        }
        await desktop.studio.resumed()
        guard desktop.studio.signedIn else { return log("abort", "not signed in") }
        if #available(macOS 26, *) { log("reader", await Reader.loaded() == nil ? "missing" : "ready") }
        log("models", desktop.studio.models.map(\.id).joined(separator: " "))
        if let folder = plan.bench { return await bench(folder, desktop.studio.connection, lanes: plan.lanes ?? 1) }
        if let picture = plan.paper { return await paper(picture, plan, desktop.studio) }
        guard desktop.trusted, desktop.screenAllowed else { return log("abort", "missing permission") }
        let live = desktop.live
        var ended: Double?
        for task in plan.tasks {
            // Between two tasks it is enough that nobody touched the Mac since the last one.
            let untouched = ended.map { sinceTouch() > CACurrentMediaTime() - $0 - 0.2 } ?? false
            if !untouched, !(await userIsAway(plan.idle ?? 5)) { return log("abort", "the user is using the Mac") }
            for item in task.open ?? [] {
                guard let url = URL(string: item).flatMap({ $0.scheme == nil ? nil : $0 }) ?? Optional(URL(fileURLWithPath: item)) else { continue }
                NSWorkspace.shared.open(url)
            }
            var fixture: Process?
            if let command = task.fixture, let path = command.first {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = Array(command.dropFirst())
                do { try process.run() } catch { return log("abort", "no fixture") }
                fixture = process
            }
            defer { fixture?.terminate() }
            try? await pause(task.settle ?? 1.5)
            log("task", task.name)
            // The voice may open with the panel, so its words have to be there first.
            lines = task.speech ?? []
            spoken.withLock { $0 = (0, .infinity) }
            if plan.room == nil { desktop.summon() }
            try? await pause(0.4)
            if task.speech != nil {
                if !desktop.voice.isOpen { desktop.voice.toggle() }
                if plan.room != nil { desktop.voice.unattend() }
            } else {
                desktop.goal = task.request
                guard desktop.submit() else { log("abort", "not accepted"); return }
            }
            let began = CACurrentMediaTime()
            func stillSpeaking() -> Bool { task.speech != nil && CACurrentMediaTime() < min(spoken.withLock { $0.end } + 2.5, began + (plan.room == nil ? 60 : 600)) }
            var later = task.later ?? []
            var acted: Double?
            while live.running || stillSpeaking() {
                if acted == nil, live.meter.actions > 0 { acted = CACurrentMediaTime() }
                if let next = later.first, let start = next.acted == true ? acted : began, CACurrentMediaTime() - start > next.after {
                    later.removeFirst()
                    log("later", next.say ?? "stop")
                    if let words = next.say {
                        desktop.goal = words
                        if !desktop.submit() { log("abort", "correction not accepted") }
                    } else { live.stop() }
                }
                if interrupted.withLock({ $0 }) {
                    live.stop()
                    return log("abort", "the user is using the Mac")
                }
                if case .confirming(let question, let id, _) = live.phase {
                    log("asked", question)
                    try? await pause(0.6)
                    desktop.decide(task.allow ?? false, id: id)
                }
                if CACurrentMediaTime() - began > (task.limit ?? 60) {
                    log("limit", "")
                    live.stop()
                }
                try? await pause(0.02)
            }
            let meter = live.meter
            let result: [String: Any] = [
                "name": task.name, "phase": "\(live.phase)", "message": live.message, "seconds": CACurrentMediaTime() - began,
                "requests": meter.requests, "actions": meter.actions, "input": meter.input, "cached": meter.cached,
                "output": meter.output, "first": meter.firstAction ?? -1, "heard": live.request,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                log("result", String(decoding: data, as: UTF8.self))
            }
            if desktop.voice.isOpen { desktop.voice.toggle() }
            ended = CACurrentMediaTime()
            // Give a stopped pilot time to say its last word, then start the next task fresh.
            try? await pause(plan.rest ?? 0.6)
            await live.startFresh()
        }
        log("end", "")
    }

    /// Whether this run leaves the screen alone.
    static var isQuiet: Bool { plan.map { $0.bench != nil || $0.paper != nil } ?? false }

    /// Times the start of each task on a picture of a Mac: what would be opened, when the first other step would run.
    private static func paper(_ picture: String, _ plan: Plan, _ studio: Studio) async {
        guard let desk = PaperDesk(picture: picture, log: { log("did", $0) }) else { return log("abort", "no picture") }
        if plan.room != nil { return await room(desk, plan, studio) }
        for task in plan.tasks {
            let live = LiveSession(studio: studio, world: desk, place: nil), voice = voice
            live.trace = log
            voice.heard = { live.hear($0) }
            desk.reset()
            live.prepare()
            try? await pause(1.5)
            log("task", task.name)
            if let speech = task.speech {
                lines = speech
                spoken.withLock { $0 = (0, .infinity) }
                voice.toggle()
            } else { live.submit(task.request) }
            let began = CACurrentMediaTime()
            if let aside = task.aside {
                try? await pause(0.5)
                live.hear(.began)
                live.hear(.paused(Words(aside.words)))
                try? await pause(4)
                log("aside", "taken back")
                live.hear(.nothing)
                if let next = aside.next { live.submit(next) }
            }
            while CACurrentMediaTime() - began < (task.limit ?? 20), task.aside != nil || desk.steps == 0 {
                if case .confirming = live.phase { break }
                if !live.running, live.phase != .idle, task.speech == nil || CACurrentMediaTime() > spoken.withLock({ $0.end }) + 2.5 { break }
                try? await pause(0.02)
            }
            let meter = live.meter
            log("result", "\(task.name): \(live.phase) \(live.message) requests=\(meter.requests) input=\(meter.input) cached=\(meter.cached) output=\(meter.output)")
            live.stop()
            voice.close()
            await live.startFresh()
            try? await pause(0.5)
        }
        log("end", "")
    }

    /// Everything that is said in a room, one after the other. Nobody has called Volaire up, and nobody says its name.
    private static func room(_ desk: PaperDesk, _ plan: Plan, _ studio: Studio) async {
        let live = LiveSession(studio: studio, world: desk, place: nil), voice = voice
        live.trace = log
        voice.heard = { log("heard", "\($0)"); live.hear($0, began: voice.began, isMeant: voice.isMeant) }
        voice.meant = { live.meant() }
        voice.expect = { live.expectWords() }
        voice.look = { live.look(at: $0, sound: $1, before: $2, isWhole: $3) }
        voice.judge = { log("asks", $0.text); return live.isAimed($0, sound: $1, before: $2) }
        live.hasCompany = { voice.hasCompany }
        live.changed = { on in
            log("works", "\(on)")
            if on { return voice.stay() }
            if live.phase != .finished, live.phase != .asking { voice.drop() }
            voice.workEnded(asking: live.phase == .asking, led: live.cameToSomething)
        }
        Doorkeeper.warm()
        lines = plan.tasks.first?.speech ?? []
        spoken.withLock { $0 = (0, .infinity) }
        if !voice.isOpen { voice.toggle() }
        voice.unattend()
        while CACurrentMediaTime() < spoken.withLock({ $0.end }) + (plan.rest ?? 8) {
            if case .confirming(let question, let id, _) = live.phase {
                log("asked", question)
                live.decide(false, id: id)
            }
            try? await pause(0.05)
        }
        live.stop()
        voice.toggle()
        log("end", "")
    }

    /// Times raw requests. Uses no mouse and no screen.
    private static func bench(_ folder: String, _ connection: any PlanConnecting, lanes: Int) async {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        var cases: [(String, [Data])] = []
        for file in files {
            let name = String(file.split(separator: ".")[0])
            guard let data = FileManager.default.contents(atPath: folder + "/" + file) else { continue }
            if cases.last?.0 == name { cases[cases.count - 1].1.append(data) } else { cases.append((name, [data])) }
        }
        @Sendable @MainActor func run(_ name: String, _ bodies: [Data]) async {
            do {
                for (turn, result) in try await connection.live(after: nil).raw(bodies).enumerated() {
                    var row: [String: Any] = result
                    row["case"] = name
                    row["turn"] = turn
                    if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) { log("bench", String(decoding: data, as: UTF8.self)) }
                }
            } catch { log("bench", "{\"case\":\"\(name)\",\"error\":\"\(error.localizedDescription)\"}") }
        }
        await withTaskGroup(of: Void.self) { group in
            for lane in 0..<max(lanes, 1) {
                let mine = cases.enumerated().filter { $0.offset % max(lanes, 1) == lane }.map(\.element)
                group.addTask { for (name, bodies) in mine { await run(name, bodies) } }
            }
        }
        log("end", "")
    }

    private static func pause(_ seconds: Double) async throws { try await _Concurrency.Task.sleep(for: .seconds(seconds)) }

    /// Waits up to four minutes for the user to leave the Mac alone.
    private static func userIsAway(_ seconds: Double) async -> Bool {
        for _ in 0..<240 {
            if sinceTouch() > seconds { return true }
            try? await pause(1)
        }
        return false
    }

    private static func sinceTouch() -> Double {
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .keyDown, .scrollWheel]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }
}
#endif
