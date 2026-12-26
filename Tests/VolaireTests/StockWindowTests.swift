import AppKit
import Testing
import VolaireAX
@testable import Volaire

/// Opt in only with Clock on Stopwatch and Font Book's filter bar closed.
/// Exercise two reversible view changes. Refuse any unexpected proposal.
/// Never approve a Start button, font mutation or alarm change.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_STOCK"] == "1"), .timeLimit(.minutes(2)))
@MainActor func stockWindows() async throws {
    let running = WindowReader.applications()
    let clock = try #require(running.first { $0.bundleID == "com.apple.clock" && $0.name == "Clock" })
    let fonts = try #require(running.first { $0.bundleID == "com.apple.FontBook" && $0.name == "Font Book" })
    for choice in [clock, fonts] {
        let url = NSRunningApplication(processIdentifier: choice.id)?.bundleURL
        try #require(url?.path == "/System/Applications/\(choice.name).app")
    }
    let session = AppSession()
    func waitUntilIdle() async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(session.error == nil, "\(session.error ?? "")")
    }
    func state(_ app: String, _ label: String) -> String? {
        session.frame?.windows.first { $0.appName == app }?.elements.first { $0.label == label && ["AXRadioButton", "AXCheckBox"].contains($0.role) }?.value
    }
    func exercise(_ goal: String, app: String, name: String, verb: WindowVerb, current: String) async throws {
        let start = ContinuousClock.now
        if !goal.isEmpty {
            session.review = nil
            session.refresh()
            try await waitUntilIdle()
            session.goal = goal
            session.suggest(model: "local")
            try await waitUntilIdle()
        }
        let elapsed = start.duration(to: .now)
        guard let review = session.review else {
            Issue.record("\(session.notice ?? "No proposal")")
            throw WindowOperationError.unsupported
        }
        guard case let .action(step, _) = review.content else { throw WindowOperationError.unsupported }
        try #require(step.target.app == app && step.target.name == name && step.verb == verb &&
                     step.target.value == current && step.text.isEmpty, "Unexpected proposal. No input sent.")
        let accepted = ContinuousClock.now
        session.approve(review)
        try await waitUntilIdle()
        guard let log = session.log.first else { throw WindowOperationError.uncertain }
        try #require(log.verified)
        if !goal.isEmpty { print("Stock initial read and plan", elapsed) }
        print("Stock", app, name, "executed", log.elapsed, "approval through refresh and planning", accepted.duration(to: .now))
        try await Task.sleep(for: .milliseconds(500))
    }

    session.followUp = true
    session.setScope([clock, fonts])
    try await waitUntilIdle()
    try #require(state(clock.name, "Stopwatch") == "1")
    try #require(state(fonts.name, "Show filter bar") == "0")
    try await exercise("Select World Clock in Clock, then turn on Show filter bar in Font Book.", app: clock.name, name: "World Clock", verb: .select, current: "0")
    try #require(state(clock.name, "World Clock") == "1")
    try await exercise("", app: fonts.name, name: "Show filter bar", verb: .toggle, current: "0")
    try #require(state(fonts.name, "Show filter bar") == "1")
    let paused = session.review == nil
    try #require(paused)
    try await exercise("Turn off Show filter bar in Font Book, then select Stopwatch in Clock.", app: fonts.name, name: "Show filter bar", verb: .toggle, current: "1")
    try #require(state(fonts.name, "Show filter bar") == "0")
    try await exercise("", app: clock.name, name: "Stopwatch", verb: .select, current: "0")
    try #require(state(clock.name, "Stopwatch") == "1")
    let finished = session.review == nil
    try #require(finished)
}

