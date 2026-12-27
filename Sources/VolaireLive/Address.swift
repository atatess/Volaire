import Foundation

/// Whether an address or a search could hand something from the screen to somebody the user never mentioned.
enum Address {
    /// Well-known search pages, where the words in the address are the point.
    private static let searches: [(owner: String, path: String)] = [
        ("google", "/search"), ("google", "/maps"), ("bing", "/search"), ("duckduckgo", "/"), ("youtube", "/results"), ("youtube", "/watch"),
        ("wikipedia", "/w"), ("amazon", "/s"), ("github", "/search"), ("ebay", "/sch"), ("reddit", "/search"), ("x", "/search"),
    ]
    /// These have an address in every country. The rest count only as .com or .org.
    private static let worldwide: Set<String> = ["google", "amazon", "ebay"]
    /// The middle of a country address, as in example.com.tr.
    private static let middles: Set<String> = ["com", "co", "org", "net", "gov", "edu", "ac", "gen", "bel", "k12", "or", "ne", "go"]

    static func carriesText(_ url: URL, said: String) -> Bool {
        let host = (url.host() ?? "").lowercased()
        let labels = host.split(separator: ".").map(String.init)
        if url.user() != nil || labels.count < 2 || labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return true }
        var query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // A video has a random name.
        if ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(host) { query.removeAll { ["v", "list", "t"].contains($0.name) && ($0.value ?? "").count <= 40 } }
        let fragment = url.fragment()?.removingPercentEncoding ?? "", path = url.path(percentEncoded: false)
        // Someone's address or number never belongs in a link the user did not dictate, whatever the site.
        if (query.flatMap { [$0.name, $0.value ?? ""] } + [fragment]).contains(where: { isPrivate($0, said: said) }) { return true }

        // The part someone registered: in shop.example.com.tr it is `example`.
        let ending = labels.count > 2 && labels[labels.count - 1].count == 2 && middles.contains(labels[labels.count - 2]) ? 2 : 1
        let owner = labels[labels.count - ending - 1], before = labels.dropLast(ending + 1), top = labels.suffix(ending).joined(separator: ".")
        if mentions(said, owner: owner, host: labels.suffix(ending + 1).joined(separator: ".")) { return false }
        let known = (["com", "org"].contains(top) || (worldwide.contains(owner) && isCountry(top)))
            && (before.isEmpty || (before.count == 1 && before[0].count <= 3) || before == ["maps"])
        if known, searches.contains(where: { $0.owner == owner && path.hasPrefix($0.path) }) { return false }

