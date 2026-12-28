import Foundation

/// Words that were heard, not typed. Where a second hearing differs, the model sees both.
public struct Spoken: Equatable, Sendable {
    public var text: String
    public var other: String?
    /// Somebody can tell that they are for Volaire. Until then, nothing that counts comes of them before their end.
    public var isMeant: Bool

    public init(_ text: String, other: String? = nil, isMeant: Bool = false) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.other = other
        self.isMeant = isMeant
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
    /// The words up to the last pause. They are good enough to be told, also when more has followed since.
    var rested: Spoken?
    /// Requests made while the user was still speaking.
    var guesses = 0
    /// What the words name so clearly that it opens without the model, and how much of that has been dealt with. Nothing of it does before
    /// somebody can tell that they are for Volaire: “go to GitHub and then you click on …” can be said to anyone, and what is open stays open.
    var openings: [Opening] = [], opened = 0
    /// They seem to be about to name something of that kind.
    var isNaming = false
    var opening: Opening? { words.isMeant && openings.count > opened ? openings[opened] : nil }
    /// There is no other work, so half a sentence may already start something. Otherwise the work goes on until they pause.
    var isAlone = true

    /// Enough for a long and winding request. Each one costs a little.
    static let mostGuesses = 10

    /// Whether there is something new to tell the model. The first words are worth a request, because the next one is faster after it.
    /// After that, half a sentence is worth another when it goes on for a few words, or names something that can be opened.
    var isNews: Bool {
        guard stage == .speaking else { return sent?.words.text != words.text || sent?.stage != stage }
        if hasRested { return true }
        guard isAlone, guesses < Self.mostGuesses else { return false }
        guard let sent else { return words.words >= 3 && !isNaming }
        // The newest words still change.
        func sure(_ count: Int) -> String { words.text.split(whereSeparator: \.isWhitespace).dropLast(count).joined(separator: " ") }
        return words.words - 1 >= sent.words.words + 4 || !Self.places(in: sure(2)).subtracting(Self.places(in: sent.words.text)).isEmpty
    }