/// A paired benchmark with identical scope, start states, verbs and release
/// binary. The single-step baseline bypasses both planners. Each round trip
/// returns the apps to their original views. No network or Apple model use.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_AUTOPILOT"] == "1"), .timeLimit(.minutes(3)))
@MainActor func stockAutopilot() async throws {
    let running = WindowReader.applications()
    let clock = try #require(running.first { $0.bundleID == "com.apple.clock" && $0.name == "Clock" })
    let fonts = try #require(running.first { $0.bundleID == "com.apple.FontBook" && $0.name == "Font Book" })
    for choice in [clock, fonts] {
        let url = NSRunningApplication(processIdentifier: choice.id)?.bundleURL
        try #require(url?.path == "/System/Applications/\(choice.name).app")
    }
    let session = AppSession()
    func idle() async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(1)) }
        try #require(session.error == nil, "\(session.error ?? "") · \(session.notice ?? "")")
    }
    func check(_ app: String, _ name: String, value: String) throws {
        let elements = session.frame?.windows.first { $0.appName == app }?.elements ?? []
        let matches = elements.filter { $0.label == name && ["AXRadioButton", "AXCheckBox"].contains($0.role) }
        try #require(matches.count == 1 && matches.first?.value == value)
    }
    let initial = ContinuousClock.now
    session.setScope([clock, fonts])
    try await idle()
    print("Initial read", initial.duration(to: .now))
    typealias Expected = (app: String, name: String, verb: WindowVerb, before: String)
    let outward: [Expected] = [("Clock", "World Clock", .select, "0"), ("Font Book", "Show filter bar", .toggle, "0")]
    let home: [Expected] = [("Font Book", "Show filter bar", .toggle, "1"), ("Clock", "Stopwatch", .select, "0")]
    func validate(_ step: WindowStep, _ expected: Expected) throws {
        guard step.target.app == expected.app, step.target.label == expected.name,
              step.verb == expected.verb, step.target.value == expected.before, step.text.isEmpty,
              step.target.role == (step.verb == .toggle ? "AXCheckBox" : "AXRadioButton") else {
            throw WindowOperationError.unsupported
        }
    }
    func exercise(automatic: Bool, returning: Bool) async throws {
        let expected = returning ? home : outward
        try check("Clock", returning ? "World Clock" : "Stopwatch", value: "1")
        try check("Font Book", "Show filter bar", value: returning ? "1" : "0")
        session.goal = returning
            ? "Turn off Show filter bar in Font Book, then switch to Stopwatch in Clock."
            : "Switch to World Clock in Clock, then turn on Show filter bar in Font Book."
        let start = ContinuousClock.now
        if automatic {
            session.planSequence(model: "unused")
            let prepared = start.duration(to: .now)
            let review = try #require(session.review, "\(session.error ?? session.notice ?? "No plan")")
            guard case let .sequence(plan) = review.content else { throw WindowOperationError.unsupported }
            try #require(plan.steps.count == expected.count)
            for (step, target) in zip(plan.steps, expected) { try validate(step, target) }
            let approved = ContinuousClock.now
            session.approve(review)
            try await idle()
            let total = approved.duration(to: .now)
            try #require(session.notice?.hasPrefix("Verified") == true)
            let verified = try #require(session.runDuration)
            print("Auto", returning, "plan", prepared, "verified", verified, "through refresh", total)
        } else {
            for item in expected {
                let target = try #require(session.targets.first { $0.app == item.app && $0.label == item.name })
                session.manual(target, verb: item.verb)
                let review = try #require(session.review)
                guard case let .action(step, _) = review.content else { throw WindowOperationError.unsupported }
                try validate(step, item)
                session.approve(review)
                try await idle()
            }
            print("Single", returning, "through refresh", start.duration(to: .now))
        }
        try #require(session.review == nil && session.log.prefix(2).count == 2 && session.log.prefix(2).allSatisfy(\.verified))
        try check("Clock", returning ? "Stopwatch" : "World Clock", value: "1")
        try check("Font Book", "Show filter bar", value: returning ? "0" : "1")
        try await Task.sleep(for: .milliseconds(450))
    }
    for automatic in [true, false, false, true, true, false] {
        try await exercise(automatic: automatic, returning: false)
        try await exercise(automatic: automatic, returning: true)
    }
}

/// Read only. Begin on World Clock with Font Book's filter bar hidden.
/// Exercise exactly the request review and preflight without a network call.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_AUTOMATIC_STOCK"] == "1"), .timeLimit(.minutes(1)))
@MainActor func stockAutomaticRead() async throws {
    try await automaticStock(run: false)
}

/// Same initial conditions. Uses a simulated response with two real
/// view changes, then turns the filter bar back off. Leaves Clock on
/// Stopwatch. Never starts the stopwatch or modifies the fonts.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_AUTOMATIC_RUN"] == "1"), .timeLimit(.minutes(1)))
@MainActor func stockAutomaticRun() async throws {
    try await automaticStock(run: true)
}

