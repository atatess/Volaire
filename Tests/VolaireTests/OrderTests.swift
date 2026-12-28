import Foundation
import Testing
import VolaireTransport
import os
@testable import Volaire
@testable import VolaireLive
@testable import VolaireVoice

@MainActor @Suite(.timeLimit(.minutes(1))) struct OrderTests {
    private func session(_ replies: [String], world: StillWorld = StillWorld()) async throws -> (live: LiveSession, asked: Asked) {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), asked = Asked(replies)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        return (LiveSession(studio: studio, world: world, mind: asked.mind, reading: 0), asked)
    }

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition(), "waited in line \(line)")
    }

    /// Replies in order, and what each request said.
    private final class Asked: Sendable {
        private let state: OSAllocatedUnfairLock<(left: [String], words: [String])>
        init(_ replies: [String]) { state = OSAllocatedUnfairLock(initialState: (replies, [])) }
        var words: [String] { state.withLock { $0.words } }
        var mind: Mind {
            { [state] request in
                let said = request.fresh.compactMap { item in
                    if case .user(let parts) = item, case .text(let text)? = parts.first, !text.hasPrefix("The Mac now") { text } else { nil }
                }
                let reply = state.withLock { state in
                    state.words.append(said.joined(separator: "\n"))
                    return state.left.isEmpty ? "done checked" : state.left.removeFirst()
                }
                return AsyncThrowingStream { sink in
                    sink.yield(.call(id: UUID().uuidString))
                    sink.yield(.commands(reply + "\n"))
                    sink.yield(.finished(LiveUsage()))
                    sink.finish()
                }
            }
        }
    }


    /// the status after words that were nothing.
    @Test func theStatusAfterWordsThatWereNothing() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 20", "wait 20", "wait 20"], world: world)
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.paused(Words("And then she left him")))
        live.hear(.words("And then she left him for"))
        try await Task.sleep(for: .milliseconds(300))
        live.hear(.nothing)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(live.status != "Listening…")
        live.stop()
    }

    /// orders that go the long way (`send`) and the short way (`order`).
    @Test func ordersKeepTheirOrder() async throws {
        let world = StillWorld(), (live, _) = try await session(["click 10,10 Open\nwait 20", "wait 20"], world: world)
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        live.trace = { kind, text in if ["sound", "heard", "holds", "user", "stop", "unheard"].contains(kind) { seen.withLock { $0.append("\(kind) \(text)") } } }
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        // The panel is in front, so the app underneath gets the keyboard first.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(300)) }
        live.hear(.began)
        live.hear(.paused(Words("Take the second")))
        live.hear(.ended(Words("Take the second")))
        live.hear(.began)
        live.hear(.words("No wait"))
        try await until { seen.withLock { all in all.contains { $0.contains("ended") } && all.last?.contains("holds") == true } }
        let all = seen.withLock { $0 }
        let ended = all.firstIndex { $0.contains("ended") } ?? -1, holds = all.lastIndex { $0.contains("holds") } ?? -1
        #expect(ended >= 0 && holds > ended)
        live.stop()
    }

    /// a stop is never overtaken, over many rounds.
    @Test func nothingFollowsAStop() async throws {
        let world = StillWorld(), (live, _) = try await session(Array(repeating: "click 10,10 Open\nwait 5\nclick 20,20 Open", count: 80), world: world)
        for round in 0..<40 {
            live.submit("go \(round)")
            live.hear(.began)
            live.hear(.paused(Words("and more")))
            if round % 2 == 0 { try await Task.sleep(for: .milliseconds(15)) }
            live.stop()
            #expect(live.phase == .stopped)
        }
        try await Task.sleep(for: .milliseconds(300))
        let count = world.steps.count
        try await Task.sleep(for: .milliseconds(700))
        #expect(world.steps.count == count && !live.running)
    }

    /// a no about the first words, a yes at the end. Each word arrives once and the work starts once.
    @Test(arguments: [false, true]) func anUnsureStartIsHeardInFull(noAtThePause: Bool) async throws {
        let voice = Voice(defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!, othersSound: { OtherSound() }, reader: { nil })
        var heard: [String] = [], meant = 0, asked: [String] = []
        voice.heard = { heard.append("\($0)") }
        voice.meant = { meant += 1 }
        voice.judge = { words, _, _ in
            asked.append(words.text)
            let isEnd = words.text.hasSuffix("open that")
            return Task { try? await Task.sleep(for: .milliseconds(20)); return isEnd }
        }
        voice.rest(after: 60)
        voice.hear(.began)
        voice.hear(.words("or I am not sure"))
        try await Task.sleep(for: .milliseconds(80))
        if noAtThePause { voice.hear(.paused(Words("or I am not sure"))); try await Task.sleep(for: .milliseconds(80)) }
        voice.hear(.words("or I am not sure what they are called open that"))
        voice.hear(.paused(Words("or I am not sure what they are called open that")))
        voice.hear(.ended(Words("or I am not sure what they are called open that")))
        try await until { heard.contains { $0.hasPrefix("ended") } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(heard.filter { $0.hasPrefix("ended") }.count == 1)
    }
}
