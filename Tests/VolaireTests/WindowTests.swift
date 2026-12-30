import AppKit
import CoreVideo
import SwiftUI
import Testing
import VolaireTransport
import VolaireVoice
@testable import Volaire
@testable import VolaireLive

/// What opens, closes and opens again. AppKit only remembers these windows, so nothing shows up on the screen of whoever runs the tests.
@Suite(.serialized) @MainActor struct WindowTests {
    private static var shown = Set<ObjectIdentifier>()
    private static let isUnseen: Void = {
        func replace(_ name: String, _ make: (IMP) -> Any) {
            guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { return }
            method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))))
        }
        replace("orderFrontRegardless") { _ in
            let block: @convention(block) (NSWindow) -> Void = { window in MainActor.assumeIsolated { _ = shown.insert(ObjectIdentifier(window)) } }
            return block
        }
        replace("orderOut:") { old in
            let old = unsafeBitCast(old, to: (@convention(c) (NSWindow, Selector, Any?) -> Void).self)
            let block: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
                MainActor.assumeIsolated { _ = shown.remove(ObjectIdentifier(window)) }
                old(window, NSSelectorFromString("orderOut:"), sender)
            }
            return block
        }
        replace("isVisible") { old in
            let old = unsafeBitCast(old, to: (@convention(c) (NSWindow, Selector) -> Bool).self)
            let block: @convention(block) (NSWindow) -> Bool = { window in MainActor.assumeIsolated { shown.contains(ObjectIdentifier(window)) } || old(window, NSSelectorFromString("isVisible")) }
            return block
        }
    }()

    init() { Self.isUnseen }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func window(of bubble: Bubble) -> NSWindow? {
        Mirror(reflecting: bubble).children.first { $0.label == "panel" }.flatMap { Mirror(reflecting: $0.value).children.first?.value as? NSWindow }
    }
    private var middle: CGPoint { let all = CGDisplayBounds(CGMainDisplayID()); return CGPoint(x: all.midX, y: all.midY) }
    private let place = CGRect(x: 300, y: 300, width: 300, height: 100)

    /// A follow-up often comes while the bubble before it fades.
    @Test(arguments: [0, 0.03, 0.1, 0.25]) func aBubbleRightAfterAnotherIsVisible(_ gap: Double) async throws {
        let bubble = Bubble()
        bubble.open(.init(text: "First answer", kind: .answer), at: place, above: false)
        await pause(0.4)
        bubble.dismiss()
        #expect(!bubble.isOpen)
        if gap > 0 { await pause(gap) }
        bubble.open(.init(text: "Send it?", kind: .confirm(1)), at: place, above: false)
        await pause(0.6)
        #expect(bubble.isOpen && window(of: bubble)?.alphaValue == 1)
        bubble.dismiss()
    }

    /// Neither may listen to the user twice. It closes every window of this process, so it must not run beside the other tests here.
    @Test func theOldCopyStopsListening() {
        let system = FakeKeys(), keys = HotKeys(system: system), voice = Voice(defaults: Slate(), othersSound: { OtherSound() }, reader: { nil }) { throw VoiceIssue.microphone }
        let desktop = Desktop(studio: Studio(connection: FictionalPlan()), keys: keys, voice: voice)
        keys.register()
        voice.hear(.began)
        #expect(!voice.isSilent)
        desktop.letGo()
        #expect(voice.isSilent && voice.state == .off && !keys.ready(.summon) && !keys.ready(.stop))
    }

    @Test func whatIsAskedIsOverEverythingDrawn() async {
        let bubble = Bubble()
        bubble.open(.init(text: "Send it?", kind: .confirm(1)), at: place, above: false)
        #expect(window(of: bubble).map { $0.level.rawValue > Stage.level.rawValue } == true)
        bubble.dismiss()
    }

    /// White words over a dark app and black ones over a light one, whatever the Mac itself is set to.
    @Test func wordsCanBeReadOverDarkAndLightApps() {
        let bubble = Bubble()
        for (brightness, look) in [(0.1, NSAppearance.Name.darkAqua), (0.95, .aqua)] {
            bubble.open(.init(text: "Done.", kind: .answer), at: place, above: false, over: brightness)
            #expect(window(of: bubble)?.appearance?.name == look)
            bubble.dismiss()
        }
        bubble.open(.init(text: "Done.", kind: .answer), at: place, above: false, over: 0.5)
        #expect(window(of: bubble)?.appearance == nil)
        bubble.dismiss()
        #expect(Bubble.look(over: nil) == nil)
    }

    /// Clicks of Volaire's own go through a bubble, also through one that opens at that very moment.
    @Test func aNewBubbleLetsTheSameClickThrough() {
        let bubble = Bubble()
        bubble.letThrough(true)
        bubble.open(.init(text: "Looking", kind: .passing), at: place, above: false)
        #expect(window(of: bubble)?.ignoresMouseEvents == true)
        bubble.letThrough(false)
        #expect(window(of: bubble)?.ignoresMouseEvents == false)
        bubble.dismiss()
    }

    /// Nobody can tell whether somebody has seen it, until they do something.
    @Test func aResultWaitsForSomebodyToBeThere() async {
        for isThere in [true, false] {
            let bubble = Bubble()
            bubble.isWatched = { isThere }
            bubble.open(.init(text: "Done.", kind: .answer), at: place, above: false)
            #expect(bubble.isOpen)
            func isClosing() -> Bool { (Mirror(reflecting: bubble).children.first { $0.label == "closing" }?.value as? Task<Void, Never>)?.isCancelled == false }
            #expect(!isClosing())
            bubble.sawUser()
            #expect(bubble.isOpen && isClosing())
            bubble.dismiss()
        }
    }

    /// "clear", and right after it "point": the order in which a lesson goes on.
    @Test func drawingsCanBeClearedAgainAndAgain() async {
        let stage = Stage()
        stage.draw(Sketch(.point, points: [middle], text: "Click here"))
        stage.clear()
        stage.draw(Sketch(.point, points: [CGPoint(x: middle.x + 200, y: middle.y)], text: "Now here"))
        #expect(stage.count == 1)
        stage.clear()
        #expect(stage.count == 0 && stage.taken.isEmpty)
        stage.reset()
    }

    @Test func thePointerLeavesWithWhatItPointedAt() async {
        let stage = Stage()
        stage.draw(Sketch(.point, points: [middle], text: "Click here"))
        await pause(0.2)
        // The work is over, but the user still has to see it.
        stage.rest()
        #expect(stage.spot != nil)
        stage.clear()
        #expect(stage.spot == nil)
        stage.reset()
    }

    private func session(_ mind: @escaping Mind, world: StillWorld = StillWorld()) async throws -> LiveSession {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        return LiveSession(studio: studio, world: world, mind: mind, reading: 0)
    }
    /// Writes an answer in pieces, with a break after each.
    private func words(_ all: [String], pause: Int = 40) -> Mind {
        { _ in AsyncThrowingStream { sink in Task {
            for (index, word) in all.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
                sink.yield(.words(word, final: true))
            }
            sink.yield(.finished(LiveUsage())); sink.finish()
        } } }
    }
    private func finish(_ live: LiveSession) async {
        for _ in 0..<6000 where live.running || live.phase == .idle { await pause(0.002) }
        await pause(0.4)
    }

    /// Words appear as they are written, although every one of them could start the search for a place again.
    @Test func aLongAnswerIsSeenFromItsFirstWords() async throws {
        let live = try await session { _ in AsyncThrowingStream { sink in
            Task {
                for index in 0..<40 { sink.yield(.words("word\(index) ", final: true)); try? await Task.sleep(for: .milliseconds(30)) }
                sink.yield(.finished(LiveUsage())); sink.finish()
            }
        } }
        let presence = Presence(live: live, stage: Stage(), place: PanelPlace())
        live.submit("tell me")
        var first: Date?, seen: Date?
        for _ in 0..<6000 where seen == nil {
            if first == nil, !live.message.isEmpty { first = Date() }
            if presence.bubble.speech != nil { seen = Date() }
            await pause(0.002)
        }
        #expect(seen.map { $0.timeIntervalSince(first ?? $0) < 0.6 } == true)
        // An answer keeps the microphone on for the next question.
        for _ in 0..<6000 where live.running { await pause(0.002) }
        #expect(live.phase == .finished && live.meter.actions == 0 && live.cameToSomething)
        presence.leave()
    }

    /// Somebody talks to somebody else, and the user presses stop before it is clear that this was not for Volaire.
    @Test(arguments: [false, true]) func overheardWordsThatWereStoppedAreNotKept(_ running: Bool) async throws {
        let live = try await session { _ in AsyncThrowingStream { sink in
            let work = Task { try? await Task.sleep(for: .seconds(5)); sink.finish() }
            sink.onTermination = { _ in work.cancel() }
        } }
        let name = "words-\(UUID().uuidString)", folder = URL.temporaryDirectory.appending(path: name)
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let diary = Diary(folder: folder, defaults: Slate(), version: "1")
        live.diary = diary
        if running { live.submit("open the calendar"); await pause(0.1) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her about the surgery")))
        await pause(0.05)
        live.stop()
        live.hear(.nothing)
        diary.settle()
        let text = (try? String(contentsOf: diary.file, encoding: .utf8)) ?? ""
        #expect(!text.contains("surgery") && text.contains("open the calendar") == running)
    }

    // MARK: Where a bubble may be

    /// Whoever typed something types the next thing in the same place.
    @Test(arguments: ["It was released in June 2007.", "Which of the two do you mean?"]) func aTypedRequestLeavesRoomForTheField(_ text: String) async throws {
        let live = try await session(words(text.split(separator: " ").map { $0 + " " }))
        let presence = Presence(live: live, stage: Stage(), place: PanelPlace())
        let screen = CGDisplayBounds(CGMainDisplayID())
        let panel = QuickPanel(content: Color.clear)
        presence.pill = { CGRect(x: screen.midX - 60, y: 3, width: 120, height: 24) }
        presence.field = { panel.field(at: $0) }
        presence.isTyped = true
        live.submit("tell me")
        await finish(live)
        let field = try #require(panel.field(at: CGPoint(x: screen.midX, y: 20))), frame = try #require(presence.bubble.frame)
        #expect(!frame.intersects(field))
        presence.leave()
    }

    @Test func aBubbleMakesWayForADrawing() async throws {
        let live = try await session(words(["Here it is ", "on the left."], pause: 1200))
        let stage = Stage(), presence = Presence(live: live, stage: stage, place: PanelPlace())
        live.submit("where is it")
        for _ in 0..<3000 where !presence.bubble.isOpen { await pause(0.005) }
        let frame = try #require(presence.bubble.frame)
        stage.draw(Sketch(.circle, area: frame.insetBy(dx: -40, dy: -40), text: ""))
        await finish(live)
        let now = try #require(presence.bubble.frame)
        #expect(!stage.taken.contains { $0.intersects(now) })
        presence.leave()
        stage.reset()
    }

    /// Wherever the pointer is, also in a corner of the screen.
    @Test func thereIsAlwaysAPlaceBesideADrawing() {
        let bounds = CGRect(x: 0, y: 25, width: 1512, height: 900), size = CGSize(width: 260, height: 70)
        for x in stride(from: 0.0, through: 1512, by: 42) {
            for y in stride(from: 0.0, through: 945, by: 45) {
                let pointer = CGPoint(x: x, y: y), near = CGRect(origin: pointer, size: .zero).insetBy(dx: -28, dy: -28)
                let first = Presence.beside(pointer, size, in: bounds, avoiding: [near]), drawing = first.insetBy(dx: -40, dy: -40)
                let place = Presence.beside(pointer, size, in: bounds, avoiding: [near, drawing])
                #expect(!place.intersects(drawing) && !place.contains(pointer) && bounds.contains(place), "\(pointer)")
                #expect(Presence.gap(place, pointer) < 420, "\(pointer) \(place)")
            }
        }
    }

    @Test func aBubbleTheUserMovesIsKnownWhereItIs() throws {
        let known = PanelPlace(), bubble = Bubble()
        bubble.moved = { known.update(bubble: $0) }
        bubble.open(.init(text: "Send it?", kind: .confirm(1)), at: place, above: false)
        let window = try #require(window(of: bubble))
        window.setFrameOrigin(NSPoint(x: window.frame.minX + 600, y: window.frame.minY))
        let now = try #require(bubble.frame)
        #expect(known.covers(CGPoint(x: now.midX, y: now.midY)) && !known.covers(CGPoint(x: now.midX - 600, y: now.midY)))
        bubble.dismiss()
    }

    /// It opens over a page, and then a dark app comes to the front.
    @Test func wordsStayReadableWhenTheScreenChanges() async throws {
        let world = StillWorld()
        world.bright = 0.95
        let live = try await session(words(["Opening ", "Spotify now."], pause: 1200), world: world)
        let presence = Presence(live: live, stage: Stage(), place: PanelPlace())
        live.submit("open it")
        for _ in 0..<3000 where !presence.bubble.isOpen { await pause(0.005) }
        await pause(0.2)
        #expect(window(of: presence.bubble)?.appearance?.name == .aqua)
        world.bright = 0.05
        await finish(live)
        #expect(presence.bubble.speech?.kind == .answer && window(of: presence.bubble)?.appearance?.name == .darkAqua)
        presence.leave()
    }

    // MARK: Ends

    @Test func stopEndsAnOpenQuestion() async throws {
        let live = try await session(words(["Which one?"]))
        let presence = Presence(live: live, stage: Stage(), place: PanelPlace())
        live.submit("open it")
        for _ in 0..<6000 where live.phase != .asking { await pause(0.002) }
        await pause(0.4)
        #expect(presence.bubble.isOpen)
        live.stop()
        await pause(0.4)
        #expect(live.phase != .asking && !live.running && presence.bubble.speech?.kind != .question)
        presence.leave()
    }

    /// Somebody talks to somebody else after an answer. That is no reason to listen for longer.
    @Test func overheardWordsAfterAnAnswerLeadNowhere() async throws {
        let live = try await session(words(["June 2007."]))
        live.submit("when")
        await finish(live)
        #expect(live.cameToSomething)
        var led: Bool?
        live.changed = { on in if !on { led = live.cameToSomething } }
        live.hear(.began)
        live.hear(.words("so I told her"))
        live.hear(.nothing)
        #expect(led == false)
    }
}
