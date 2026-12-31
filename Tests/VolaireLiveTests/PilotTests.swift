import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive
@testable import VolaireTransport

struct PilotTests {
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log, limits: Pilot.Limits = .init()) -> Pilot {
        Pilot(model: "test", limits: limits, world: world, mind: mind.mind, report: log.add)
    }

    @Test func runsEachLineBeforeTheReplyEnds() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Op"), .text("en\nty"), .pause(.milliseconds(1400)), .text("pe hello\n")], [.text("done Opened")])
        let pilot = pilot(mind, world, log)
        let start = hostTime()
        await pilot.request("open it")
        #expect(await eventually { !world.state.steps.isEmpty })
        #expect(hostTime() - start < 1.2)
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.click(Spot(100, 50), button: .left, count: 1, target: "Open"), .type("hello")])
        #expect(world.state.points.first == [CGPoint(x: 200, y: 100)])
        #expect(log.has(.finished("Opened")))
        #expect(mind.words(0) == ["open it"])
        #expect(mind.text(0).contains("Front: Fixture — Window"))
        #expect(mind.pictures(0) == 1 && mind.pictures(1) == 1)
    }

    @Test func checksAResultClaimedRightAfterActing() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\ndone It is open")], [.text("click 20,20 Open\n")], [.text("done Now it is open")])
        await pilot(mind, world, log).request("open it")
        #expect(await eventually { log.ended })
        #expect(mind.text(1).contains(Prompt.check))
        #expect(log.has(.finished("Now it is open")))
        #expect(!log.has(.finished("It is open")))
    }

    @Test func openingAnAppNeedsNoSecondLook() async {
        let world = FakeWorld(), log = Log(), mind = FakeMind([.text("open Notes\ndone Notes is open")])
        await pilot(mind, world, log).request("open notes")
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 1)
        #expect(world.state.steps == [.open("Notes")])
    }

    @Test func aCorrectionReplacesTheRestOfTheReply() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\n"), .pause(.seconds(3)), .text("type wrong\n")], [.text("type right\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("write wrong")
        #expect(await eventually { world.state.steps.count == 1 })
        let start = hostTime()
        await pilot.request("no, write right")
        #expect(await eventually { world.state.steps.count == 2 })
        #expect(hostTime() - start < 0.6)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.last == .type("right"))
        #expect(mind.words(1) == ["no, write right"])
        // The server knows another ending of a reply that was cut short, so it cannot be continued there.
        #expect(mind.requests[1].chain != mind.requests[0].chain)
        #expect(mind.text(1).contains("Cut short after 1 lines."))
        #expect(!world.state.steps.contains(.type("wrong")))
    }

    @Test func stopSendsNothingMore() async throws {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\n"), .pause(.milliseconds(150)), .text("type late\ntype later\n")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.stop()
        #expect(await eventually { log.has(.stopped) })
        try await Task.sleep(for: .milliseconds(400))
        #expect(world.state.steps.count == 1)
        #expect(mind.requests.count == 1)
        #expect(await !pilot.working)
        #expect(world.state.releases > 0)
    }

    @Test func theUsersOwnClickWins() async throws {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\n"), .pause(.milliseconds(300)), .text("type late\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { world.state.steps.count == 1 })
        let start = hostTime()
        await pilot.took(.click)
        #expect(await eventually { log.ended })
        #expect(hostTime() - start > 0.95)
        #expect(!world.state.steps.contains(.type("late")))
        #expect(mind.text(1).contains("The user stepped in"))
        #expect(log.has(.finished("ok")))
    }

    @Test func aClickOnAChangedPlaceIsDropped() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(120)), .text("click 100,50 Open\ntype x\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 60, y: 20, width: 90, height: 80), 0xFFFF_FFFF)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("the screen changed there"))
    }

    @Test func aChangeElsewhereDoesNotStopAClick() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.until { world.state.news > 1 }, .pause(.milliseconds(120)), .text("click 100,50 Open\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { mind.requests.count == 1 })
        world.repaint([(CGRect(x: 250, y: 150, width: 60, height: 40), 0xFFFF_FFFF)])
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    @Test func typingStopsWhenAnotherAppComesForward() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.until { world.state.front == 200 }, .pause(.milliseconds(120)), .text("type secret plan\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { mind.requests.count == 1 })
        world.set { $0.front = 200 }
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("another app came to the front"))
    }

    @Test func sendingWaitsForTheUser() async throws {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let mind = FakeMind([.text("click 100,50 paper plane\n")], [.text("done Sent")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send it")
        #expect(await eventually { log.question != nil })
        #expect(log.question == "Press “Send” in Mail?")
        try await Task.sleep(for: .milliseconds(300))
        #expect(world.state.steps.isEmpty)
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
    }

    @Test func aRefusalIsFinal() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Shop", role: "AXButton", names: ["Buy now"]) }
        let mind = FakeMind([.text("click 100,50 Buy now\n")], [.text("done You declined")])
        let pilot = pilot(mind, world, log)
        await pilot.request("buy it")
        #expect(await eventually { log.question != nil })
        await pilot.decide(false)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("the user declined"))
    }

    @Test func approvalDoesNotCoverAChangedScreen() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", role: "AXButton", names: ["Delete"]) }
        let mind = FakeMind([.text("click 100,50 Delete\n")], [.text("done ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("delete it")
        #expect(await eventually { log.question != nil })
        world.repaint([(CGRect(x: 60, y: 20, width: 90, height: 80), 0xFFFF_FFFF)])
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
    }

    @Test func newWordsWithdrawAPendingQuestion() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", role: "AXButton", names: ["Send"]) }
        let mind = FakeMind([.text("click 100,50 Send\n")], [.text("done Left as a draft")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send it")
        #expect(await eventually { log.question != nil })
        await pilot.request("wait, keep it as a draft")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(log.has(.finished("Left as a draft")))
    }

    @Test func theSameUselessStepRunsAtMostTwice() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.after = nil }
        let click: [FakeMind.Part] = [.text("click 100,50 Open\n")]
        let mind = FakeMind(click, click, click, [.text("done stuck")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually(8) { log.ended })
        #expect(world.state.steps.count == 2)
        #expect(mind.text(3).contains("changed nothing"))
        #expect(mind.text(1).contains("The screen looks the same") && mind.pictures(1) == 0)
    }

    @Test func questionsPauseAndTheAnswerContinues() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("ask Which Anna?")], [.text("done Called Anna K")])
        let pilot = pilot(mind, world, log)
        await pilot.request("call Anna")
        #expect(await eventually { log.has(.asked("Which Anna?")) })
        #expect(await eventually { await !pilot.working })
        await pilot.request("Anna K")
        #expect(await eventually { log.has(.finished("Called Anna K")) })
        #expect(mind.requests[1].chain == mind.requests[0].chain)
        // The user's words, the Mac, and the call.
        #expect(mind.requests[1].history.count == 3)
    }

    @Test func proseDoesNotRun() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("I will now click the button.\nclick 10,10 Open\n")], [.text("done ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("not a command"))
    }

    @Test func waitingSendsNothingUntilTheScreenChanges() async throws {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("wait 5\n")], [.text("done loaded")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { mind.requests.count == 1 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(mind.requests.count == 1)
        let start = hostTime()
        world.repaint()
        #expect(await eventually { log.ended })
        #expect(hostTime() - start < 0.8)
    }

    @Test func aMovingScreenDoesNotBecomeAStreamOfRequests() async throws {
        let world = FakeWorld(), log = Log()
        let wait: [FakeMind.Part] = [.text("wait 5\n")]
        let mind = FakeMind(wait, wait, wait, wait, wait, wait, wait, wait, wait, wait, wait, wait)
        let pilot = pilot(mind, world, log)
        let video = Task { while !Task.isCancelled { world.repaint(); try? await Task.sleep(for: .milliseconds(33)) } }
        await pilot.request("watch")
        try await Task.sleep(for: .seconds(4))
        await pilot.stop()
        video.cancel()
        #expect(mind.requests.count <= 5)
    }

    @Test func aLongConversationIsRebuiltFromASummary() async {
        let world = FakeWorld(), log = Log()
        var usage = LiveUsage()
        usage.input = 50_000
        let mind = FakeMind([.text("note Order 4471\nclick 10,10 Open\n")], [.text("done ok")], usage: usage)
        await pilot(mind, world, log).request("find my order")
        #expect(await eventually { log.ended })
        #expect(mind.requests[1].chain != mind.requests[0].chain)
        #expect(mind.requests[1].history.isEmpty)
        let text = mind.text(1)
        #expect(text.contains("Note: Order 4471") && text.contains("Clicking Open"))
        // The user's words come again as the user's own, not as something the Mac shows.
        #expect(mind.words(1) == ["find my order"])
        #expect(mind.pictures(1) == 1)
    }

    @Test func aFailedRequestEndsTheTaskPlainly() async {
        let world = FakeWorld(), log = Log()
        let limit = PlanError.rejected(.init(status: 429, code: "subscription_sharing_usage_limit_exceeded", param: nil, requestID: nil))
        let mind = FakeMind([.fail(limit)])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { log.ended })
        #expect(log.has(.failed(limit.localizedDescription)))
        #expect(mind.requests.count == 1)
        #expect(await eventually { await !pilot.working })
    }

    @Test func requestLimitAsksBeforeGoingOn() async {
        let world = FakeWorld(), log = Log()
        var limits = Pilot.Limits()
        limits.requests = 2
        let click: [FakeMind.Part] = [.text("click 100,50 Open\n")]
        let mind = FakeMind(click, click, click)
        await pilot(mind, world, log, limits: limits).request("go")
        #expect(await eventually { log.ended })
        #expect(mind.requests.count == 2)
        #expect(log.events.contains { if case .asked = $0 { true } else { false } })
    }

    @Test func passwordFieldsAreLeftToTheUser() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus.secure = true }
        let mind = FakeMind([.text("type hunter2\n")], [.text("done Please sign in")])
        await pilot(mind, world, log).request("sign in")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("only the user may fill in this field"))
    }

    @Test func aCloserLookAddsOneSharpPicture() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("look 10,10 100,50\n")], [.text("done 42")])
        await pilot(mind, world, log).request("read it")
        #expect(await eventually { log.ended })
        #expect(mind.pictures(1) == 2)
        #expect(mind.text(1).contains("Close-up 1 of 10,10 100,50."))
    }

    @Test func wordsRightAfterStopStartAgain() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 One\n"), .pause(.seconds(2)), .text("click 20,20 Two\n")], [.text("done second")])
        let pilot = Pilot(model: "m", world: world, mind: mind.mind, report: log.add)
        await pilot.request("first")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.stop()
        await pilot.request("second")
        #expect(await eventually { log.has(.finished("second")) })
        #expect(log.has(.stopped))
        #expect(world.state.steps.count == 1)
        #expect(mind.words(1) == ["second"])
    }

    @Test func aMacThatCannotBeSeenFailsOnce() async throws {
        let world = FakeWorld(), log = Log()
        world.set { $0.refusal = .permission }
        let mind = FakeMind([.text("done no")])
        let pilot = Pilot(model: "m", world: world, mind: mind.mind, report: log.add)
        await pilot.request("anything")
        #expect(await eventually { log.ended })
        try await Task.sleep(for: .milliseconds(60))
        #expect(log.events.filter { if case .failed = $0 { true } else { false } }.count == 1)
        #expect(world.state.opens == 1)
        #expect(mind.requests.isEmpty)
        #expect(await !pilot.working)
    }

    @Test func writingToVolairePausesTheWork() async throws {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 One\n"), .pause(.milliseconds(150)), .text("click 20,20 Two\n")],
                            [.text("done with the change")])
        let pilot = Pilot(model: "m", world: world, mind: mind.mind, report: log.add)
        await pilot.request("first")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.hold(true)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(world.state.steps.count == 1)
        #expect(mind.requests.count == 1)
        await pilot.request("use the blue one")
        #expect(await eventually { log.has(.finished("with the change")) })
        #expect(mind.words(1) == ["use the blue one"])
    }

    // MARK: What the model says

    @Test func finalWordsEndTheTask() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.note("Let me open it."), .text("click 10,10 Open\n")], [.answer("It is open.")])
        await pilot(mind, world, log).request("open it")
        #expect(await eventually { log.ended })
        #expect(log.has(.said("Let me open it.")))
        #expect(log.has(.finished("It is open.")))
        #expect(world.state.steps.count == 1)
    }

    @Test func aFinalQuestionWaitsForTheUser() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.answer("Which Anna do you mean?")], [.answer("Called Anna K.")])
        let pilot = pilot(mind, world, log)
        await pilot.request("call Anna")
        #expect(await eventually { log.has(.asked("Which Anna do you mean?")) })
        #expect(await eventually { await !pilot.working })
        await pilot.request("Anna K")
        #expect(await eventually { log.has(.finished("Called Anna K.")) })
        #expect(mind.words(1) == ["Anna K"])
    }

    @Test func theMacAnswersTheCallAndTheUserSpeaksApart() async throws {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 10,10 Open\n"), .pause(.milliseconds(400))], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("open it")
        #expect(await eventually { world.state.steps.count == 1 })
        await pilot.request("and close the other one")
        #expect(await eventually { log.ended })
        let next = mind.requests[1]
        guard case .call(let id, let commands) = try #require(next.history.last), case .result(let answered, _) = try #require(next.fresh.first) else {
            Issue.record("Expected a call and its result")
            return
        }
        #expect(id == answered && commands.hasPrefix("click 10,10 Open"))
        #expect(mind.words(1) == ["and close the other one"])
    }

    @Test func wordsThatArriveWithTheAnswerAreStillAnswered() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.after = { _, world in world.repaint() } }
        let mind = FakeMind([.answer("First answer"), .pause(.milliseconds(900))], [.answer("Second answer")])
        let pilot = pilot(mind, world, log)
        await pilot.request("first")
        #expect(await eventually { mind.requests.count == 1 })
        try? await Task.sleep(for: .milliseconds(60))
        await pilot.request("second")
        #expect(await eventually { log.has(.finished("Second answer")) })
        #expect(!log.has(.finished("First answer")))
    }

    // MARK: After something opened

    @Test func placesInTheOldPictureDoNotSurviveOpening() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.opened = 100 }
        let mind = FakeMind([.text("open Notes\nclick 10,10 New\ntype x\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.open("Notes")])
        #expect(mind.text(1).contains("1 of 3 lines ran") && mind.text(1).contains("Look first"))
    }

    @Test func typingWaitsForTheOpenedApp() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.opened = 200
            $0.after = { step, world in
                world.repaint()
                guard case .open = step else { return }
                Task { try? await Task.sleep(for: .milliseconds(300)); world.set { $0.front = 200 } }
            }
        }
        let mind = FakeMind([.text("open Notes\ntype hello\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.open("Notes"), .type("hello")])
        #expect(world.state.times[1] - world.state.times[0] > 0.25)
    }

    @Test func clickingAnotherAppMovesTheKeyboardThere() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.target = Target(pid: 200, app: "Other", role: "AXTextField")
            $0.after = { step, world in
                world.repaint()
                if case .click = step { world.set { $0.front = 200 } }
            }
        }
        let mind = FakeMind([.text("click 10,10 Name\ntype hello\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
    }

    @Test func lineBreaksAndTabsAreKeysOfTheirOwn() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("type Ada\\t1815\\n\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.type("Ada"), .press(Chord("tab")), .type("1815"), .press(Chord("return"))])
    }

    // MARK: Pace

    @Test func theNextClickWaitsForAMenuToClose() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Fixture", role: "AXMenuItem", names: ["Studio"]) }
        let mind = FakeMind([.text("click 10,10 Studio\nclick 60,60 Save\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
        #expect(world.state.times[1] - world.state.times[0] > 0.38)
    }

    @Test func stepsThatNeedNoWaitGetNone() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.after = nil }
        let mind = FakeMind([.text("type a\npress tab\ntype b\npress tab\ntype c\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 5)
        #expect(world.state.times[4] - world.state.times[0] < 0.1)
    }

    @Test func aLookAfterActingShowsTheResult() async throws {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.after = { _, world in Task { try? await Task.sleep(for: .milliseconds(200)); world.repaint([(CGRect(x: 0, y: 0, width: 50, height: 50), 0xFFFF_FFFF)]) } }
        }
        let mind = FakeMind([.text("click 100,50 Dark theme\nlook 10,10 100,50\n")], [.answer("ok")])
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(mind.pictures(1) == 2 && !mind.text(1).contains("looks the same"))
    }

    @Test func waitingAfterAStepEndsWhenItsEffectShows() async {
        let world = FakeWorld(), log = Log()
        let mind = FakeMind([.text("click 100,50 Save\nwait 6\n")], [.answer("ok")])
        let start = hostTime()
        await pilot(mind, world, log).request("go")
        #expect(await eventually { log.ended })
        #expect(hostTime() - start < 3)
        #expect(!mind.text(1).contains("nothing changed"))
    }

    // MARK: Whose turn it is

    @Test func aTakeoverDuringAStepStopsTheNextOne() async throws {
        let world = FakeWorld(), log = Log()
        world.set { $0.delay = .milliseconds(150) }
        let mind = FakeMind([.text("click 10,10 One\nclick 60,60 Two\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("go")
        #expect(await eventually { log.has(.status("Clicking One")) })
        await pilot.took(.click)
        #expect(await eventually { log.ended })
        #expect(!log.has(.status("Clicking Two")))
    }

    @Test func anAnswerToAnOlderQuestionIsIgnored() async throws {
        let world = FakeWorld(), log = Log()
        world.set { $0.target = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]) }
        let send: [FakeMind.Part] = [.text("click 100,50 Send\n")]
        let mind = FakeMind(send, send, [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send both")
        #expect(await eventually { log.questions.count == 1 })
        await pilot.decide(true, id: log.questions[0].id)
        #expect(await eventually { log.questions.count == 2 })
        #expect(world.state.steps.count == 1)
        await pilot.decide(true, id: log.questions[0].id)
        try await Task.sleep(for: .milliseconds(80))
        #expect(world.state.steps.count == 1)
        await pilot.decide(true, id: log.questions[1].id)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2)
    }

    @Test func approvalDoesNotCoverAnotherControl() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Messages", bundle: "com.apple.MobileSMS", role: "AXTextField", names: ["iMessage"], text: "hi") }
        let mind = FakeMind([.text("press return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("send hi")
        #expect(await eventually { log.question == "Send “hi” in “iMessage” in Messages?" })
        // The message changed while the question was open. The picture did not.
        world.set { $0.focus.text = "something else" }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.isEmpty)
        #expect(mind.text(1).contains("has changed meanwhile"))
    }

    @Test func aLongTaskGoesOnWhenTheUserSaysSo() async {
        let world = FakeWorld(), log = Log()
        var limits = Pilot.Limits()
        limits.requests = 1
        let mind = FakeMind([.text("click 100,50 Open\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log, limits: limits)
        await pilot.request("go")
        #expect(await eventually { log.ended })
        #expect(await eventually { await !pilot.working })
        await pilot.request("yes")
        #expect(await eventually { log.has(.finished("ok")) })
    }
}
