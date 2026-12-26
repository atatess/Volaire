import AppKit
import Testing
import VolaireAX
@testable import Volaire

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_PASSAGE_FIXTURES"] != nil))
struct PassageLiveTests {
    @Test(.timeLimit(.minutes(1))) func websiteToNative() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["VOLAIRE_PASSAGE_FIXTURES"])
        let nonce = String(Int.random(in: 100000...999999))
        var children: [Process] = []
        var pipes: [Pipe] = []
        defer { for child in children where child.isRunning { child.terminate() } }
        for (binary, flag) in [("Gazette", "--web"), ("Desk", "--native")] {
            let app = Process()
            app.executableURL = URL(fileURLWithPath: root).appendingPathComponent(binary)
            app.arguments = [flag, nonce, "--timeout", "50"]
            let output = Pipe()
            app.standardOutput = output
            pipes.append(output)
            try app.run()
            children.append(app)
        }
        try await Task.sleep(for: .seconds(2))
        let choices = try children.map { child in
            try #require(WindowReader.applications().first { $0.id == child.processIdentifier })
        }
        let session = AppSession()
        defer { session.stop() }

        func idle() async throws {
            while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        }
        func review() throws -> AppReview {
            let review = try #require(session.review, "Review missing. \(session.error ?? session.notice ?? "Unknown reason")")
            #expect(review.selection.isEmpty)
            return review
        }
        func checkPage(_ value: String) throws {
            let page = try #require(session.frame?.windows.first)
            let boxes = page.elements.filter { $0.role == "AXCheckBox" }
            #expect(boxes.first { $0.label == "Brinewatch footnote" }?.value == value)
            #expect(boxes.first { $0.label == "Gannet Row foghorn" }?.value == "0")
            #expect(!page.elements.contains { $0.value.contains("fake-") })
        }

        session.setScope([choices[0]])
        try await idle()
        try checkPage("0")
        session.goal = "Turn on Brinewatch footnote"
        session.suggest(model: "")
        let action = try review()
        #expect(action.request == nil)
        let start = ContinuousClock.now
        session.approve(action)
        try await idle()
        print("Web checkbox approval to idle", start.duration(to: .now))
        try checkPage("1")
        #expect(session.log.first?.verified == true)
        #expect(session.review == nil)
        let studio = Studio()
        studio.readVisibleText(choices[0])
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(studio.reading?.passage.isWeb == true)
        #expect(studio.source.contains("kilograms"))
        #expect(!studio.source.contains("fake-"))
        studio.run()
        while studio.pending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(studio.error == nil, "Draft failed. \(studio.error ?? "")")

        session.setScope(choices)
        try await idle()
        session.goal = "Copy the kelp comparison and drying times into Tideglass caption"
        let mock = FictionalPlan()
        mock.answer = { try FictionalPlan.reply($0, choice: 1, verb: "replace", text: "Unapproved proposal") }
        let connected = Studio(connection: mock)
        connected.signIn()
        while connected.pending { try await Task.sleep(for: .milliseconds(10)) }
        session.hosted = true
        session.transfer(model: connected.model)
        let request = try review()
        let prompt = try #require(request.request?.text)
        #expect(!prompt.contains(nonce) && !prompt.contains("fake-") && !prompt.contains("passcode"))
        #expect(prompt.contains("kilograms") && prompt.contains("Tideglass caption"))
        #expect(request.offered.count == 1 && request.offered.first?.verbs == [.replace])
        session.send(request, usage: .includedOnly, via: connected)
        try await idle()
        #expect(mock.prompts == [prompt])
        let proposed = try review()
        #expect(proposed.fromPlan && proposed.transfer == request.transfer)

        // A different client changes the page while a proposed edit is on screen.
        let peer = WindowDriver()
        func changePage(_ direction: String) async throws {
            let live = try await peer.read([choices[0]])
            let decision = try WebCommand.resolve(goal: "Turn \(direction) Brinewatch footnote", in: live)
            _ = try await peer.perform(WindowStep(decision, in: live))
        }
        try await changePage("off")
        session.approve(proposed)
        try await idle()
        try #require(session.error != nil && session.log.isEmpty)
        session.refresh()
        try await idle()
        try checkPage("0")
        session.transfer(model: connected.model)
        let outgoing = try review()
        try await changePage("on")
        session.send(outgoing, usage: .includedOnly, via: connected)
        try await idle()
        try #require(session.error != nil && mock.prompts.count == 1)
        session.refresh()
        try await idle()
        try checkPage("1")
        session.hosted = false
        session.transfer(model: "")
        let item = try review()
        guard case .action(let step, false) = item.content else { throw WindowOperationError.failed }
        #expect(step.text.contains("kilograms") && step.text.contains("hours sooner"))
        #expect(!step.text.contains("fake-"))
        let copyStart = ContinuousClock.now
        session.approve(item)
        try await idle()
        print("Cross-app approval to idle", copyStart.duration(to: .now))
        #expect(session.log.first?.verified == true, "Transfer failed. \(session.error ?? "")")
        session.approve(item)
        #expect(!session.busy)
        try checkPage("1")
        try await Task.sleep(for: .milliseconds(100))
        for child in children { child.terminate() }
        let records = try pipes.map { pipe in
            let data = try #require(try pipe.fileHandleForReading.readToEnd())
            return try data.split(separator: 10).map { line in
                try #require(try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            }
        }
        let web = try #require(records[0].first { $0["event"] as? String == "ready" })
        let states = records[1].filter { $0["event"] as? String == "state" }
        let body = try #require(web["body"] as? String)
        let revealed = try #require(web["revealedFact"] as? String)
        #expect(step.text.contains(body))
        #expect(step.text.contains(revealed))
        #expect(states.compactMap { $0["caption"] as? String } == ["", step.text])
        #expect(states.allSatisfy { ($0["pinActions"] as? Int) == 0 && ($0["chimeActions"] as? Int) == 0 })
    }
}
