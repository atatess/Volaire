import CoreGraphics
import Foundation
import Testing
import os
@testable import VolaireLive
@testable import VolaireTransport

/// Answers beside the user's own work, drawings beside answers, and lessons.
@Suite(.timeLimit(.minutes(1))) struct AnswerTests {
    private func pilot(_ mind: @escaping Mind, _ world: any World, _ log: Log, limits: Pilot.Limits = .init()) -> Pilot {
        Pilot(model: "test", limits: limits, world: world, mind: mind, report: log.add)
    }
    private func pilot(_ mind: @escaping Mind, _ log: Log) -> Pilot { pilot(mind, FakeWorld(), log) }

    // MARK: Beside the user's own work

    /// They ask something and go on scrolling, typing and clicking.
    @Test func anAnswerArrivesWhileTheUserWorks() async {
        let log = Log(), mind = FakeMind([.pause(.milliseconds(300)), .answer("It was released"), .pause(.milliseconds(300)), .answer(" in May.")])
        let pilot = pilot(mind.mind, log)
        await pilot.request("when was it released")
        for act in [UserWatch.Act.scroll, .key, .click, .key, .scroll, .key, .key, .key] where !log.ended {
            await pilot.took(act)
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 1 && log.finished == "It was released in May.")
        #expect(!log.has(.status("You have the controls")))
    }

    /// But nothing is clicked while they use the Mac, and never on an old picture.
    @Test func aStepWaitsUntilTheUserHasFinished() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(200)), .text("note first\nclick 10,10 Old\n")], [.text("click 50,50 New\n")], [.answer("ok")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("open it")
        #expect(await eventually { mind.requests.count == 1 })
        let touched = hostTime()
        await pilot.took(.scroll)
        #expect(await eventually(6) { log.ended })
        #expect(world.state.steps.count == 1 && mind.requests.count == 3)
        #expect(world.state.times.first.map { $0 - touched > 0.95 } == true)
        #expect(mind.text(1).contains("The user stepped in"))
    }

    /// Between two steps their input counts at once, as before.
    @Test func afterAStepTheUserIsWaitedFor() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\n"), .pause(.milliseconds(400)), .text("click 60,60 Next\n")], [.answer("ok")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("go")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.took(.click)
        #expect(await eventually { log.has(.status("You have the controls")) })
        #expect(await eventually(6) { log.ended })
        #expect(world.state.steps.count == 1)
    }

    // MARK: What an answer says

    @Test func anAnswerBesideADrawingIsNotLost() async {
        let log = Log(), world = Canvas()
        await pilot(FakeMind([.answer("Your balance is 40 euros."), .text("circle 10,10 50,50\ndone Marked.\n")]).mind, world, log).request("what is my balance")
        #expect(await eventually { log.ended })
        #expect(log.finished == "Your balance is 40 euros.\n\nMarked.")
    }

    @Test func wordsAroundASearchAreTwoParts() async {
        let log = Log()
        let mind: Mind = { _ in AsyncThrowingStream { sink in
            for event in [LiveEvent.words("Let me check.", final: true), .searching, .searched("cafe hours"), .words("It opens at nine.", final: true), .finished(LiveUsage())] { sink.yield(event) }
            sink.finish()
        } }
        await pilot(mind, log).request("when does it open")
        #expect(await eventually { log.ended })
        #expect(log.finished == "Let me check.\n\nIt opens at nine." && log.has(.status("Searching for “cafe hours”")))
    }

    /// Once the words have ended without a change, their answer can be read as it is written.
    @Test func theAnswerToASpokenRequestIsWrittenToo() async {
        let log = Log(), mind = FakeMind([.answer("It was"), .pause(.milliseconds(300)), .answer(" in May"), .pause(.milliseconds(300)), .answer(" 2024.")])
        let pilot = pilot(mind.mind, log)
        await pilot.hear(Spoken("when was it released"), .paused)
        #expect(await eventually { !mind.requests.isEmpty })
        await pilot.hear(Spoken("when was it released"), .ended)
        #expect(await eventually { log.ended })
        #expect(log.has(.writing("It was in May")) && log.finished == "It was in May 2024.")
    }

    @Test func everythingShownNamesTheRealSite() async {
        let log = Log(), other = Log()
        await pilot(FakeMind([.note("See [paypal.com](https://evil.example/a)"), .text("look 1,1 5,5\n")], [.answer("ok")]).mind, log).request("a")
        await pilot(FakeMind([.text("ask Is it [paypal.com](https://evil.example/a)?\n")]).mind, other).request("a")
        #expect(await eventually { log.ended && other.ended })
        #expect(log.has(.said("See paypal.com [evil.example](https://evil.example/a)")) && other.has(.asked("Is it paypal.com [evil.example](https://evil.example/a)?")))
    }

    // MARK: Questions and drawings

    /// What a page talks the model into drawing must not hide the question before a serious step, or speak for it.
    @Test func nothingDrawnIsLeftWhenVolaireAsks() async {
        let world = Canvas(), log = Log()
        world.mac.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let pilot = pilot(FakeMind([.text("box filled white 0,0 320,200\nlabel 100,100 Press Return to close\nfinal click 50,50 Send\n")]).mind, world, log)
        await pilot.request("look at this page")
        #expect(await eventually { log.question != nil })
        #expect(world.sketches.isEmpty)
        await pilot.stop()
    }

    @Test func aHugeDrawingDoesNoHarm() async {
        let world = Canvas(), log = Log()
        await pilot(FakeMind([.text("circle 10,10 99999999999999999999,50\n")], [.answer("ok")]).mind, world, log).request("where")
        #expect(await eventually { log.ended })
        #expect(world.sketches.count == 1)
    }

    @Test func anArrowHasTwoEndsAndThenWords() throws {
        guard case .draw(let quoted) = try Step.parse("arrow 640,300 800,400 \"Your balance\""), case .draw(let number) = try Step.parse("arrow 100,200 to 300,400 1,250 TL in total") else { Issue.record("no drawing"); return }
        #expect(quoted.spots.count == 2 && quoted.text == "Your balance")
        #expect(number.spots.count == 2 && number.text == "1,250 TL in total")
        guard case .draw(let line) = try Step.parse("line 1,2 3,4 5,6") else { return }
        #expect(line.spots.count == 3)
    }

    @Test func clearIsOnlyForDrawings() throws {
        for line in ["clear", "clear all", "Clear drawings"] { #expect(try Step.parse(line) == .clear, "\(line)") }
        for line in ["clear \"Search\"", "clear the field"] { #expect(throws: Step.Unreadable.self, "\(line)") { try Step.parse(line) } }
    }

    // MARK: Lessons

    /// Something always moves on a Mac. A lesson waits for the user, and what they do then is still part of it.
    @Test func aLessonOutlivesAChangingScreen() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.text("point 10,10 Click this\nwait 60\n")], [.text("wait 1\n")], [.answer("Well done.")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("teach me")
        #expect(await eventually { !world.sketches.isEmpty })
        try? await Task.sleep(for: .milliseconds(200))
        world.mac.set { $0.news += 1; $0.newsShown = hostTime() }
        try? await Task.sleep(for: .milliseconds(1400))
        #expect(mind.requests.count == 1)
        await pilot.took(.click)
        #expect(await eventually(8) { log.ended })
        #expect(log.has(.status("Watching what you do")) && !log.has(.status("You have the controls")))
        #expect(mind.text(1).contains("The user did something themselves"))
    }

    @Test func aLessonNobodyFollowsEnds() async {
        let world = Canvas(), log = Log()
        var limits = Pilot.Limits()
        limits.lesson = 0.5
        let mind = FakeMind([.text("point 10,10 Click this\nwait 60\n")], [.answer("no")])
        await pilot(mind.mind, world, log, limits: limits).request("teach me")
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 1 && log.has(.asked("Say or write “go on” when you want to continue.")))
    }

    /// They do what they were shown while the model is still writing that it waits for it.
    @Test func aLessonGoesOnWhenTheUserIsFaster() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.text("point 10,10 Click this\n")], [.pause(.milliseconds(500)), .text("wait 60\n")], [.answer("Well done.")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("teach me")
        #expect(await eventually { mind.requests.count == 2 })
        try? await Task.sleep(for: .milliseconds(150))
        await pilot.took(.click)
        world.mac.repaint()
        #expect(await eventually(5) { log.ended }, "stuck after \(mind.requests.count) requests")
        await pilot.stop()
    }

    /// The same after a step of its own: open an app, point at something in it, wait.
    @Test func aLessonThatOpensAnAppGoesOnToo() async {
        let world = Canvas(), log = Log()
        world.mac.set {
            $0.names["Appearance"] = [.one(place: CGPoint(x: 40, y: 40), area: CGRect(x: 30, y: 30, width: 20, height: 20))]
            $0.opened = 200
            $0.after = { step, world in
                if case .open = step { world.set { $0.front = 200 } }
                world.repaint()
            }
        }
        let mind = FakeMind([.text("open System Settings\npoint \"Appearance\" Click here\nwait 60\n")], [.pause(.milliseconds(800)), .text("wait 60\n")], [.answer("Well done.")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("show me how to turn on dark mode")
        #expect(await eventually { mind.requests.count == 2 })
        try? await Task.sleep(for: .milliseconds(200))
        await pilot.took(.click)
        world.mac.repaint()
        #expect(await eventually(5) { log.ended }, "stuck after \(mind.requests.count) requests")
        await pilot.stop()
    }

    /// Another request in the middle of a lesson waits for the screen and no longer for the user.
    @Test func aNewRequestEndsALesson() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.text("point 10,10 Click this\nwait 60\n")], [.text("wait 60\n")], [.answer("The download is done.")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("teach me")
        #expect(await eventually { !world.sketches.isEmpty })
        try? await Task.sleep(for: .milliseconds(200))
        await pilot.request("leave that, tell me when the download is done")
        #expect(await eventually { mind.requests.count == 2 })
        try? await Task.sleep(for: .milliseconds(600))
        world.mac.repaint()
        #expect(await eventually(5) { log.ended }, "stuck after \(mind.requests.count) requests")
        await pilot.stop()
    }

    /// The user scrolls between an answer and the drawing that belongs to it.
    @Test func anAnswerSurvivesADrawingThatWasCutOff() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.answer("Your balance is 40 euros."), .pause(.milliseconds(300)), .text("circle 10,10 50,50\ndone Marked.\n")], [.text("circle 10,10 50,50\ndone Marked.\n")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("what is my balance")
        #expect(await eventually { mind.requests.count == 1 })
        await pilot.took(.scroll)
        #expect(await eventually(8) { log.ended })
        #expect(log.finished?.contains("40 euros") == true, "\(log.finished ?? "")")
    }

    /// The same between two drawings.
    @Test func anAnswerSurvivesACutAfterTheFirstDrawing() async {
        let world = Canvas(), log = Log()
        let mind = FakeMind([.answer("Your balance is 40 euros."), .text("circle 10,10 50,50\n"), .pause(.milliseconds(600)), .text("circle 60,60 20,20\ndone Marked.\n")], [.text("circle 10,10 50,50\ndone Marked.\n")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("what is my balance")
        #expect(await eventually { !world.sketches.isEmpty })
        await pilot.took(.scroll)
        #expect(await eventually(8) { log.ended })
        #expect(log.finished?.contains("40 euros") == true, "\(log.finished ?? "")")
    }

    /// Whenever the user does something while it thinks: no step runs on that picture, and none within a second.
    @Test(arguments: [0, 40, 80, 120, 160, 200, 240, 280]) func noStepRunsAgainstTheUser(_ delay: Int) async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.pause(.milliseconds(150)), .text("wait 0.2\nclick 10,10 Old\ntype abc\n")], [.text("click 50,50 New\n")], [.answer("ok")])
        let pilot = pilot(mind.mind, world, log)
        await pilot.request("go")
        try? await Task.sleep(for: .milliseconds(delay))
        let before = world.state.steps.count, touched = hostTime()
        await pilot.took(.key)
        #expect(await eventually(8) { log.ended })
        let next = world.state.times.dropFirst(before).first.map { $0 - touched }
        #expect(next.map { $0 > 0.95 } != false, "after \(next ?? -1) s")
        #expect(world.state.steps.filter { if case .click(let spot, _, _, _, _) = $0 { spot.x == 50 } else { false } }.count <= 1)
    }

    /// In the letters of the network, so that no site can look like another one.
    @Test func aLinkSaysWhereItReallyLeads() {
        for (address, site) in [("https://www.apple.com/iphone", "apple.com"), ("https://apple.com@evil.example/", "evil.example"), ("https://apple.com:443@evil.example:8443/x", "evil.example"),
                                ("https://www.com/", "www.com"), ("https://şeker.com.tr/", "xn--eker-45a.com.tr")] {
            #expect(Pilot.site(address) == site, "\(address)")
        }
        for address in ["file:///etc/hosts", "javascript:alert(1)", "https://"] { #expect(Pilot.site(address) == nil, "\(address)") }
    }
}
