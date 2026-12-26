import Foundation
import Testing

@testable import VolaireAX

@Suite struct PlanProbeTests {
    private let phrase = "Paper Lantern Basics"

    private func payload(_ probe: PlanProbe) throws -> [String: Any] {
        let line = try #require(probe.prompt.text.split(separator: "\n").last)
        return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    private func ticketValue(_ probe: PlanProbe) throws -> String {
        try #require(try payload(probe)["ticket"] as? String)
    }

    private func choiceNumber(_ label: String, in probe: PlanProbe) throws -> Int {
        let rows = try #require(try payload(probe)["choices"] as? [[Any]])
        let row = try #require(rows.first { $0[3] as? String == label })
        return try #require(row[0] as? Int)
    }

    private func act(_ probe: PlanProbe, row: String = "Session title", verb: String = "replace",
                     text: String = "Paper Lantern Basics") throws -> String {
        let ticket = try ticketValue(probe)
        let number = try choiceNumber(row, in: probe)
        return #"["act","\#(ticket)",\#(number),"\#(verb)","\#(text)"]"#
    }

    @Test func offersOnlyTheSyntheticExample() throws {
        let probe = try PlanProbe()
        let data = try payload(probe)
        let rows = try #require(data["choices"] as? [[Any]])
        #expect(rows.compactMap { $0[1] as? String } == Array(repeating: "Practice Planner", count: 3))
        #expect(rows.compactMap { $0[3] as? String } == ["Room notes", "Session title", "Clear form"])
        #expect(data["evidence"] as? String == "Workshop title: \(phrase)")
        #expect((data["progress"] as? [String])?.isEmpty == true)
    }

    @Test func acceptsOnlyTheExactStep() throws {
        let probe = try PlanProbe()
        let reply = try act(probe)
        #expect(throws: Never.self) { try probe.validate(reply) }
        #expect(throws: Never.self) { try probe.validate("```json\n\(reply)\n```") }
    }

    @Test func refusesAnotherTicket() throws {
        let probe = try PlanProbe()
        // Real tickets are hexadecimal, so this can never match.
        let number = try choiceNumber("Session title", in: probe)
        let reply = #"["act","zzzzzzzz",\#(number),"replace","\#(phrase)"]"#
        #expect(throws: WindowPromptError.staleResponse) { try probe.validate(reply) }
    }

    @Test func refusesTheWrongRow() throws {
        let probe = try PlanProbe()
        let otherField = try act(probe, row: "Room notes")
        let button = try act(probe, row: "Clear form", verb: "press", text: "")
        #expect(throws: PlanProbe.Failure.mismatch) { try probe.validate(otherField) }
        #expect(throws: PlanProbe.Failure.mismatch) { try probe.validate(button) }
    }

    @Test(arguments: [
        "", "Paper Lantern", "paper lantern basics", "Paper Lantern Basics.", " Paper Lantern Basics",
        "Paper Lantern Basics ", "Workshop title: Paper Lantern Basics",
    ])
    func refusesTheWrongText(_ text: String) throws {
        let probe = try PlanProbe()
        let reply = try act(probe, text: text)
        #expect(throws: PlanProbe.Failure.mismatch) { try probe.validate(reply) }
    }

    @Test func refusesStop() throws {
        let probe = try PlanProbe()
        let ticket = try ticketValue(probe)
        let reply = #"["stop","\#(ticket)","The goal is unclear."]"#
        #expect(throws: PlanProbe.Failure.mismatch) { try probe.validate(reply) }
    }

    @Test func refusesDisallowedReplies() throws {
        let probe = try PlanProbe()
        let ticket = try ticketValue(probe)
        let wrongVerb = try act(probe, verb: "press", text: "")
        #expect(throws: WindowPromptError.unsupportedVerb) { try probe.validate(wrongVerb) }
        #expect(throws: WindowPromptError.unknownChoice) {
            try probe.validate(#"["act","\#(ticket)",4,"replace","\#(phrase)"]"#)
        }
        let exact = try act(probe)
        let prose = "Here is the step: \(exact)"
        #expect(throws: WindowPromptError.invalidResponse) { try probe.validate(prose) }
    }

    @Test func errorsRepeatNothingFromTheReply() throws {
        let probe = try PlanProbe()
        let marker = "PRIVATE-REPLY"
        let ticket = try ticketValue(probe)
        let replies = [
            try act(probe, text: marker),
            try act(probe, verb: marker),
            #"["stop","\#(ticket)","\#(marker)"]"#,
            #"["stop","\#(marker)","\#(marker)"]"#,
            marker,
        ]
        for reply in replies {
            do {
                try probe.validate(reply)
                Issue.record("The reply was accepted.")
            } catch {
                #expect(!String(reflecting: error).contains(marker))
                #expect(!error.localizedDescription.contains(marker))
            }
        }
    }
}
