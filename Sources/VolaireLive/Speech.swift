import Foundation

/// Words that were heard, not typed. Where a second hearing differs, the model sees both.
public struct Spoken: Equatable, Sendable {
    public var text: String
    public var other: String?

    public init(_ text: String, other: String? = nil) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.other = other
    }

    /// `again` when the model knows the first part already.
    func message(again: Bool = false) -> String {
        (again ? "Spoken, now in full: “" : "Spoken: “") + text + "”" + (other.map { " Also heard as: “\($0)”" } ?? "")
    }
    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// How far the user is with what they are saying.
public enum SpeechStage: Equatable, Sendable {
    /// Still speaking. The newest words can change.
    case speaking
    /// Silent for a moment. More can follow.
    case paused
    /// Silent for long enough to have finished.
    case ended
}

/// What the user is saying, until it is certain that they have finished.
struct Speech {
    struct Sent { var words: Spoken, stage: SpeechStage }

    var words: Spoken
    var stage: SpeechStage
    /// What the newest request showed the model of it.
    var sent: Sent?
    /// Requests made while the user was still speaking.
    var guesses = 0
    /// One of them opened something. What to do there takes the whole sentence.
    var hasOpened = false

    /// Whether there is something new to tell the model. The first words are worth a request, because the next one is faster after it.
    /// After that, half a sentence is worth another only when it names something that can be opened.
    var isNews: Bool {
        guard stage == .speaking else { return sent?.words.text != words.text || sent?.stage != stage }
        guard guesses < 2, !hasOpened else { return false }
        guard let sent else { return words.words >= 3 }
        // The newest words still change.
        let sure = words.text.split(whereSeparator: \.isWhitespace).dropLast(2).joined(separator: " ")
        return !Self.places(in: sure).subtracting(Self.places(in: sent.words.text)).isEmpty
    }

    /// The apps and sites that are named in `text`. A wrong one costs a request and nothing else.
    static func places(in text: String) -> Set<String> {
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        var found = Set<String>()
        for (index, word) in words.enumerated() where !word.isEmpty {
            let small = Hands.plain(word)
            if Hands.webAddress(word) != nil || sites.contains(small) { found.insert(small) }
            // “notes” can be anything, “Notes” is most likely the app.
            guard word.first?.isUppercase == true else { continue }
            for count in 1...3 where index + count <= words.count {
                let name = Hands.plain(words[index..<index + count].joined(separator: " "))
                if apps.contains(name) { found.insert(name) }
            }
        }
        return found
    }

    /// Looked up once. An app that is installed later only starts a little later.
    private static let apps = Hands.applicationNames()
    private static let sites: Set<String> = [
        "google", "gmail", "youtube", "github", "twitter", "reddit", "wikipedia", "amazon", "instagram", "facebook", "linkedin", "netflix", "whatsapp",
        "trendyol", "hepsiburada", "sahibinden", "obilet", "yemeksepeti", "getir", "n11", "chatgpt", "airbnb", "booking", "skyscanner",
    ]

    /// Opening an app or the front page of a site changes nothing, and takes the longest. Everything else waits for the whole request.
    static func mayRun(_ step: Step, _ stage: SpeechStage) -> Bool {
        switch step {
        case .wait: true
        case .look, .gather: stage != .speaking
        case .open(let name): opensPlainly(name)
        default: false
        }
    }

    static func opensPlainly(_ name: String) -> Bool {
        guard Hands.split(name).app == nil else { return false }
        if let url = Hands.webAddress(name) {
            return url.path().count < 2 && url.query() == nil && url.fragment() == nil && url.user() == nil && url.port == nil
        }
        // Without a folder and an ending it can only be the name of an app.
        return !name.contains("/") && !name.contains("~") && !name.contains(":") && !Hands.isDocument(name)
    }
}
