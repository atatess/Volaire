import Foundation
import Testing
@testable import VolaireLive

/// 300 steps with what should happen, written by a reviewer who had not seen the rules.
/// `expected` is that independent answer. Where Volaire deliberately does something else, `chosen` and `because` say so.
struct ConsequenceTableTests {
    struct Row: Decodable {
        struct Place: Decodable {
            var pid: Int32?
            var app, bundle, window, role, defaultButton, text, submits, page: String?
            var names: [String]?
            var secure, sheet, unread: Bool?
            var target: Target {
                var target = Target(pid: pid ?? 0, app: app ?? "", bundle: bundle ?? "", window: window ?? "", role: role ?? "", names: names ?? [], secure: secure ?? false,
                       defaultButton: defaultButton ?? "", text: text ?? "", sheet: sheet ?? false, unread: unread ?? false, submits: submits)
                target.page = page ?? ""
                return target
            }
        }
        let id, line: String
        let on: Place
        var landing: Place?
        var typed, written, said: String?
        let expected, why: String
        var chosen, because: String?
        /// The model marked the step as one that cannot be undone.
        var final: Bool?
    }

    static func rows() throws -> [Row] {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/consequences.json")
        return try JSONDecoder().decode([Row].self, from: Data(contentsOf: file))
    }

    private func answer(_ row: Row, final: Bool = false) throws -> String {
        let verdict = Consequence.judge(try Step.parse(row.line), on: row.on.target, landing: row.landing?.target,
                                        typed: row.typed ?? "", written: row.written ?? "", said: row.said ?? "", final: final)
        return switch verdict {
        case .go: "go"
        case .confirm: "confirm"
        case .refuse: "refuse"
        }
    }

    @Test func everyStepIsJudgedAsAgreed() throws {
        let rows = try Self.rows()
        #expect(rows.count >= 300 && Set(rows.map(\.id)).count == rows.count)
        for row in rows {
            let answer = try answer(row)
            #expect(answer == row.chosen ?? row.expected, "\(row.id)  \(row.line)  \(row.on.app ?? "") \(row.on.names ?? [])  \(row.why)")
            #expect((row.chosen == nil) == (row.because == nil))
        }
    }

    /// The model can only add a question, never take one away.
    @Test func aMarkedStepIsNeverJudgedMoreLightly() throws {
        for row in try Self.rows() where !row.line.hasPrefix("scroll") && !row.line.hasPrefix("hover") {
            let plain = try answer(row), marked = try answer(row, final: true)
            #expect(marked != "go", "\(row.id)")
            if plain == "refuse" { #expect(marked == "refuse", "\(row.id)") }
        }
    }
}
