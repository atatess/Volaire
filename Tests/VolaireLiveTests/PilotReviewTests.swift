import CoreGraphics
import Foundation
import Testing
import os
@testable import VolaireLive
@testable import VolaireTransport

/// Found by reviewers in 0.10. Each test states what the product promises.
@Suite(.timeLimit(.minutes(1))) struct PilotReviewTests {
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log, limits: Pilot.Limits = .init()) -> Pilot {
        Pilot(model: "test", limits: limits, world: world, mind: mind.mind, report: log.add)
    }

    @Test func aWithdrawnLastLineIsNotToldAsRun() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        // The last line of a reply has no line break.
        let mind = FakeMind([.text("click 100,50 Send")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send it")
        #expect(await eventually { log.question != nil })
        await pilot.request("wait, keep it as a draft")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(!mind.text(1).contains("All lines ran"))
    }

    @Test func linesAfterAQuestionAreNotToldAsRun() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("ask Which one?\nclick 10,10 Open\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { log.ended })
        #expect(await eventually { await !pilot.working })
        await pilot.request("the blue one")
        #expect(await eventually { mind.requests.count == 2 })
        #expect(world.state.steps.isEmpty)
        #expect(!mind.text(1).contains("All lines ran"))
    }

    @Test func usingTheMacWhileAskedDropsWhatFollows() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let mind = FakeMind([.text("click 100,50 Send\nclick 20,150 Next message\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send it, then open the next one")
        #expect(await eventually { log.question != nil })
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        // The user scrolls the list to check something, far from the Send button. The list looks different now.
        await pilot.took(.scroll)
        world.repaint([(CGRect(x: 0, y: 120, width: 60, height: 60), 0xFFFF_FFFF)])
        world.set { $0.after = { step, world in world.set { $0.target = Target(app: "Mail", role: "AXCell", names: ["Another message"]) }; world.repaint() } }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    @Test func oldPlacesEndWithOpeningSomething() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.opened = 100 }
        let mind = FakeMind([.text("open Notes\npress cmd+n\nclick 10,10 Old place\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(!world.state.steps.contains { if case .click = $0 { true } else { false } })
    }

    @Test func oldPlacesEndAlsoAfterTyping() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.opened = 100 }
        let mind = FakeMind([.text("open Notes\ntype x\nclick 10,10 Old place\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(!world.state.steps.contains { if case .click = $0 { true } else { false } })
    }

    @Test(arguments: [16, 33, 50]) func repeatedKeysInOneReplyAllRun(delay: Int) async {
        let world = FakeWorld(), log = Log()
        // A key takes 6 ms and its effect reaches the capture stream a frame or more later.
        world.set {
            $0.delay = .milliseconds(6)
            $0.after = { _, world in Task { try? await Task.sleep(for: .milliseconds(delay)); world.repaint() } }
        }
        let mind = FakeMind([.text("press down\npress down\npress down\npress down\npress return\n")], [.answer("ok")])
        await pilot(mind, world, log).request("choose the fourth")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 5)
    }

    @Test func theRequestSurvivesARebuild() async {
        let world = FakeWorld(), log = Log()
        var usage = LiveUsage()
        usage.input = 50_000
        let mind = FakeMind([.text("wait 1\n")], [.answer("ok")], usage: usage)
        await pilot(mind, world, log).request("tell me when the export is finished")
        #expect(await eventually { log.ended })
        #expect(mind.requests[1].history.isEmpty)
        #expect(mind.text(1).contains("export is finished"))
    }

    @Test func whatRanIsStillToldAfterAFailure() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 One\nclick 20,20 Two"), .pause(.milliseconds(250)), .fail(.interrupted)], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("click both")
        #expect(await eventually { log.ended })
        #expect(await eventually { await !pilot.working })
        await pilot.request("go on")
        #expect(await eventually { mind.requests.count == 2 })
        #expect(mind.text(1).contains("Cut short"))
    }

    @Test func whatDidNotRunIsStillToldAfterAStop() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 One\nwait 5\nclick 999,20 Two\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("click both")
        #expect(await eventually { world.state.steps.count == 1 })
        // Still in the wait, so the line behind it never had its turn.
        try? await Task.sleep(for: .milliseconds(120))
        await pilot.stop()
        #expect(await eventually { await !pilot.working })
        await pilot.request("go on")
        #expect(await eventually { mind.requests.count == 2 })
        #expect(mind.text(1).contains("Nothing after that ran"), "\(mind.text(1))")
        #expect(world.state.steps.count == 1)
    }

    @Test func repliesThatNeverRunAnythingEndInAQuestion() async throws {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Safari", role: "AXTextField", secure: true) }
        let sent = OSAllocatedUnfairLock(initialState: 0)
        let mind: Mind = { _ in
            let n = sent.withLock { $0 += 1; return $0 }
            return AsyncThrowingStream { sink in
                sink.yield(.call(id: "c\(n)")); sink.yield(.commands("type x\n")); sink.yield(.finished(LiveUsage())); sink.finish()
            }
        }
        let pilot = Pilot(model: "m", world: world, mind: mind, report: log.add)
        await pilot.request("go")
        #expect(await eventually(12) { log.ended })
        #expect(sent.withLock { $0 } == 10)
        #expect(log.events.contains { if case .asked(let text) = $0 { text.contains("only the user may fill in this field") } else { false } })
    }

    @Test func aStepTheModelMarksAsFinalAsksFirst() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("final click 100,50 Continue\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("book it")
        #expect(await eventually { log.question != nil })
        #expect(world.state.steps.isEmpty)
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    /// "Click, then wait" over and over used to wait twice as long every round.
    @Test func waitingAfterAnActionDoesNotGrow() async {
        let world = FakeWorld(), log = Log()
        let turn: (Int) -> [FakeMind.Part] = { [.text("click \($0 * 20),50 Disc\nwait 1\n")] }
        let mind = FakeMind(turn(1), turn(2), turn(3), turn(4), turn(5), turn(6), [.answer("ok")])
        let start = hostTime()
        await pilot(mind, world, log).request("play")
        #expect(await eventually(10) { log.ended })
        #expect(world.state.steps.count == 6)
        #expect(hostTime() - start < 6 * 1.1)
    }

    @Test func aStillScreenAfterAnActionIsWaitedForInFull() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.after = nil }
        let mind = FakeMind([.text("click 100,50 Export\nwait 1\n")], [.answer("ok")])
        let start = hostTime()
        await pilot(mind, world, log).request("export")
        #expect(await eventually { log.ended })
        #expect(hostTime() - start > 0.9)
        #expect(mind.text(1).contains("nothing changed"))
    }

    /// Finder needs a moment to open the name field after New Folder.
    @Test func typingWaitsForTheFieldAShortcutOpens() async {
        let world = FakeWorld(), log = Log()
        let list = Target(app: "Finder", bundle: "com.apple.finder", role: "AXOutline", names: ["list view"])
        world.set {
            $0.focus = list
            $0.after = { step, world in
                world.repaint()
                guard case .press = step else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    world.set { $0.focus = Target(app: "Finder", bundle: "com.apple.finder", role: "AXTextField") }
                }
            }
        }
        let mind = FakeMind([.text("press cmd+shift+n\ntype Receipts\n")], [.answer("ok")])
        await pilot(mind, world, log).request("make a folder")
        #expect(await eventually { log.ended })
        let times = world.state.times
        #expect(times.count == 2 && times[1] - times[0] > 0.24)
    }

    /// The model asks to wait because of the picture it saw. If that is already outdated, waiting is pointless.
    @Test func aWaitEndsAtOnceIfTheScreenAlreadyChanged() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(400)), .text("wait 5\n")], [.answer("ok")])
        await pilot(mind, world, log).request("tell me when it is there")
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        world.repaint()
        let start = hostTime()
        #expect(await eventually { log.ended })
        #expect(hostTime() - start < 1)
    }

    /// The first change after a click is often not the one that counts. A look that came too early is not repeated.
    @Test func aLookThatCameTooEarlyMakesTheNextWaitLonger() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.after = { _, world in
                world.repaint()
                Task { try? await Task.sleep(for: .milliseconds(1200)); world.repaint() }
            }
        }
        let mind = FakeMind([.text("click 20,50 Disc\nwait 3\n")], [.text("wait 3\n")], [.text("click 60,50 Disc\nwait 3\n")], [.answer("ok")])
        await pilot(mind, world, log).request("play")
        #expect(await eventually(8) { log.ended })
        #expect(mind.requests.count == 4)
        let gap = hostTime() - (world.state.times.last ?? 0)
        #expect(gap > 1.15 && gap < 2)
    }

    @Test func aNewPageIsLookedAtOnceItHasATitle() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.opened = 100
            $0.title = "New Tab"
            $0.after = { _, world in
                world.repaint()
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    world.set { $0.title = "Flights" }
                    world.repaint()
                }
            }
        }
        let mind = FakeMind([.text("open https://example.com\n")], [.answer("ok")])
        let start = hostTime()
        await pilot(mind, world, log).request("open flights")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains("Front: Fixture — Flights"))
        #expect(hostTime() - start < 2)
    }
}
