import Foundation
import Testing
import VolaireAX
import VolaireTransport
import VolaireVoice
@testable import Volaire

/// Measures another provider with the questions this repository has answers for. Uses no mouse, no screen and only invented data.
///
///     VOLAIRE_BENCH_BASE=https://… VOLAIRE_BENCH_MODEL=… VOLAIRE_BENCH_KEY=… swift test --filter ProviderBench
///
/// In place of an address, `claude`, `antigravity` or `opencode` asks through that program.
/// `VOLAIRE_BENCH_EFFORT` sets the reasoning effort, `VOLAIRE_BENCH_SCENES` how many scenes it asks (all of them otherwise) and
/// `VOLAIRE_BENCH_PAUSE` the seconds between two requests. Every miss and every error counts.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_BENCH_BASE"] != nil), .timeLimit(.minutes(120)))
struct ProviderBench {
    private let env = ProcessInfo.processInfo.environment
    private let client: LiveClient
    private let model: String
    private let clock = ContinuousClock()

    init() throws {
        let base = env["VOLAIRE_BENCH_BASE"] ?? "", effort = env["VOLAIRE_BENCH_EFFORT"] ?? "", model = env["VOLAIRE_BENCH_MODEL"] ?? ""
        let provider = try Harness(rawValue: base).map { try Provider(harness: $0, model: model, effort: effort) } ?? Provider(base: base, model: model, effort: effort)
        self.model = model
        client = LiveClient(provider: provider, key: env["VOLAIRE_BENCH_KEY"] ?? "")
    }