    /// Nobody has told the model yet what was said before the last pause.
    var hasRested: Bool { rested.map { $0.words > sent?.words.words ?? 0 } ?? false }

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
        "trendyol", "hepsiburada", "sahibinden", "obilet", "yemeksepeti", "getir", "n11", "chatgpt", "gemini", "claude", "airbnb", "booking", "skyscanner",
    ]

    /// Looks for what can open at once.
    mutating func look(among apps: [String: String]?) {
        guard let apps, isAlone, stage != .ended, opened < .max else { return (openings, isNaming) = ([], false) }
        openings = Opening.all(in: words.text, isGrowing: stage == .speaking, apps: apps)
        isNaming = stage == .speaking && opened == 0 && (Opening.isComing(in: words.text) || !Opening.all(in: words.text, isGrowing: false, apps: apps).isEmpty)
    }

    // MARK: What may run early

    /// What may run on half a sentence. It changes nothing, or opens what takes the longest. Everything else waits for the whole request.
    /// Nil for a click, because that depends on what it would reach: see `Consequence.isHarmless`.
    static func mayRun(_ step: Step) -> Bool? {
        switch step {
        case .wait, .look, .gather, .scroll, .hover: true
        case .open(let name): opensPlainly(name)
        case let .click(_, button, count, _, held): button == .left && count == 1 && held.isEmpty ? nil : false
        case .draw, .clear, .drag, .type, .press, .menu, .note, .say, .ask, .done: false
        }
    }

    /// An app, or the front page of a site.
    static func opensPlainly(_ name: String) -> Bool {
        let (thing, app) = Hands.split(name)
        // Browsers are made for that. Any other app could take it as a file for somebody.
        if let app, Hands.webAddress(thing) == nil || !browsers.contains(Hands.plain(app)) { return false }
        if let url = Hands.webAddress(thing) {
            return url.path().count < 2 && url.query() == nil && url.fragment() == nil && url.user() == nil && url.port == nil
        }
        // Without a folder and an ending it can only be the name of an app.
        return !name.contains("/") && !name.contains("~") && !name.contains(":") && !Hands.isDocument(name)
    }
    static func isBrowser(_ app: String) -> Bool { browsers.contains(Hands.plain(app)) }
    private static let browsers: Set<String> = ["safari", "google chrome", "chrome", "arc", "dia", "microsoft edge", "edge", "firefox", "brave browser", "brave", "opera", "vivaldi", "chatgpt atlas", "comet", "orion", "duckduckgo"]

    // MARK: New words during the work

    /// What has been said since `old`. All of it when the recogniser has changed its mind about that.
    static func rest(of new: String, after old: String) -> String { tail(of: new, after: old) ?? new }

    /// The same, but nil then. “Then type the title” is not something else to do after “then type the total”.
    static func tail(of new: String, after old: String) -> String? {
        let all = new.split(whereSeparator: \.isWhitespace), before = old.split(whereSeparator: \.isWhitespace)
        func same(_ one: Substring, _ other: Substring) -> Bool { Hands.plain(String(one)).filter { $0.isLetter || $0.isNumber } == Hands.plain(String(other)).filter { $0.isLetter || $0.isNumber } }
        guard all.count >= before.count, zip(all, before).allSatisfy(same) else { return nil }
        return all.dropFirst(before.count).joined(separator: " ")
    }

    private static func plain(_ words: String) -> [String] {
        Wording.fold(words).split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
    private static func has(_ list: [[String]], _ words: [String]) -> Bool {
        list.contains { one in words.indices.contains { words[$0...].starts(with: one) } }
    }
    private static func list(_ text: String) -> [[String]] { text.split { $0 == "|" || $0.isNewline }.map { plain(String($0)) } }

    /// Words with which people hold somebody back. What is under way is let go of, even in the middle of a text, and nothing further starts until it is clear
    /// what they mean. A “no” counts only where people put it when they mean what is happening. A wrong one costs a moment.
    static func halts(_ words: String) -> Bool {
        let words = sober(words)
        // “Göndermesin”, “açmayın”, “yapmayalım”.
        return has(halting, words) || words.count == 1 && alone.contains(words[0]) || has(doubting, Array(words.prefix(3))) || leading.contains { words.starts(with: $0) } || words.contains { word in word.count > 6 && ["mayin", "meyin", "masin", "mesin", "mayalim", "meyelim"].contains(where: word.hasSuffix) }
    }
    /// They name something else than what was said before, as in “the one about the moon, no, about Mars”. What changes nothing can go on until it is clear what.
    static func corrects(_ words: String) -> Bool { let words = sober(words); return has(correcting, words) || has(doubting, words) }
    private static let halting = list("""
        stop|wait|hold on|hold up|hold it|hang on|don't|do not|dont|cancel|never mind|nevermind|pause|leave it|leave that|forget it|forget that|forget about|scratch that|skip that|ignore that|drop it|quit it|abort|careful|oops|whoa
        not yet|not now|not so fast|one second|one sec|one minute|one moment|let me think|a second please|undo that|hang fire|hold your horses|just a second|just a sec|just a moment|just a minute|give me a second|give me a sec|give me a moment|give me a minute
        changed my mind|change my mind|on second thought|take that back|take it back|didn't mean|didn't say|shouldn't do that|easy easy|hey hey|stay there
        dur|durun|durur musun|dursana|durdur|durdurun|bekle|bekleyin|bekler misin|yapma|yapmasana|etme|iptal|vazgeç|vazgeçin|vazgeçtim|vazgeçelim|boşver|boş ver|unut gitsin|dikkat|bırak|bırakın|sakın|yeter|kalsın
        istemiyorum|gerek yok|gerek kalmadı|bir bakayım|bi bakayım|düşüneyim|bi dur|dur bi|bir saniye|bi saniye|bir sn|bir dakika|bi dakika|bir dk|bi dk
        basma|gönderme|yollama|silme|açma|kapatma|tıklama|yazma|dokunma|girme|gitme|alma|ekleme|seçme|paylaşma|atma|oynatma|kaydetme|kaldırma|koyma
        halt|stopp|warte|abbrechen|lass das|lass es|lass mal|moment mal|einen moment|espera|detente|cancela|déjalo|olvídalo|un momento|arrête|attends|annule|laisse tomber|un instant|aspetta|ferma|fermati|lascia stare|un attimo
        """)
    /// These say so only as the first words.
    private static let leading = list("not|moment|enough|that's enough|yok|whoops|quit|do nothing|abbruch|non")
    /// These say so only on their own. “Hold the door” does not.
    private static let alone: Set<String> = ["hold", "leave", "never", "back"]
    private static let doubting = list("""
        no|nope|nah|not that|not this|not the|not there|not right|not it|wrong|undo
        hayır|olmaz|değil|yanlış|yanlışlıkla|nein|nicht|falsch|pas
        """)
    private static let correcting = list("""
        sorry|i mean|i meant|i said|instead|actually|rather|the other one|the other|go back|make that
        pardon|aslında|yani|yerine|diğeri|diğerini|diğer|öbürü|öbürünü|öteki|ötekini|kastettim|kastetmiştim|demek istedim|olacaktı|geri dön|geri al|stattdessen|eigentlich|ich meine|en realidad|quiero decir|plutôt|je veux dire|invece
        """)
    /// “There is no rush” holds nobody back.
    private static let harmless = list("""
        there are no|there is no|there's no|i see no|i have no|no rush|no hurry|no problem|no worries|no idea|no matter|no need to|no longer|not sure|not certain|not only|not just|don't worry|do not worry|don't forget|do not forget|don't know|do not know|don't remember|do not remember|don't care|don't mind
        don't really know|don't really remember|don't think|do not think|don't see|don't have|not a problem|not urgent|not in a hurry|not that it matters|why don't you|why don't we|why not|non stop|nonstop|what's wrong with|something wrong with|wait until|wait till|wait for it to
        mesaj bırak|not bırak|yorum bırak|var mı yok mu|sorun değil|sorun yok|önemli değil|problem değil|problem yok|fikrim yok|değil mi|fark etmez|farketmez|bir dakikalık|acele yok|acelesi yok|unutma|keine eile|kein problem
        """)
    private static func sober(_ words: String) -> [String] {
        var left = plain(words)
        for phrase in harmless { while let start = left.indices.first(where: { left[$0...].starts(with: phrase) }) { left.removeSubrange(start..<start + phrase.count) } }
        return left
    }

    /// Words that go on from what was `told` before, and leave it as it is.
    static func adds(_ words: String, after told: String = "") -> Bool {
        let all = plain(words)
        guard !changes(words), !hangs(told), !comesFirst(all) else { return false }
        guard let start = adding.first(where: { all.starts(with: $0) && all.count > $0.count }) else {
            // “And save it” is something else to do, “and Bob” and “and make it red” belong to what was said before.
            return all.count > 2 && ["and", "ve", "und"].contains(all[0]) && doing.contains(all[1]) && !(shaping.contains(all[1]) && ["it", "them", "this", "that", "onu", "bunu", "es"].contains(all[2]))
        }
        // “After that heading” is a place, and “when you're done with the table” a condition. “After that, close it” is something else to do.
        let next = all.dropFirst(start.count).drop { ["please", "just", "also", "then", "you", "can", "could"].contains($0) }
        guard !following.contains(start) || next.count > 1 && doing.contains(next.first!) else { return false }
        // “Then again …”, “then later” and “sonra bakarız” put it off, and “sonra gönder dersem” depends on something.
        return !["again", "maybe", "later", "tomorrow"].contains(all[start.count]) && !all.contains { word in ["riz", "ruz", "rim", "rum", "rsin", "rsiniz", "rsem", "rsam", "rsen", "rsan", "rse", "rsa"].contains(where: word.hasSuffix) }
    }
    /// “Delete the last line if I …” and “… after you …” are not over, whatever comes next.
    private static func hangs(_ told: String) -> Bool {
        guard let last = plain(told).last else { return false }
        return hanging.contains(last) || ["ince", "inca", "unca", "unce", "madan", "meden", "diginda", "diginde", "dugunda", "dugunde", "tiginda", "tiginde", "tugunda", "tugunde", "rsa", "rse", "rsan", "rsen", "ken"].contains(where: last.hasSuffix)
    }
    private static let hanging = Set(plain("""
        i you we they he she who which whose where what if after before when while unless until because as soon than whether to the a an my your his her our their every each of for from into with and or but
        eğer ve ile için ama veya ya bir en daha şu her olan çünkü önce wenn bevor nachdem der die das ein eine und oder
        """))
    /// “Read it to me first” and “save it before that” turn the order around, and “if” makes it depend on something. “Open the first one” does not.
    private static func comesFirst(_ words: [String]) -> Bool {
        words.indices.contains { ["before", "beforehand", "if", "unless", "once", "eger", "zuerst", "vorher", "wenn"].contains(words[$0]) || ["first", "ilk"].contains(words[$0]) && ($0 == 0 || !["the", "my", "your", "very", "its", "their", "this", "that", "en"].contains(words[$0 - 1])) && $0 == words.count - 1 }
    }
    /// “Check the latest notebook … open that and …”, without an “and” in between. Whoever says what to do with it has finished saying which one.
    /// That much is certain only when they were looking for something, and it lets a click through, nothing else: “delete the last line, read it to me” may go on with “first”.
    /// “Open that one on the right” can still be another choice.
    static func startsOver(_ words: String, after told: String) -> Bool {
        let all = plain(words), before = plain(told)
        guard !changes(words), !hangs(told), !comesFirst(all), !seeking.isDisjoint(with: before), doing.intersection(before).isSubset(of: seeking) else { return false }
        let words = all.drop { fillers.contains($0) || ["now", "just", "please", "okay", "ok"].contains($0) }.prefix(3)
        guard words.count > 1, taking.contains(words.first!) else { return false }
        let next = words[words.startIndex + 1]
        return ["it", "them"].contains(next) || ["that", "this", "those", "these"].contains(next) && words.count > 2 && ["and", "then", "please", "for", "so"].contains(words.last!)
    }
    private static let taking: Set<String> = ["open", "read", "summarize", "summarise", "explain", "translate", "select", "choose"]
    private static let seeking: Set<String> = ["check", "find", "look", "open", "go", "show", "get", "pull", "bring", "search", "select", "choose", "pick", "scroll", "click"]
    /// Words about what was said before that leave it as it is: why, how nice, thank you.
    static func explains(_ words: String) -> Bool {
        guard !changes(words) else { return false }
        let all = plain(words).drop(while: fillers.contains)
        // “Okay, the second one” is none.
        return all.first.map(reasons.contains) != false || all.allSatisfy { praise.contains($0) || fillers.contains($0) }
    }
    private static let fillers = Set(plain("uh um uhm er erm hmm mm like well ııı şey hani ähm euh"))
    private static let reasons = Set(plain("because cause cuz since çünkü weil"))
    private static let praise = Set(plain("""
        please thanks thank you so much very a lot okay ok yeah yes yep right alright great good nice perfect cool awesome that's this is it's looks amazing exactly
        lütfen tamam evet güzel süper harika çok teşekkürler teşekkür ederim sağol aynen iyi bitte danke ja gut
        """))
    /// The same, less strictly: what is being done for `told` stays useful, although it may not be all of it.
    static func goesOn(_ words: String, after told: String) -> Bool {
        if adds(words, after: told) || startsOver(words, after: told) { return true }
        guard !changes(words) else { return false }
        let all = plain(words), before = plain(told)
        return joining.contains { all.count > $0.count && all.starts(with: $0) || before.count > $0.count && before.suffix($0.count).elementsEqual($0) } || all.count > 4 && !Set(all.dropFirst()).isDisjoint(with: ["and", "then", "ve", "sonra", "und", "dann"])
    }
    /// Something in the words takes back or narrows what was said before.
    static func changes(_ words: String) -> Bool { has(changing, plain(words)) || corrects(words) || halts(words) }
    private static let joining = adding + list("and|next|plus|ve|daha sonra|und|y|et")
    private static let following = list("and after that|after that|when you're done|when you are done|when that's done|once you're done|once that's done")
    private static let adding = following + list("""
        and then|and also|then|also|afterwards
        ve sonra|ve ardından|sonra|ondan sonra|ardından|ayrıca|bir de|bitince|bittikten sonra|und dann|dann|danach|außerdem|y luego|et puis|puis|ensuite|e poi|poi
        """)
    private static let shaping: Set<String> = ["make", "type", "write", "put", "use", "format", "set", "give", "try", "yaz", "yap", "koy", "schreib"]
    /// What people ask for next.
    static let doing: Set<String> = Set(plain("""
        open close go click press select choose pick find search look check show tell read summarize summarise explain translate compare count calculate write type add create make put insert paste copy cut move rename save send
        delete remove clear download upload print share reply email call play start turn switch set change sort filter scroll zoom draw mark highlight format book order buy run use try fill give get take bring pull
        aç kapat git tıkla bas seç bul ara bak göster söyle oku özetle açıkla çevir karşılaştır say hesapla yaz ekle oluştur yap koy yapıştır kopyala kes taşı adlandır kaydet gönder sil kaldır indir yükle yazdır paylaş yanıtla çal başlat ayarla değiştir sırala
        öffne schließe geh klick such finde zeig lies schreib speichere sende lösche kopiere
        """))
    private static let changing = list("""
        instead|actually|rather|i mean|i meant|sorry|only|just the|but|except|unless|not|make it|make that|change|change it|or
        yerine|aslında|yani|pardon|sadece|yalnız|ama|fakat|değil|hariç|değiştir|veya|ya da|stattdessen|eigentlich|sondern|aber|oder|en realidad|pero|plutôt|mais|invece|ma
        """)
}