        // Nobody mentioned this site, so a number in its address may be one from the screen.
        let spoken = Wording.fold(said), names: [String] = Array(before) + path.components(separatedBy: "/")
        let numbers = names.contains { part in
            let runs = part.split(whereSeparator: { !$0.isNumber && $0 != "-" })
            return runs.contains { $0.filter(\.isNumber).count >= 5 } && !spoken.contains(Wording.fold(part))
        }
        if numbers || host.count > 45 || path.count > 80 || path.split(separator: "/").contains(where: { isPrivate(String($0), said: said, digits: 10) }) { return true }
        if before.contains(where: { $0.contains("-") || $0.count > 15 }) { return true }
        // A place on the page, a page number and the user's own words say nothing new.
        if fragment.count > 60 || fragment.contains("=") || (!fragment.isEmpty && fragment.contains(where: \.isWhitespace)) { return true }
        if !fragment.isEmpty, query.isEmpty, path.count < 2 { return true }
        return query.contains { !isPlain($0.value ?? $0.name, said: said) }
    }

    /// An email address, a long number or an account code that the user did not say.
    static func isPrivate(_ text: String, said: String, digits: Int = 9) -> Bool {
        // In an address a plus is a space, and years in a row are no telephone number.
        let text = (text.removingPercentEncoding ?? text).replacingOccurrences(of: "+", with: " ")
        guard text.contains(where: \.isNumber) || text.contains("@") else { return false }
        let spoken = Wording.fold(said).filter { !$0.isWhitespace }
        for word in text.split(whereSeparator: { $0.isWhitespace || $0 == "&" || $0 == "=" }).map({ Wording.fold(String($0)) }) where !spoken.contains(word) {
            if let at = word.firstIndex(of: "@"), at != word.startIndex, word[at...].contains(".") { return true }
            if word.filter(\.isNumber).count >= digits { return true }
            if digits < 10, word.contains(where: \.isLetter), word.split(whereSeparator: { !$0.isNumber }).contains(where: { $0.count >= 5 }) { return true }
        }
        // A telephone number or an account can be written in groups, and is often searched for in quotes.
        // Years, dates and nothing but round prices next to each other are none.
        let plain = spoken.filter(\.isNumber)
        var run = "", others = 0, isRound = true
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "&" || $0 == "=" }).map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
        for word in words + ["end"] {
            if word.allSatisfy({ $0.isNumber || "()-".contains($0) }) {
                let number = word.filter(\.isNumber)
                let isDate = word.wholeMatch(of: #/(19|20)\d\d(-(\d\d?-\d\d|(19|20)?\d\d))?|\d\d?-\d\d?-(19|20)\d\d/#) != nil
                run += number
                if !isDate {
                    others += number.count
                    isRound = isRound && number.wholeMatch(of: #/\d{1,3}(000)+|\d{2,3}00+/#) != nil && number.count > 4
                }
                continue
            }
            if others >= digits && !isRound || Wording.isCardNumber(run), !plain.contains(run) { return true }
            (run, others, isRound) = ("", 0, true)
        }
        return false
    }

    private static func isPlain(_ value: String, said: String) -> Bool {
        if value.count <= 4, value.allSatisfy(\.isNumber) { return true }
        let spoken = Set(Wording.words(said)), words = Wording.words(value)
        return !words.isEmpty && words.allSatisfy(spoken.contains)
    }

    /// The user named this site, as "opentable" or "opentable.com", and not a different one with the same first word.
    private static func mentions(_ said: String, owner: String, host: String) -> Bool {
        let said = Wording.fold(said).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // In ada@gmail.com nobody asked for a site.
        if stands(Wording.fold(host), in: said, after: "@") { return true }
        let name = Wording.fold(owner), ending = host.dropFirst(owner.count + 1)
        // A bare name means the usual address. Anyone can register the same word under .xyz.
        let usual = ["com", "org", "net"].contains(ending) || isCountry(String(ending))
        return usual && name.count > 1 && !everyday.contains(name) && stands(name, in: said, after: "@.")
    }

    /// `tr` and `com.tr`, but not the ones that are sold to everybody.
    private static func isCountry(_ ending: String) -> Bool {
        ending.contains(".") || (ending.count == 2 && !["io", "co", "ai", "me", "cc", "gg", "tv", "ly", "to"].contains(ending))
    }

    /// Whether `word` stands on its own in `text`, and not directly behind one of `barred`.
    private static func stands(_ word: String, in text: String, after barred: String) -> Bool {
        var rest = text[...]
        while let found = rest.range(of: word) {
            let after = text[found.upperBound...], before = text[..<found.lowerBound].last ?? " "
            let next = after.first ?? " ", second = after.dropFirst().first ?? " "
            let ends = !(next.isLetter || next.isNumber || next == "-" || next == "@") && !(next == "." && (second.isLetter || second.isNumber))
            if ends, !(before.isLetter || before.isNumber || before == "-" || barred.contains(before)) { return true }
            rest = rest[found.upperBound...]
        }
        return false
    }

    /// A request often holds these words without meaning a site.
    private static let everyday: Set<String> = ["invoice", "report", "reports", "document", "form", "table", "note", "notes", "order", "message", "email", "mail", "page",
                                                "site", "customer", "account", "file", "files", "photo", "photos", "list", "price", "prices", "summary", "data", "send", "open",
                                                "book", "calendar", "news", "weather", "map", "maps", "music", "search", "shop", "ticket", "tickets", "flight", "flights", "hotel", "hotels"]
}