@MainActor private func automaticStock(run: Bool) async throws {
    let running = WindowReader.applications()
    let clock = try #require(running.first { $0.bundleID == "com.apple.clock" && $0.name == "Clock" })
    let fonts = try #require(running.first { $0.bundleID == "com.apple.FontBook" && $0.name == "Font Book" })
    for choice in [clock, fonts] {
        let url = NSRunningApplication(processIdentifier: choice.id)?.bundleURL
        try #require(url?.path == "/System/Applications/\(choice.name).app")
    }
    let driver = WindowDriver()
    let session = AppSession(driver: driver)
    func idle() async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(session.error == nil, "\(session.error ?? "")")
    }
    session.setScope([clock, fonts])
    try await idle()
    session.hosted = true
    session.goal = "Please put Clock back into its Stopwatch view and make the filter bar visible in Font Book."
    session.planSequence(model: "example-model")
    let request = try #require(session.review, "\(session.error ?? "")")
    try #require(session.selected.isEmpty && request.automatic)
    let controls = request.offered
    try #require(controls.map(\.label) == ["Stopwatch", "Show filter bar"])
    try #require(controls.map(\.app) == [clock.name, fonts.name])
    try #require(controls.map(\.role) == ["AXRadioButton", "AXCheckBox"])
    try #require(controls.map(\.value) == ["0", "0"])
    try await driver.checkAutomatic(controls, frameID: request.frameID)
    try #require(session.log.isEmpty)
    guard run else { return }

    let provider = FictionalPlan()
    provider.answer = { input in
        let json = try #require(input.split(separator: "\n").last)
        let data = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let ticket = try #require(data["ticket"] as? String)
        return #"["plan","\#(ticket)",[[1,"select"],[2,"turn on"]]]"#
    }
    let studio = Studio(connection: provider)
    studio.signIn()
    while studio.pending { try await Task.sleep(for: .milliseconds(5)) }
    session.send(request, usage: .includedOnly, via: studio)
    try await idle()
    let proposed = try #require(session.review)
    guard case let .sequence(sequence) = proposed.content else { throw WindowOperationError.unsupported }
    try #require(sequence.steps.map(\.target) == controls && sequence.steps.map(\.verb) == [.select, .toggle])
    try #require(sequence.steps.allSatisfy { $0.text.isEmpty } && session.log.isEmpty && provider.prompts.count == 1)
    let start = ContinuousClock.now
    session.approve(proposed)
    try await idle()
    print("Two-app unmarked run through refresh", start.duration(to: .now))
    try #require(session.log.count == 2 && session.log.allSatisfy(\.verified))
    try #require(session.frame?.selectedRadios.contains { $0.app == clock.name && $0.label == "Stopwatch" } == true)
    session.hosted = false
    session.goal = "Turn off Show filter bar in Font Book."
    session.planSequence(model: "unused")
    let restore = try #require(session.review)
    guard case let .sequence(reset) = restore.content, reset.steps.count == 1,
          let step = reset.steps.first, step.target.app == fonts.name, step.target.label == "Show filter bar",
          step.target.value == "1", step.target.role == "AXCheckBox", step.verb == .toggle, step.text.isEmpty
    else { throw WindowOperationError.unsupported }
    session.approve(restore)
    try await idle()
    #expect(session.targets.contains { $0.app == fonts.name && $0.label == "Show filter bar" && $0.value == "0" })
    #expect(session.log.count == 3 && session.log.first?.verified == true)
    #expect(provider.prompts.count == 1)
}

/// Only exercise the two complementary sidebar buttons. No calculation, clipboard or model request.
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_TEST_SIDEBAR"] == "1"),
      .timeLimit(.minutes(1)))
@MainActor func unfamiliarSidebar() async throws {
    let app = try #require(WindowReader.applications().first { $0.bundleID == "com.apple.calculator" })
    try #require(NSRunningApplication(processIdentifier: app.id)?.bundleURL?.path == "/System/Applications/Calculator.app")
    let session = AppSession()
    session.followUp = false
    defer { session.stop() }
    func idle() async throws {
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(session.error == nil, "\(session.error ?? "Action unavailable")")
    }
    session.setScope([app])
    try await idle()
    let initial = try #require(session.frame?.windows.first?.elements.first { $0.label == "Edit field" }?.value)
    for (name, after) in [("Show Sidebar", "Hide Sidebar"), ("Hide Sidebar", "Show Sidebar")] {
        session.goal = "Press " + name
        try #require(session.selected.isEmpty)
        try #require(session.targets.filter { $0.name == name && $0.role == "AXButton" }.count == 1)
        session.suggest(model: "")
        try await idle()
        let review = try #require(session.review)
        guard case let .action(step, false) = review.content, step.target.app == app.name,
              step.target.role == "AXButton", step.target.label == name, step.verb == .press else {
            throw WindowOperationError.unsupported
        }
        let start = ContinuousClock.now
        session.approve(review)
        try await idle()
        print("Sidebar", name, start.duration(to: .now))
        let observed = try await WindowReader.read(pid: app.id)
        try #require(observed.elements.contains { $0.role == "AXButton" && $0.label == after })
        let same = observed.elements.first { $0.label == "Edit field" }?.value == initial
        try #require(same)
    }
}
