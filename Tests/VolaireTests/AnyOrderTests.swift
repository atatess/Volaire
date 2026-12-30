import Foundation
import Testing
import os
@testable import Volaire
import VolaireVoice

/// Sentences overlap, looks and answers come back in any order, calls and tasks begin and end in between.
/// So all of it happens here by chance, thousands of times, and what leaves this Mac is compared with the rules.
@MainActor @Suite(.timeLimit(.minutes(5))) struct AnyOrderTests {
    private struct Chance: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func happens(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    }

    /// What somebody says, for Volaire or not.
    private final class Said {
        let number: Int, isForVolaire: Bool, isNamed: Bool, began = Date()
        var words: [String], hasYes = false
        /// Words about which no answer came.
        var unanswered: Set<String> = []
        var text: String { words.joined(separator: " ") }
        /// It was said while a task ran that the user wants, and that task still runs. Before it is known whether they want it, only that it ran.
        var isCorrection = false, follows = false
        /// It has come to its end.
        var hasEnded = false
        /// This Mac took some of it for a request, or a call was on at some time.
        var isLikely = false, wasInCall = false
        /// Somebody said “stop” after it.
        var isDropped = false
        /// It came after the shortcut, or after a question from Volaire that is still open.
        var isInvited = false, isAnswer = false
        /// The model had said yes to some of it before it came to its end.
        var hadYes = false
        init(_ number: Int, _ isForVolaire: Bool, isNamed: Bool = false) { (self.number, self.isForVolaire, self.isNamed, words) = (number, isForVolaire, isNamed, (isNamed ? ["Volaire,"] : []) + ["s\(number)"]) }
    }

    /// Volaire at work, and everything the rules need to know.
    @MainActor private final class World {
        let sound = OSAllocatedUnfairLock(initialState: OtherSound()), voice: Voice
        var chance: Chance, sentences: [Said] = [], log: [String] = [], faults: [String] = []
        /// Whether a call was on when these words were said, and what this Mac did not rule out, also under the stricter bar of a call.
        var saidInCall: [String: Bool] = [:], cleared: Set<String> = [], clearedInCall: Set<String> = []
        /// Volaire works, and because of which sentence, as long as that is not over.
        var works = false, isWanted = false, cause: Int?, begun = 0, stops = 0, ended: Set<String> = []
        var looks: [() -> Void] = [], answers: [() -> Void] = []
        /// Volaire has asked something, and the shortcut was pressed for the next request. Whoever goes on speaking has pressed it for this one.
        var isAsking = false, isInvited = false, isUsed = false, length = 0
        /// One of its steps waits for a yes.
        var waits = false
        /// What the model or the session has got. Nothing else may be told later as something that was heard before.
        var told: Set<String> = ["Stop"]
        /// How many sentences had begun to be passed on when the task began.
        var begunBefore = 0

        init(_ seed: UInt64) {
            chance = Chance(state: seed)
            let sound = sound
            voice = Voice(defaults: Slate(), othersSound: { sound.withLock { $0 } }, reader: { nil }) { throw VoiceIssue.microphone }
            voice.heard = { [weak self] in self?.heard($0) }
            voice.meant = { [weak self] in
                guard let self, works else { return }
                isWanted = true
                // What was said behind it has been said during its task, also when that only begins with this yes.
                let known = sentences.last { $0.began <= voice.began }?.number ?? 0
                for said in open where !said.follows && !said.isCorrection && said.number > known { said.isCorrection = true }
                for said in open where said.follows { (said.follows, said.isCorrection) = (false, true) }
            }
            voice.look = { [weak self] words, sound, _, isWhole in
                guard let self else { return Task { nil } }
                guard let said = sentence(words.text) else { return Task { .likely } }
                let text = words.text, isCall = !sound.recording.isEmpty
                // In a sentence that has work of its own, the session tells what was before it.
                let state: Utterance.State = isAsking || waits ? .asked : works && cause == nil ? .working : .idle
                let look = Doorkeeper.look(at: Utterance(words: text, state: state, sound: isCall ? .call : sound.isQuiet ? .quiet : .music), isWhole: isWhole) { _ in Self.likelihood(text, said.isForVolaire) }
                let isLate = chance.happens(0.5)
                return Task {
                    if isLate { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in self.looks.append { done.resume() } } }
                    if look == .likely { said.isLikely = true }
                    if look != .other {
                        self.cleared.insert(text)
                        if isCall { self.clearedInCall.insert(text) }
                    }
                    return look
                }
            }
            voice.judge = { [weak self] words, _, before in
                guard let self else { return Task { nil } }
                for line in before where !line.text.isEmpty && !told.contains(line.text) { faults.append("told of “\(line.text)”") }
                told.insert(words.text)
                guard let said = sentence(words.text) else { return Task { true } }
                let text = words.text
                log.append("asks \(text)")
                if !mayGo(text, said, isQuestion: true) { faults.append("asked about “\(text)”") }
                let isLost = chance.happens(0.05)
                return Task {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in self.answers.append { done.resume() } }
                    self.log.append("answer to \(text): \(isLost ? "none" : "\(said.isForVolaire)")")
                    if isLost { said.unanswered.insert(text) } else if said.isForVolaire { said.hasYes = true }
                    return isLost ? nil : said.isForVolaire
                }
            }
            voice.hear(.ready)
            if chance.happens(0.3) { voice.rest(after: 60) }
        }

        /// The same words always get the same guess. Most requests sound like one, and talk between people can too.
        static func likelihood(_ text: String, _ isForVolaire: Bool) -> Double {
            let part = Double(text.utf8.reduce(UInt64(5381)) { $0 &* 33 ^ UInt64($1) } % 1000) / 1000
            return isForVolaire ? part < 0.2 ? part / 4 : part : part < 0.6 ? part / 20 : part
        }

        func sentence(_ text: String) -> Said? { text.split(separator: " ").first { $0.hasPrefix("s") }.flatMap { word in sentences.first { "s\($0.number)" == word } } }
        /// What has not come to its end yet.
        private var open: [Said] { sentences.filter { !ended.contains($0.text) } }

        /// The rules. While Volaire works on something the user wants, all of it can be a correction, but not in a call.
        private func mayGo(_ text: String, _ said: Said, isQuestion: Bool) -> Bool {
            if said.isDropped { return false }
            if said.hasYes || said.isInvited { return true }
            // During a task that these words have not begun themselves, once somebody has said something else before them. All of this takes less than a minute.
            if !isQuestion, works, begun > begunBefore, !said.isNamed, sentences.contains(where: { $0.number < said.number && $0.hasEnded && !$0.isDropped && !ended.contains($0.text) }) { return false }
            if saidInCall[text] ?? false { return isQuestion && (said.isNamed || clearedInCall.contains(text)) }
            return isQuestion ? said.isNamed || works && isWanted || cleared.contains(text) : said.isNamed || works && isWanted || cleared.contains(text)
        }

        /// Whether nothing on this Mac may rule it out. An answer that never comes is nobody's fault.
        func hasToCome(_ said: Said, _ text: String) -> Bool {
            !said.isDropped && (said.isInvited || said.isForVolaire && !said.unanswered.contains(text)) && (said.isInvited || said.isNamed || said.hadYes || (said.isCorrection || said.isAnswer) && !said.wasInCall || Self.likelihood(text, true) >= Doorkeeper.unlikelyInCall)
        }

        private func heard(_ event: Heard) {
            log.append("heard \(event)".replacingOccurrences(of: "VolaireVoice.", with: ""))
            switch event {
            case .began: begun += 1
            case .words(let text): went(text)
            case .paused(let words): went(words.text)
            case .ended(let words):
                went(LiveSession.isStop(words, after: []) ? "Stop" : words.text)
                if let said = sentence(words.text), !said.isForVolaire, !said.isInvited, !said.unanswered.contains(words.text) { faults.append("took “\(words.text)”") }
                ended.insert(words.text)
                (isWanted, cause) = (true, nil)
            case .nothing:
                // As in the session: words that were taken back end only the work they have started.
                if works, cause == begun { finish(led: false) }
            default: break
            }
        }

        private func went(_ text: String) {
            if text == "Stop" {
                stops += 1
                for said in open { said.isDropped = true }
                return finish(led: true)
            }
            told.insert(text)
            if let said = sentence(text), !mayGo(text, said, isQuestion: false) { faults.append("passed on “\(text)”") }
            if works, waits { wait(false) }
            guard !works else { return }
            (works, isWanted, cause) = (true, voice.isMeant, begun)
            stopAsking()
            begunBefore = begun
            voice.stay()
        }

        private func stopAsking() {
            isAsking = false
            for said in open { said.isAnswer = false }
        }

        /// It is about to send something, or that is decided.
        func wait(_ on: Bool) {
            waits = on
            log.append(on ? "a step waits for a yes" : "the step is decided")
            if on { voice.rest(after: 60) } else { voice.stay() }
        }

        func press() {
            log.append("presses the shortcut")
            (isInvited, isUsed, voice.addressed) = (true, false, Date() + 10)
        }

        func finish(led: Bool, asking: Bool = false) {
            guard works else { return }
            waits = false
            log.append(asking ? "asks the user" : led ? "work is done" : "work is taken back")
            (works, isWanted, cause, isAsking) = (false, false, nil, asking)
            for said in open { (said.isCorrection, said.follows) = (false, false) }
            voice.workEnded(asking: asking, led: led)
        }

        func type() {
            log.append("typed a task")
            (works, isWanted, cause) = (true, true, nil)
            stopAsking()
            begunBefore = begun
            voice.stay()
        }

        func hear(_ event: Heard, _ text: String = "") {
            log.append("says \(event)".replacingOccurrences(of: "VolaireVoice.", with: ""))
            // At the end the same words come once more, and a call can have begun by then.
            if !text.isEmpty, saidInCall[text] == nil { saidInCall[text] = !sound.withLock { $0.recording.isEmpty } }
            let count = text.split(separator: " ").count
            switch event {
            case .began: (isUsed, length) = (isInvited, 0)
            case .words: if count > length { isUsed = isInvited }
            // The shortcut covers one request.
            case .ended:
                if isUsed { isInvited = false }
                sentence(text)?.hasEnded = true
            default: break
            }
            if count > 0 { length = count }
            voice.hear(event)
        }

        func settle(_ turns: Int = 12) async { for _ in 0..<turns { await Task.yield() } }

        /// Something that is on its way arrives, not always in order.
        func arrive() async {
            if !looks.isEmpty, chance.happens(0.6) { looks.remove(at: Int.random(in: 0..<looks.count, using: &chance))() } else if !answers.isEmpty { answers.remove(at: Int.random(in: 0..<answers.count, using: &chance))() }
            await settle(Int.random(in: 0...12, using: &chance))
        }

        /// Until nothing is on its way any more. An answer can lead to the next question.
        func rest() async {
            for _ in 0..<1000 {
                await settle(40)
                guard !looks.isEmpty || !answers.isEmpty else { return }
                await arrive()
            }
            faults.append("never came to rest")
        }

        func happen() async {
            if chance.happens(0.45) { await arrive() }
            if chance.happens(0.06) {
                let next = [OtherSound(), OtherSound(), OtherSound(playing: ["com.spotify.client"]), OtherSound(recording: ["us.zoom.xos"])].randomElement(using: &chance)!
                log.append(next.isQuiet ? "it is quiet" : next.recording.isEmpty ? "music" : "a call")
                sound.withLock { $0 = next }
                if !next.recording.isEmpty { for said in open { said.wasInCall = true } }
            }
            if chance.happens(0.04) { finish(led: true, asking: chance.happens(0.3)) }
            if chance.happens(0.03), !works { type() }
            if works, chance.happens(0.08) { wait(!waits) }
        }

        func begin(_ said: Said) {
            sentences.append(said)
            (said.isCorrection, said.follows, said.wasInCall) = (works && isWanted, works && !isWanted, !sound.withLock { $0.recording.isEmpty })
            (said.isInvited, said.isAnswer) = (isInvited, isAsking)
            hear(.began)
        }

        /// It counts whatever else is going on, and nothing that was said before it does any more.
        func stop() {
            let before = stops, worked = works
            hear(.began)
            // Sometimes only the last hearing brings it.
            if chance.happens(0.3) { for event in [Heard.words("Stock"), .paused(Words("Stock")), .ended(Words("Stock", other: "Stop"))] { hear(event, "Stock") } } else {
                for event in [Heard.words("Stop"), .paused(Words("Stop")), .ended(Words("Stop"))] { hear(event, "Stop") }
            }
            if stops == before, worked || open.contains(where: { hasToCome($0, $0.text) }) { faults.append("a stop had to wait") }
        }

        /// Headphones come off, or the shortcut is pressed. What has been said to its end still counts.
        func startAnew() {
            log.append("starts anew")
            voice.close(keepsRequests: true)
            if !works { voice.rest(after: 0) }
            voice.hear(.ready)
        }

        /// One sentence, word by word, with words that change or go away again.
        func talk() async -> (Said, String)? {
            if chance.happens(0.05) { startAnew() }
            if chance.happens(0.05) { stop() }
            if chance.happens(0.05) { press() }
            let said = Said(sentences.count, chance.happens(0.5), isNamed: chance.happens(0.1))
            begin(said)
            for step in 0..<Int.random(in: 2...8, using: &chance) {
                await happen()
                let presses = chance.happens(0.03)
                // What was said before the shortcut and has led to nothing goes away.
                if chance.happens(0.01) || presses && voice.ignores {
                    startAnew()
                    if presses { press() }
                    return nil
                }
                if presses { press() }
                if said.words.count > 3, chance.happens(0.15) { said.words.removeLast() }
                if chance.happens(0.85) { said.words.append("w\(step)\(Int.random(in: 0...9, using: &chance))") }
                if chance.happens(0.2) { hear(.paused(Words(said.text)), said.text) } else { hear(.words(said.text), said.text) }
            }
            if chance.happens(0.1) {
                hear(.nothing)
                return nil
            }
            if said.words.count > 3, chance.happens(0.15) { said.words.removeLast() }
            if chance.happens(0.8) { hear(.paused(Words(said.text)), said.text) }
            await happen()
            if chance.happens(0.03), !voice.ignores { press() }
            if said.hasYes {
                // Until it has got through to everybody.
                await settle(40)
                said.hadYes = true
            }
            hear(.ended(Words(said.text)), said.text)
            return (said, said.text)
        }
    }

    /// `VOLAIRE_ORDERS=1000-5000` tries other ones.
    private nonisolated static let seeds: Range<Int> = {
        let all = (ProcessInfo.processInfo.environment["VOLAIRE_ORDERS"] ?? "0-1000").split(separator: "-").compactMap { Int($0) }
        return all[0]..<all[1]
    }()

    @Test func whateverHappensInWhicheverOrderTheRulesHold() async throws {
        var requests = 0, others = 0, failed = 0
        for seed in Self.seeds where failed < 3 {
            await Task.yield()
            let world = World(UInt64(seed))
            var expected: [(Said, String)] = []
            for _ in 0..<Int.random(in: 1...4, using: &world.chance) {
                if let one = await world.talk() { expected.append(one) }
            }
            // Everything arrives in the end, and then it is quiet and nothing runs.
            await world.rest()
            for (said, text) in expected where world.hasToCome(said, text) {
                requests += 1
                if !world.ended.contains(text) { world.faults.append("lost “\(text)”") }
            }
            others += expected.count { !$0.0.isForVolaire }
            world.finish(led: true)
            (world.isAsking, world.isInvited, world.voice.addressed) = (false, false, .distantPast)
            world.sound.withLock { $0 = OtherSound() }
            world.log.append("--- afterwards")
            // Nothing is left open. What this Mac rules out stays here, and the next request gets through.
            for isForVolaire in [false, true] {
                let said = Said(world.sentences.count, isForVolaire)
                repeat { said.words = [said.words[0], "then", "x\(Int.random(in: 0...999, using: &world.chance))"] } while isForVolaire ? !world.hasToCome(said, said.text) : World.likelihood(said.text, false) >= Doorkeeper.unlikelyAfterTask
                let before = world.log.count
                world.begin(said)
                for event in [Heard.words(said.text), .paused(Words(said.text)), .ended(Words(said.text))] { world.hear(event, said.text) }
                await world.rest()
                if isForVolaire, !said.unanswered.contains(said.text), !world.ended.contains(said.text) { world.faults.append("lost “\(said.text)” afterwards") }
                if !isForVolaire, world.log[before...].contains(where: { $0.hasPrefix("heard") || $0.hasPrefix("asks") }) { world.faults.append("something came of “\(said.text)” afterwards") }
            }
            if !world.faults.isEmpty { failed += 1 }
            #expect(world.faults.isEmpty, "order \(seed): \(world.faults.joined(separator: ", "))\n\(world.log.joined(separator: "\n"))")
            world.voice.close()
        }
        #expect(failed > 0 || requests > Self.seeds.count / 2 && others > Self.seeds.count / 2)
    }
}
