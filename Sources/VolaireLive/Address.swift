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

    // MARK: Following a link

    /// Whether following this link most likely shows a page and nothing else. Any address can do something as soon as it is opened,
    /// so one that names a deed, carries a key, leads into a call, to a file or to an unknown place, is not one of these.
    static func onlyShows(_ url: URL) -> Bool { onlyShows(url, depth: 0) }

    private static func onlyShows(_ url: URL, depth: Int) -> Bool {
        // Where a script does the work, there often is a “#” with nothing or a deed behind it. A port or a number is somebody's own machine.
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(), url.user() == nil, url.port == nil, url.fragment().map(isSection) != false,
              host.contains("."), host.contains(where: \.isLetter), !elsewhere.contains(where: { host == $0 || host.hasSuffix("." + $0) }), !joins(host) else { return false }
        guard showsNothingElse(url, depth: depth) else { return false }
        if isKnown(url) { return true }
        var there = Target(app: "Safari", bundle: "com.apple.Safari")
        there.page = Places.address(url)
        guard Places.isQuiet(there), Places.isAssistant(there) || !holdsMessages(host + url.path()), !files.contains(url.pathExtension.lowercased()) else { return false }
        // Many words are the title of what is shown there.
        return url.pathComponents.allSatisfy { let words = parts($0); return words.count > 4 || !words.contains(where: acts) && !joins($0) }
    }

    /// Whether what stands behind the “?” is no more than a search, a page number or a mark of where somebody came from.
    private static func showsNothingElse(_ url: URL, depth: Int) -> Bool {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).allSatisfy { item in
            let name = parts(item.name), value = item.value ?? ""
            // The tenth result is no beginning.
            if ["start", "page", "p", "offset"].contains(item.name.lowercased()), !value.isEmpty, value.allSatisfy(\.isNumber) { return true }
            if name.contains(where: { keys.contains($0) || acts($0) }) || joins(item.name) || ["on", "off"].contains(value.lowercased()) { return false }
            if value.lowercased().hasPrefix("http") || value.hasPrefix("//") { return depth < 2 && URL(string: value.hasPrefix("//") ? "https:" + value : value).map { onlyShows($0, depth: depth + 1) } ?? false }
            let words = parts(value)
            return searching.contains(item.name.lowercased()) || words.count > 4 || !words.contains(where: acts) && !joins(value)
        }
    }

    /// The name of a part of a page, such as `History`.
    private static func isSection(_ name: String) -> Bool {
        let words = parts(name)
        return !words.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || "-_.,%()".contains($0) } && (words.count > 4 || !words.contains(where: acts) && !joins(name))
    }

    /// Whether an address of this form always is one thing to look at: a chat, a video, an article. What a link to it is called is a title then, and can be anything.
    static func isItem(_ url: URL) -> Bool {
        guard onlyShows(url) else { return false }
        if isKnown(url) { return true }
        var there = Target(app: "Safari", bundle: "com.apple.Safari")
        there.page = Places.address(url)
        return Places.isAssistant(there) && url.pathComponents.count > 2
    }

    private static func isKnown(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        let path = url.pathComponents.filter { $0 != "/" }, first = path.first ?? "", second = path.dropFirst().first ?? ""
        func on(_ names: String...) -> Bool { names.contains { host == $0 || host == "www." + $0 || host == "m." + $0 } }
        if on("youtube.com") { return ["watch", "shorts", "playlist", "feed", "results", "channel"].contains(first) || first.hasPrefix("@") }
        if host.hasSuffix(".wikipedia.org") { return path.count == 2 && first == "wiki" && !second.contains(":") }
        if on("news.ycombinator.com") { return path.count < 2 && ["", "item", "news", "newest", "front", "ask", "show", "jobs", "best"].contains(first) }
        if on("reddit.com", "old.reddit.com") { return path.count > 3 && first == "r" && path[2] == "comments" }
        if on("open.spotify.com") { return path.count == 2 && ["track", "album", "artist", "playlist", "episode", "show", "genre"].contains(first) }
        if on("goodreads.com") { return path.count == 3 && first == "book" && second == "show" }
        if on("docs.google.com") { return path.count > 2 && ["document", "spreadsheets", "presentation"].contains(first) && second == "d" && (path.count == 3 || path.count == 4 && ["edit", "view", "preview"].contains(path[3])) }
        if on("notion.so", "notion.com") { return path.count < 3 && path.last?.split(separator: "-").last.map { $0.count == 32 && $0.allSatisfy(\.isHexDigit) } == true }
        if on("stackoverflow.com") { return first == "questions" && !second.isEmpty && second.allSatisfy(\.isNumber) }
        if on("x.com", "twitter.com") { return path.count == 3 && second == "status" }
        // Everything that changes something there is sent, and never just an address.
        if on("github.com") {
            return path.count > 1 && !["login", "logout", "sessions", "join", "signup", "account", "settings", "apps", "marketplace", "organizations", "orgs", "users", "new"].contains(first)
                && (path.count == 2 || ["issues", "pull", "pulls", "actions", "releases", "commit", "commits", "blob", "tree", "wiki", "discussions", "projects", "branches", "tags", "compare", "stargazers", "forks", "labels", "milestones"].contains(path[2]))
                && !path.dropFirst(3).contains { ["new", "edit", "download", "raw", "delete", "logs", "artifacts"].contains($0) }
        }
        return false
    }

    /// Whether this is only another page of the same list.
    static func turnsPage(_ url: URL) -> Bool {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [], path = url.pathComponents.suffix(2)
        func isNumber(_ text: String?) -> Bool { text.map { !$0.isEmpty && $0.count < 6 && $0.allSatisfy(\.isNumber) } ?? false }
        return onlyShows(url) && (query.contains { ["page", "p", "start", "offset", "pg", "sayfa", "seite", "pagina"].contains($0.name.lowercased()) && isNumber($0.value) } || ["page", "sayfa", "seite"].contains(path.first ?? "") && isNumber(path.last))
    }

    /// Whether a part of an address says that messages are there.
    static func holdsMessages(_ page: String) -> Bool { page.split(separator: "/").dropFirst().contains { !Set(parts(String($0))).isDisjoint(with: messages) } }

    /// `AssignIssue.jspa` and `mark-read_all` in words.
    private static func parts(_ text: String) -> [String] {
        Wording.fold(text.replacing(#/([a-z])([A-Z])/#) { "\($0.1) \($0.2)" }).split { !$0.isLetter }.map(String.init)
    }
    private static func acts(_ word: String) -> Bool { deeds.contains(word) || stems.contains(where: word.hasPrefix) }
    /// `LogOff`, `log-off` and `log_off`.
    private static func joins(_ text: String) -> Bool {
        let whole = parts(text).joined()
        return glued.contains(where: whole.contains)
    }
    private static func set(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map { Wording.fold(String($0)) }) }

    /// Calls, chats and short addresses that lead who knows where.
    private static let elsewhere = ["zoom.us", "zoom.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "meet.jit.si", "gotomeeting.com", "goto.com", "chime.aws", "facetime.apple.com",
                                    "wa.me", "chat.whatsapp.com", "skype.com", "t.me", "signal.me", "m.me", "discord.gg", "invite.gg", "t.co", "bit.ly", "tinyurl.com", "goo.gl", "lnkd.in", "ow.ly", "is.gd", "buff.ly", "googleadservices.com", "doubleclick.net"]
    private static let files = set("dmg pkg zip exe msi iso apk app deb rpm gz tgz xz 7z rar jar sh command mobileconfig ics vcf csv xls xlsx doc docx ppt pptx key torrent")
    private static let messages = set("message messages msg inbox dm dms chat chats conversation conversations mesaj mesajlar mesajlarim nachricht nachrichten mensaje mensajes messagerie")
    private static let searching: Set<String> = ["q", "query", "search", "search_query", "keyword", "keywords", "k", "text", "term"]
    /// Whoever has the right one of these may do something.
    private static let keys = set("token tokens auth authkey sig signature nonce wpnonce csrf xsrf hmac key apikey code ticket secret otp password crumb action act do cmd command op operation method choice secim")
    private static let glued = ["logout", "signout", "logoff", "signoff", "unsubscribe", "optout", "delete", "checkout", "addto", "rollback", "oauth", "webhook", "cikisyap"]
    private static let stems = """
        logout signout signoff delet remov cancel confirm approv unapprov reject declin subscrib unsubscrib upvot downvot unvot rsvp invit unfollow purchas donat redeem activat deactivat disabl revok unpublish resend
        assign unassign reassign revert truncat withdraw refund cancell enrol verif validat authoriz disconnect uninstall archiv snooz reschedul reorder resolv escalat impersonat suspend
        onayla iptal silme cikar kaldir gonder sepete satinal odeme tamamla sonlandir vazgec
        loesch losch stornier kuendig kundig bestaetig bestatig bestell entfern abbestell eliminar borrar cancelar confirmar comprar supprim annul achet deconn desabonn resili
        """.split(whereSeparator: \.isWhitespace).map(String.init)
    private static let deeds = set("""
        add buy pay send reply forward share like unlike vote votes join attend follow accept take undo merge close reopen run rerun start stop pause resume reboot restart reload build rebuild deploy trigger replay retry abort kill drop
        empty purge flush clear renew upgrade transfer return apply book reserve sign register mark pin unpin star unstar ban kick mute block report flag create save submit publish enable install update sync import export upload download
        cart basket click redirect redir aclk track call meeting favorite unfavorite wishlist promote demote rotate expire order
        toggle bookmark acknowledge ack auth extend rate thanks move skip nominate endorse switch
        uzat artir azalt degistir kaydol sil ekle katil sepet siparis satin oyla oyver begen takip davet kabul reddet guncelle iade ertele basla durdur baslat cikis
        abmelden kaufen warenkorb zahlung zahlen senden buchen absagen zusagen teilnehmen pagar pedido carrito enviar salir unirse votar payer panier commander envoyer rejoindre voter
        """)

    // MARK: Typed addresses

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
