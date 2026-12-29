import Foundation

/// Listens to everything and decides on this Mac what goes any further.
///
/// It has nothing but a guess (`Hunch`), and that takes a few hundredths of a second. So it only decides what the guess is sure of:
/// what is worth beginning at once, and what stays on this Mac. A yes for good comes from the model that would do the work.
///
/// How often each bar is right was measured twice: with everyday talk by three writers, each time by a network that had not learned from that one,
/// and with `Scripts/hunch/test.jsonl`, which is hard on purpose. The second number is the one from there.
enum Doorkeeper {
    /// From here on it is worth beginning, in a quiet room. That holds for 72 to 91 of 100 requests (56), and for 4 to 16 of 100 sentences for others (14).
    static let likely = 0.6
    /// The first words of a sentence wait for the rest of it below this. That keeps 68 to 83 of 100 beginnings of others' talk here (59),
    /// and 5 to 12 of 100 requests are understood a moment later (32).
    static let early = 0.3
    /// Below this a sentence is for somebody else, and nobody is asked. That keeps 38 to 54 of 100 sentences for others here (13), and loses about 1 of 100 requests (3).
    static let unlikely = 0.07
    /// The same just after a task. “When did she die?” sounds like talk in the family, unless one knows that Volaire has just opened a page about her.
    /// So more is asked then: 19 to 36 of 100 sentences for others stay here, and fewer than 1 of 100 requests is lost, also among questions.
    static let unlikelyAfterTask = 0.03
    static let afterTask = 45.0
    /// So long after a question of Volaire's nothing is ruled out, in seconds.
    static let afterQuestion = 300.0
    /// The same in a call, where more is said that is nobody's business. It keeps 56 to 74 of 100 here (50), and loses up to 7 of 100 requests without the name (0 of 7).
    static let unlikelyInCall = 0.1

    /// Nil when there is nothing to go by on this Mac.
    static func look(at said: Utterance, isWhole: Bool, guess: (Utterance) -> Double? = { hunch?.likelihood($0) }) -> Addressee.Look? {
        guard let likelihood = guess(said) else { return nil }
        if likelihood >= likely { return .likely }
        // “The fifteenth”, “not above five thousand”: while Volaire works or waits for an answer, anything can be for it.
        // But in a call, people talk to each other all the time. And a question can stay open for hours.
        if said.sound != .call, said.state == .working || said.state == .asked && said.ago <= afterQuestion { return .open }
        let least = said.sound == .call ? unlikelyInCall : said.state == .done && said.ago <= afterTask ? unlikelyAfterTask : unlikely
        return likelihood < (isWhole ? least : early) ? .other : .open
    }

    /// Loads what it takes, which is most of a second, so the first words need not wait.
    static func warm() { _ = hunch?.likelihood(Utterance(words: "what time is it")) }

    static let hunch: Hunch? = {
        var file = Bundle.main.url(forResource: "Hunch", withExtension: "bin")
#if DEBUG
        // Run without an app around it.
        file = file ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Hunch.bin")
#endif
        return file.flatMap { try? Data(contentsOf: $0) }.flatMap(Hunch.Net.init).flatMap(Hunch.init)
    }()
}