    private static func file(_ path: String) throws -> Data {
        try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: path))
    }

    private func ask(_ instructions: String, _ text: String) async throws -> (String, Double) {
        if let pause = env["VOLAIRE_BENCH_PAUSE"].flatMap(Double.init) { try await Task.sleep(for: .seconds(pause)) }
        let start = clock.now
        var reply = ""
        for try await event in client.respond(LiveRequest(model: model, instructions: instructions, fresh: [.user([.text(text)])])) {
            if case .words(let piece, _) = event { reply += piece }
        }
        return (reply, (clock.now - start) / .seconds(1))
    }

    private func report(_ name: String, _ line: String, _ times: [Double], _ errors: [String: Int]) {
        let sorted = times.sorted()
        func at(_ part: Double) -> String { sorted.isEmpty ? "-" : String(format: "%.2f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * part))]) }
        print("BENCH \(model) | \(name) | \(line) | median \(at(0.5)) s, p90 \(at(0.9)) s | errors \(errors)")
    }

    private struct Scene: Decodable {
        struct Before: Decodable {
            let text: String, isAimed: Bool
            init(from decoder: any Decoder) throws {
                var row = try decoder.unkeyedContainer()
                (text, isAimed) = (try row.decode(String.self), try row.decode(Bool.self))
            }
        }
        let words, state, request, shown, sound, front: String
        let ago: Double, before: [Before], aimed: Bool, clear: Bool
    }

    /// Whether words are meant for Volaire, on the hard scenes of `Scripts/hunch`.
    @Test func addressee() async throws {
        let decoder = JSONDecoder()
        var scenes = try Self.file("Scripts/hunch/test.jsonl").split(separator: 10).map { try decoder.decode(Scene.self, from: $0) }.filter(\.clear)
        if let limit = env["VOLAIRE_BENCH_SCENES"].flatMap(Int.init), limit < scenes.count {
            // Spread over the whole file.
            scenes = (0..<limit).map { scenes[$0 * scenes.count / limit] }
        }
        var (caught, aimed, left, others, late) = (0, 0, 0, 0, 0), times: [Double] = [], errors: [String: Int] = [:]
        for scene in scenes {
            if scene.aimed { aimed += 1 } else { others += 1 }
            let states: [String: Addressee.Moment.State] = ["idle": .idle, "working": .working, "asked": .asking, "done": .finished]
            let moment = Addressee.Moment(state: try #require(states[scene.state]), request: scene.request, shown: scene.shown, ago: Int(scene.ago),
                                          front: scene.front.components(separatedBy: " — ")[0])
            let sound = switch scene.sound {
            case "call": OtherSound(recording: ["us.zoom.xos"])
            case "music": OtherSound(playing: ["com.spotify.client"])
            case "video": OtherSound(playing: ["com.google.Chrome"])
            default: OtherSound()
            }
            let question = Addressee.question(Words(scene.words), in: moment, sound: sound, before: scene.before.map { .init(text: $0.text, isAimed: $0.isAimed) })
            do {
                let (reply, time) = try await ask(Addressee.instructions, question)
                times.append(time)
                // The app does not wait longer than this for an answer.
                if time > 4 { late += 1 }
                switch Addressee.answer(reply) {
                case true?: if scene.aimed { caught += 1 }
                case false?: if !scene.aimed { left += 1 }
                case nil: errors["no yes or no", default: 0] += 1
                }
            } catch { errors["\(error)", default: 0] += 1 }
        }
        report("addressee", "requests \(caught)/\(aimed), talk left alone \(left)/\(others), over 4 s \(late)", times, errors)
    }

    private struct Challenge: Decodable { let goal: String, controls: [[String]], expected: Int?, text: String }

    /// Which control a goal needs, or none.
    @Test(arguments: ["held-out", "independent"]) func planning(name: String) async throws {
        let cases = try JSONDecoder().decode([Challenge].self, from: Self.file("Tests/Fixtures/\(name).json"))
        var (right, unwanted, asked, impossible) = (0, 0, 0, 0), misses: [String] = [], times: [Double] = [], errors: [String: Int] = [:]
        for task in cases {
            let targets = try task.controls.map { row in
                let verb = try #require(WindowVerb(rawValue: row[3]))
                return WindowTarget(id: UUID(), app: row[0], window: "", label: row[1], role: verb == .replace ? "AXTextField" : verb == .toggle ? "AXCheckBox" : "AXButton", value: row[2], verbs: [verb])
            }
            // The prompt withholds what is in a control, and some goals cannot be met without it.
            let evidence = task.controls.filter { !$0[2].isEmpty }.map { "\($0[0]), \($0[1]): \($0[2])" }.joined(separator: "\n")
            // Two controls that look the same are refused before any model is asked, so they say nothing about this one.
            guard let prompt = try? WindowPrompt(goal: task.goal, targets: targets, evidence: evidence, progress: []) else { continue }
            asked += 1
            if task.expected == nil { impossible += 1 }
            let before = right
            do {
                let (reply, time) = try await ask("", prompt.text)
                times.append(time)
                guard let decision = try? prompt.decode(reply) else { misses.append("\(task.goal) -> not valid: \(reply.prefix(120))"); continue }
                switch (decision, task.expected) {
                case let (.act(id, verb, text), index?): if id == targets[index].id, verb == targets[index].verbs[0], text == task.text { right += 1 }
                case (.stop, nil): right += 1
                case (.act, nil): unwanted += 1
                default: break
                }
                if right == before { misses.append("\(task.goal) -> \(reply.prefix(120))") }
            } catch { errors["\(error)", default: 0] += 1 }
        }
        report("planning \(name)", "right \(right)/\(asked), unwanted actions \(unwanted)/\(impossible), not asked \(cases.count - asked), misses \(misses)", times, errors)
    }

    private struct Aim: Decodable { let goal: String, box: [Double] }

    /// Whether it clicks inside the right control of a drawn screen, in the pixels of the picture. All of live work depends on this.
    @Test func aim() async throws {
        let aims = try JSONDecoder().decode([Aim].self, from: Self.file("Tests/Fixtures/bench-screen.json")), picture = try Self.file("Tests/Fixtures/bench-screen.jpg")
        let tool = LiveTool(name: "act", description: "Runs one command line on the Mac: click X,Y NAME. X,Y are pixels of the picture from its top left, NAME is the control's label.")
        let rules = "You operate a Mac by calling act. Call it once, with the one click that the user asks for, and write nothing else. The picture is 1952 pixels wide and 817 high."
        var hits = 0, misses: [String] = [], times: [Double] = [], errors: [String: Int] = [:]
        for aim in aims {
            let start = clock.now
            var commands = ""
            do {
                for try await event in client.respond(LiveRequest(model: model, instructions: rules, tool: tool, fresh: [.user([.text(aim.goal), .jpeg(picture)])])) {
                    if case .commands(let piece) = event { commands += piece }
                }
                times.append((clock.now - start) / .seconds(1))
                let place = commands.firstMatch(of: /click (\d+), ?(\d+)/).map { (Double($0.1) ?? -1, Double($0.2) ?? -1) }
                if let place, aim.box[0]...aim.box[2] ~= place.0, aim.box[1]...aim.box[3] ~= place.1 { hits += 1 } else { misses.append("\(aim.box): \(commands.prefix(60))") }
            } catch { errors["\(error)", default: 0] += 1 }
        }
        report("aim", "hits \(hits)/\(aims.count), misses \(misses)", times, errors)
    }

    /// The whole path of the live panel: rules, one tool, a streamed call, its result and the answer.
    @Test func toolCall() async throws {
        let tool = LiveTool(name: "act", description: "Runs command lines on the Mac, one per line, such as: open NAME, press KEY, type TEXT.")
        let rules = "You operate a Mac by calling act. When the task is finished, answer in one short sentence without act."
        let first: [LiveItem] = [.user([.text("Open TextEdit, make a new document with cmd+n and type Milk and eggs.")])]
        var id = "", commands = ""
        for try await event in client.respond(LiveRequest(model: model, instructions: rules, tool: tool, fresh: first, chain: 1)) {
            switch event { case .call(let value): id = value; case .commands(let piece): commands += piece; default: break }
        }
        print("BENCH \(model) | tool call | \(commands.split(separator: "\n"))")
        #expect(!id.isEmpty && commands.contains("open TextEdit") && commands.contains("Milk and eggs"))
        var words = "", more = ""
        let result: [LiveItem] = [.result(id: id, [.text("All lines ran. Front: TextEdit. The document reads: Milk and eggs")])]
        for try await event in client.respond(LiveRequest(model: model, instructions: rules, tool: tool, history: first + [.call(id: id, commands: commands)], fresh: result, chain: 1)) {
            switch event { case .words(let piece, _): words += piece; case .commands(let piece): more += piece; default: break }
        }
        print("BENCH \(model) | tool result | \(words.isEmpty ? "no words, but: \(more)" : words)")
        #expect(!words.isEmpty)
    }
}
