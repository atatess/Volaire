import Foundation
import VolaireLive
import VolaireVoice

/// What somebody says to a step that waits for a yes.
enum Answer: Equatable {
    case yes(Yes), no

    struct Yes: Equatable {
        /// “Yes”, “go ahead”.
        var agrees = false
        /// What it is about: “send it”, “delete the file”.
        var deed = false
        /// It was said to Volaire by name.
        var isNamed = false
    }

    /// Who else can be heard. A film can say “yes”, and people say it to each other all the time.
    /// `unsure` is a quiet room in which nobody could tell whether the words were for Volaire.
    enum Room: Equatable { case quiet, unsure, sound, people }

    /// The second recogniser helps out where the first one has nearly the same word: “Yes, opened it” and “Yes, open it”.
    static func read(_ words: Words, to question: String, _ matter: Matter) -> Answer? {
        if let answer = read(words.text, to: question, matter) { return answer }
        guard let other = words.other, split(words.text).count == split(other).count, let answer = read(other, to: question, matter) else { return nil }
        return answer == .no || isNear(words) ? answer : nil
    }

    /// Both hearings are nearly the same: “buy it” and “by it”. Where one has more words, or quite another one, nobody knows what was said.
    static func isNear(_ words: Words) -> Bool {
        let first = split(words.text), second = split(words.other ?? "")
        return first.count == second.count && !objects(words.text, but: words.other ?? "") && !objects(words.other ?? "", but: words.text)
            && zip(first, second).allSatisfy { $0.commonPrefix(with: $1).count > 2 || Addressee.distance(Array($0), Array($1)) < 2 }
    }

    /// It has a word that turns a yes around, such as “leave” or “but”, and the other hearing does not.
    static func objects(_ text: String, but other: String) -> Bool { !Set(split(text)).intersection(reserved).subtracting(split(other)).isEmpty }

    /// Nil when the words are anything else, such as “yes, but not to Bob” or a new request. Those go to the model.
    /// Whatever the question itself says about the step may be repeated in the answer.
    static func read(_ text: String, to question: String = "", _ matter: Matter = .marked) -> Answer? {
        let bare = Addressee.withoutName(text), asked = Asked(question)
        var words = split(bare ?? text), yes = Yes(isNamed: bare != nil), refuses = false, isNo = false
        // “Decline” is no yes to “Accept”.
        guard !asked.isOpposed(by: words) else { return nil }
        if !asked.turn.isEmpty {
            // “Save it” is none to “Don't save”, and “leave it” none to “Leave group”. It takes both words of the name, or a clear “yes, cancel it”.
            let isMore = !asked.object.isDisjoint(with: words), isClear = words.first.map(plain.contains) == true && (asked.object.isEmpty || asked.isCancellation || undoing.contains(asked.turn))
            if asked.name.count > asked.turn.count, let place = words.firstRange(of: asked.name) {
                words.removeSubrange(place)
                yes.deed = true
            } else if isMore || isClear, let place = ((asked.isCancellation ? cancelling : []) + [asked.turn]).lazy.compactMap({ words.firstRange(of: $0) }).first {
                words.removeSubrange(place)
                yes.deed = true
            } else if isMore || asked.isCancellation && !Self.deeds.isDisjoint(with: words) { return nil }
        }
        let deeds = deeds(matter, asked)
        var rest = words[...]
        while let word = rest.first {
            func next(_ phrases: [[String]]) -> Int? { phrases.first { rest.starts(with: $0) }?.count }
            // “That is the correct one, yes” can only be about the step at its end. “Correct that” wants a change.
            let agreement = next(agreements) ?? (rest.count == 1 && word == "correct" ? 1 : nil)
            let refusal = next(refusals), deed = next(deeds), filler = next(fillers + (things[matter] ?? []))
            // The longest one counts: “do it” is more than “do”, and “ödeme yap” is no “ödeme”.
            guard let longest = [refusal, agreement, deed, filler].compactMap(\.self).max() else {
                if next(denials) != nil { isNo = true } else if !asked.known.contains(word), !(refuses && asked.turn.contains(word)) { return nil }
                rest.removeFirst()
                continue
            }
            // “Don't do it” refuses all that follows.
            if refusal == longest { refuses = true } else if !refuses {
                if agreement == longest { yes.agrees = true }
                if deed == longest { yes.deed = true }
            }
            rest.removeFirst(longest)
        }
        if refuses || isNo {
            // “No, send it” and “yes, don't” can mean either.
            return yes.agrees || yes.deed && !refuses ? nil : .no
        }
        return yes.agrees || yes.deed ? .yes(yes) : nil
    }

    /// Why this yes is not enough, as something the user can do. Nil when it is.
    static func missing(_ yes: Yes, to question: String = "", _ matter: Matter, in room: Room) -> String? {
        switch need(matter, in: room) {
        case .any: nil
        case .deed: yes.isNamed || yes.deed && yes.agrees ? nil : "Say “\(aloud(matter, question))”"
        case .name: yes.isNamed ? nil : "Say “Volaire, yes”"
        case .hand: ""
        }
    }

    /// What to say, for the line above the buttons. Empty where only a click or a key counts.
    static func hint(_ question: String, _ matter: Matter, in room: Room) -> String {
        need(matter, in: room) == .any ? "Say “yes”" : missing(Yes(agrees: true), to: question, matter, in: room) ?? ""
    }

    private enum Need { case any, deed, name, hand }
    private static func need(_ matter: Matter, in room: Room) -> Need {
        switch (room, matter.isGrave) {
        case (.quiet, false), (.unsure, false): .any
        case (.quiet, true), (.sound, false): .deed
        case (.unsure, true), (.people, false): .name
        case (.sound, true), (.people, true): .hand
        }
    }

    // MARK: What it is about

    /// What a question says, as far as an answer may refer to it.
    private struct Asked {
        /// The name of the button, without a “yes” or a “no” in front of it. Empty when it is about no button, or the name says as little as “OK”.
        var name: [String] = []
        /// What the step is: that name and what the model calls it, or the question itself.
        var step: Set<String> = []
        /// All that may be repeated.
        var known: Set<String> = []
        /// What makes the name mean the opposite: “cancel” in “Cancel order”, “don't” in “Don't save”. And what it is about.
        var turn: [String] = [], object: Set<String> = [], isCancellation = false
        /// It is about cancelling or ending something, but not in a way known here: “Confirm hotel booking cancellation for Bob”, “Confirm closing account”. Then no word for paying or letting in is a yes to it.
        var mayCancel = false
        /// “Sipariş” in “Sipariş iadesini onayla”.
        var about: Set<String> = []
        /// “Reserve met - Sell” and “Rezerve ürünü iade et” reserve nothing.
        var isReserved = false
        /// What the button says it does: “delete” in “Delete post”, and both in “Sign and send”. Empty for “OK” and “Google Chrome”.
        var heads: Set<String> = []

        /// Left out is what is not about the step: the title of the page, a text that would be sent, the names of files when there are several, and what
        /// explains the question. “Yes, send it to Bob” and “yes, delete the budget” would otherwise pass for a yes to more, or to something else.
        init(_ question: String) {
            var main = String(Answer.head(question, before: [", on “", "?"]))
            if ["Send “", "Run “", "Search for “", "Type “"].contains(where: main.hasPrefix) {
                if let start = main.firstIndex(of: "“"), let end = main.range(of: "” in ", options: .backwards), start < end.lowerBound { main.removeSubrange(start..<end.lowerBound) }
                else { main = main.replacing(#/“[^”]*”/#, with: "", maxReplacements: 1) }
            }
            let isAboutFiles = ["Move “", "Drag “", "Install “", "Delete “", "Add “", "Send “"].contains(where: question.hasPrefix)
            if isAboutFiles && question.contains("”, “") || main.contains(#/” and \d+ more/#) { main = main.replacing(#/“[^”]*”/#, with: "") }

            var button = "", label = ""
            if let start = ["Press “", "Press the unlabelled “"].first(where: question.hasPrefix) {
                let rest = question.dropFirst(start.count), ends = ["” in ", "” (", "” with Option in "].compactMap { rest.firstRange(of: $0) }
                let end = ends.min { $0.lowerBound < $1.lowerBound } ?? rest.endIndex..<rest.endIndex
                button = String(rest[..<end.lowerBound])
                if rest[end] == "” (", let close = rest[end.upperBound...].firstRange(of: ") in ") { label = String(rest[end.upperBound..<close.lowerBound]) }
            } else if question.hasPrefix("Press Return"), let start = question.range(of: "It can press “", options: .backwards) {
                button = String(question[start.upperBound...])
            }
            // The title of a window can hold a message. It may be named, but it does not say what the step does.
            step = Set(split(button.isEmpty ? String(Answer.head(main, before: [" ("])) : button + " " + label))
            known = Set(split(main + " " + button)).filter { ($0.count > 2 || $0.first?.isNumber == true) && !reserved.contains($0) && (step.contains($0) || !Answer.deeds.contains($0)) }

            // “Yes, delete” and “No, delete it” are both about deleting.
            let words = Array(split(button.replacing("&", with: " and ")).drop(while: inFront.contains))
            func says(_ word: String) -> Bool { word.count > 2 && !empty.contains(word) && !reserved.contains(word) }
            // “Confirm order cancellation”, but not “Confirm booking, no cancellation”. Nothing else may stand there.
            let parts = button.replacing("&", with: " and ").replacing(" - ", with: ", ").split { ",;:.!?()–—\n".contains($0) }.map { split(String($0)).count }
            let all = split(button), numbered = words.filter { !$0.allSatisfy(\.isNumber) }
            func isRequest(_ place: Int) -> Bool { place + 1 < all.count && all[place] == "iptal" && all[place + 1].contains(#/^(işlem|tale[pb])/#) }
            if let cancelled = all.indices.first(where: { ["cancellation", "cancelation", "iptali", "iptalini"].contains(all[$0]) || isRequest($0) }),
               all.indices.allSatisfy({ $0 == cancelled || $0 == cancelled + 1 && isRequest(cancelled) || cancellable.contains(all[$0]) || all[$0].allSatisfy(\.isNumber) }) {
                (isCancellation, turn) = (true, [all[cancelled]])
            } else {
                // “Cancel anytime. Buy now” buys.
                turn = Answer.turns.first { words.starts(with: $0) && !($0 == ["cancel"] && parts.count > 1 && words.count > 1 && (beside.contains(words[1]) || words.dropFirst().prefix(3).contains("anytime"))) }
                    ?? (numbered.count < 5 ? undoing.first { !Answer.turns.contains($0) && ($0 != ["iptal"] && numbered.starts(with: $0) || numbered.suffix($0.count).elementsEqual($0)) && !($0 == ["iptal"] && words.contains("ücretsiz")) }
                        ?? words.last.flatMap { Answer.refusing.contains($0) ? [$0] : nil } : nil) ?? []
                let places = all.indices.filter { all[$0].contains(#/^(cancel(l?(ed|ing|ations?))?|iptal.*|closing|ending|paus(e|ing)|(kapat(ıl)?|sil(in)?|sonlandır(ıl)?|feshed(il)?)m[aeı].*)$/#) }
                mayCancel = turn.isEmpty && !places.allSatisfy { Self.isExtra($0, of: all) }
                if turn.isEmpty, !mayCancel { step.subtract(places.map { all[$0] }) }
            }
            // “İade edilemez” and “satış fiyatı 20 TL” say how it is, and “free returns” what comes with it.
            func isRemark(_ place: Int) -> Bool {
                let next = place + 1 < words.count ? words[place + 1] : ""
                return place > 0 && offered.contains(words[place - 1]) || words[place] == "return" && ["flight", "ticket", "trip", "journey"].contains(next) || next.contains(#/^((edil|yapıl|alın)[ae]?m[ae]z|edilebilir|yok|hakkı.*|fiyat.*|bedel.*|tutar.*|sözleşme.*|koşul.*|politika.*|garanti.*|price|policy|terms|conditions)$/#)
            }
            let isLed = split(button).first != words.first
            func givesBack(_ place: Int) -> Bool {
                // “Confirm sale” sells. “Flash sale - Reserve now” does not.
                if words[place] == "sale" { return place == 0 ? isLed : settling.contains(words[place - 1]) || ["approve", "accept", "request", "the", "this", "my", "your"].contains(words[place - 1]) }
                return (words[place].hasPrefix("iade") || words[place].hasPrefix("satış") || opposites.contains { $0[0].contains("pay") && $0[1].contains(words[place]) }) && !isRemark(place)
            }
            isReserved = words.indices.contains(where: givesBack)
            // “Order” is no word for what “Approve order refund” does, nor for “Order will be refunded. Confirm”.
            let isAbout = words.indices.map { place in
                guard ["order", "purchase", "booking", "sipariş"].contains(words[place]), place + 1 < words.count else { return false }
                // “Order 1234: End subscription” and “Sipariş iadesini onayla, sipariş no 1234” do something else with it.
                if words[place + 1].allSatisfy(\.isNumber) || ["no", "nolu", "number", "numarası", "için", "total", "toplamı"].contains(words[place + 1]) {
                    return words.indices.contains { givesBack($0) || deeds.contains(words[$0]) && !paying.contains(words[$0]) && (!passingOn.contains(words[$0]) || $0 > 0 && words[$0 - 1] == "geri") && !isRemark($0) }
                }
                return ["will", "is", "has", "to"].contains(words[place + 1]) || may.contains(words[place + 1]) || ["satış", "iade", "deletion", "termination"].contains(where: words[place + 1].hasPrefix) || opposites.contains { $0[0].contains("pay") && $0[1].contains(words[place + 1]) }
            }
            // “Fees may apply” and “14 gün içinde iade edilebilir” are notes beside what it does. They may be repeated, but only with all the rest.
            // What stands in front of a comma belongs to no “-ebilir” behind it.
            let ends = Set(parts.indices.map { words.count - parts[($0 + 1)...].reduce(0, +) - 1 })
            var isNote = words.indices.map { $0 > 0 && may.contains(words[$0 - 1]) || $0 + 1 < words.count && words[$0] == "satış" && words[$0 + 1].hasPrefix("sözleşme") || $0 + 1 < words.count && !ends.contains($0) && words[$0 + 1].contains(#/.[ea]bilir$/#) }
            func doing() -> Set<String> { Self.heads(words.indices.filter { !isNote[$0] && !isAbout[$0] }.map { words[$0] }) }
            // “No refunds” and “14 gün iade hakkı” are notes too, beside a word for paying or cancelling. “Ücretsiz iade” alone is what it does.
            let gives = words.indices.filter { words[$0].contains(#/^(refunds?|returns?|iade.*)$/#) && ($0 > 0 && (offered.contains(words[$0 - 1]) || !ends.contains($0 - 1) && ["day", "days", "gün", "içinde"].contains(words[$0 - 1])) || $0 + 1 < words.count && given.contains(words[$0 + 1])) }
            if !gives.isEmpty {
                let before = isNote
                gives.forEach { isNote[$0] = true }
                // “Siparişi onayla, 14 gün iade hakkı” orders. “Order - Refund” does not.
                let front = Set(all.prefix(parts.first ?? 0)), end = ends.filter { $0 >= 0 }.min() ?? 0
                let isOrder = parts.count > 1 && gives.allSatisfy { $0 > end } && !front.isDisjoint(with: bought) && !front.isDisjoint(with: settling)
                if !mayCancel, turn.isEmpty, !isOrder, doing().isDisjoint(with: paying) { isNote = before }
            }
            let said = zip(words, isNote).filter { !$0.1 }.map(\.0), notes = Set(zip(words, isNote).filter(\.1).map(\.0)).subtracting(said)
            step.subtract(notes)
            known.subtract(notes)
            // What the model calls it only helps when the name says nothing.
            if turn.isEmpty { heads = doing() }
            about = Set(words.indices.filter { isAbout[$0] }.map { words[$0] })
            // “Satışını” and “iadesini” are about “satış” and “iade”.
            step.formUnion(["satış", "iade"].filter { stem in step.contains { $0.hasPrefix(stem) } })
            if turn.isEmpty, heads.isEmpty { heads = Self.heads(split(label)) }
            guard words.contains(where: says) || !turn.isEmpty else { return }
            name = words
            object = turn.isEmpty ? [] : Set(words.filter(says)).subtracting(turn)
        }

        private static func heads(_ words: [String]) -> Set<String> {
            // Turkish has the second verb at the end: “Hesabımı kapat ve verilerimi sil”.
            let places = words.indices.filter { deeds.contains(words[$0]) }, end = words.contains("ve") ? words.count - 1 : nil
            // “Request refund” and “Give refund” are about the refund.
            func isRefund(_ place: Int) -> Bool { words[place] == "refund" && words[..<place].suffix(3).contains(where: ["request", "give", "process", "claim"].contains) }
            return kin(of: Set(places.filter { $0 == places.first || $0 == end || ["and", "ve", "und", "to"].contains(words[$0 - 1]) || isRefund($0) }.map { words[$0] })).intersection(places.map { words[$0] })
        }

        /// “Free cancellation”, “cancellation fee” and “cancel anytime” come with something else, and cancel nothing.
        private static func isExtra(_ place: Int, of words: [String]) -> Bool {
            // “Pay with Visa ending in 1234” ends nothing.
            if words[place] == "ending", words[place...].dropFirst().drop(while: ["in", "with"].contains).first?.contains(#/^x*\d{4,5}$/#) == true { return true }
            // Nor does “Sale ending today - Buy now”.
            if words[place] == "ending", place > 0, ["sale", "offer", "deal", "discount"].contains(words[place - 1]) { return true }
            let next = place + 1 < words.count ? words[place + 1] : "", lead = words[..<place].reversed().drop { offered.contains($0) }.first ?? ""
            // “Confirm free cancellation” and “Ücretsiz iptali onayla” do cancel. “Confirm cancellation fee” does not.
            if ["confirm", "approve", "submit", "complete", "finalize", "request"].contains(lead) && !paid.contains(next) || words[place].hasPrefix("iptali") && ["onayla", "tamamla", "gönder"].contains(next) { return false }
            return words[place...].dropFirst().prefix(3).contains("anytime") || place > 0 && offered.contains(words[place - 1]) && next != "of" && (next != "et" || words[place - 1] == "zaman") || beside.contains(next) || words[..<place].suffix(2).contains(where: may.contains)
        }

        /// These words ask for the opposite of what the button does: “share it” for “Stop sharing”, “turn it on” for “Turn off”, “post it” for “Delete post”.
        func isOpposed(by words: [String]) -> Bool {
            if name.count > 1, words.firstRange(of: name) != nil { return false }
            if mayCancel, words.contains(where: { paying.contains($0) || admitting.contains($0) }) { return true }
            if about.contains("sipariş"), ["sipariş", "siparişi"].contains(where: { words.firstRange(of: [$0, "ver"]) != nil }) { return true }
            func isObject(_ word: String) -> Bool { !heads.isEmpty && !remitting.contains(name) && !heads.contains(word) && step.contains(word) && deeds.contains(word) }
            if zip(words, words.dropFirst()).contains(where: { isObject($0) && ["it", "that", "this", "them", "these", "those"].contains($1) || ["onu", "bunu", "şunu"].contains($0) && isObject($1) }) { return true }
            // “Order” is what “Submit sell order” is about, and nothing it does.
            let what = step.subtracting(["order", "sipariş", "siparişi"] + (isReserved ? ["reserve", "rezerve"] : []))
            // “Siparişi ver” places an order, and “siparişi” alone can be about any.
            let words = words.firstRange(of: ["siparişi", "ver"]) == nil ? words : words.map { $0 == "siparişi" ? "sipariş" : $0 }
            return !name.isEmpty && words.contains { word in
                guard !step.contains(word) else { return false }
                if word.count > 2, step.contains("un" + word) || step.contains("dis" + word) || ["un", "dis"].contains(where: { word.hasPrefix($0) && word.count > $0.count + 2 && step.contains(String(word.dropFirst($0.count))) }) { return true }
                return opposites.contains { pair in
                    [pair, pair.reversed()].contains { $0[0].contains(word) && $0[0].isDisjoint(with: what) && !$0[1].isDisjoint(with: step) }
                }
            }
        }
    }

    /// The text up to where one of these stands outside of quotation marks.
    private static func head(_ text: String, before ends: [String]) -> Substring {
        var depth = 0
        for place in text.indices {
            if text[place] == "“" { depth += 1 } else if text[place] == "”" { depth = max(0, depth - 1) }
            if depth == 0, ends.contains(where: text[place...].hasPrefix) { return text[..<place] }
        }
        return text[...]
    }

    /// Everything that says what the step does. When the button says it, nothing else counts: “buy it” is no yes to “Sell”, though both are about money.
    private static func deeds(_ matter: Matter, _ asked: Asked) -> [[String]] {
        // “Pay” is no word for “Cancel order”.
        guard asked.turn.isEmpty else { return [] }
        let usual = usual[matter] ?? [], own = orders.filter { $0.allSatisfy(asked.step.contains) }
        func hold(_ words: Set<String>) -> (Phrase) -> Bool { { !$0.roots.isDisjoint(with: words) } }
        let fitting = asked.heads.isEmpty ? usual.map(\.words) + own + asked.step.intersection(deeds).map { [$0] }
            : usual.map(\.words).filter(neutral.contains) + own + asked.heads.map { [$0] } + said(asked.heads) + phrases.filter(hold(kin(of: asked.heads))).map(\.words)
                + (matter == .pay && remitting.contains(asked.name) ? usual.map(\.words) : [])
                + usual.filter(hold(kin(of: Set(broader.filter { !$0.names.isDisjoint(with: asked.heads) }.map(\.answer))))).map(\.words)
        return ((asked.name.isEmpty ? [] : [asked.name]) + fitting).sorted { $0.count > $1.count }
    }

    /// How to say yes to it so that nobody else would.
    static func aloud(_ matter: Matter, _ question: String = "") -> String {
        let asked = Asked(question), name = asked.name, fits = !asked.isOpposed(by: split(matter.aloud))
        guard asked.turn.isEmpty else {
            if asked.isCancellation { return "yes, cancel it" }
            guard name.count > 4 else { return "yes, " + name.joined(separator: " ") }
            guard !undoing.contains(asked.turn) || asked.turn == ["stop"], let end = name.firstIndex(where: asked.object.contains) else { return "yes, \(asked.turn.joined(separator: " ")) it" }
            return "yes, " + name[...end].joined(separator: " ")
        }
        if asked.mayCancel, !fits { return name.isEmpty || name.count > 6 ? "Volaire, yes" : "yes, " + name.joined(separator: " ") }
        guard let head = name.first(where: asked.heads.contains) ?? asked.heads.min() else {
            // “Yes, Google Chrome” is no answer to a switch of that name.
            let isOwn = name.count < 5 && (name.contains(where: reserved.contains) || orders.contains { $0.allSatisfy(name.contains) })
            return !name.isEmpty && (isOwn || !fits) ? "yes, " + name.joined(separator: " ") : matter.aloud
        }
        // One answer for “Buy now”, “Place your order” and “Pay”. “Sell” is something else.
        if fits, !kin(of: asked.heads).isDisjoint(with: split(matter.aloud)) { return matter.aloud }
        if 1...4 ~= name.count { return "yes, " + name.joined(separator: " ") }
        // “Sipariş ver, iade edilemez” is about paying, but “yes, pay it” would sound like the opposite of something in it.
        if !fits, !kin(of: asked.heads).isDisjoint(with: split(matter.aloud)) { return name.count > 6 ? "Volaire, yes" : "yes, " + name.joined(separator: " ") }
        if ["log", "turn", "shut", "switch"].contains(head), let next = name.firstIndex(of: head).map({ $0 + 1 }), next < name.count { return "yes, \(head) \(name[next])" }
        return "yes, \(english(head) ?? head) it"
    }
    /// What the hint calls it in English.
    private static func english(_ word: String) -> String? { kin.first { $0.all.contains(word) && !$0.english.contains(word) }?.english[0] }
    private static func said(_ heads: Set<String>) -> [[String]] { heads.compactMap(english).map { [$0] } }

    // MARK: Words

    private static func split(_ text: String) -> [String] {
        // A Turkish capital İ keeps its dot apart when it becomes small.
        let words = text.replacing("İ", with: "i").lowercased().replacing("’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        return words.firstRange(of: ["do", "not"]) == nil ? words : words.split(separator: ["do", "not"], omittingEmptySubsequences: false).map(Array.init).joined(separator: ["don't"]).map(\.self)
    }
    /// The longest first.
    private static func list(_ text: String) -> [[String]] {
        text.split { $0 == "|" || $0.isNewline }.map { split(String($0)) }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    }

    private static let agreements = list("""
        yes|yeah|yep|yup|ok|okay|sure|of course|absolutely|go ahead|go ahead and|go for it|do it|do that|let's do it|please do|i do|approve|approved|i approve|confirm|confirmed|i confirm|proceed|continue
        fine|that's fine|that is fine|it's fine|that's ok|that's okay|it's ok|it's okay|that's right|that's correct|that is correct|sounds good|looks good|looks good to me|alright|all right|by all means
        perfect|that's perfect
        evet|tamam|tamamdır|olur|tabii|tabi|tabii ki|tabi ki|elbette|onayla|onaylıyorum|onaylandı|devam|devam et|yap|yapabilirsin|yapalım|peki|aynen|doğru|uygun
        """)
    private static let denials = list("no|nope|nah|hayır|yok|olmaz")
    /// These say no to whatever follows.
    private static let refusals = list("""
        don't|never|no thanks|no thank you|not now|please don't|rather not|absolutely not|definitely not|certainly not|of course not
        yapma|istemiyorum|sakın|gerek yok|şimdi değil|olmasın|hayır teşekkürler
        gönderme|silme|paylaşma|yükleme|çalıştırma|açma|değiştirme|basma|kurma|satın alma|yayınlama|kabul etme|izin verme
        """)
    private static let fillers = list("""
        it|that|this|them|these|those|the|a|an|please|now|just|to|you|for|my|with|on|in|of|all|i|want|thanks|thank you|right away|hey|hi
        for me|you can|you may|can you|could you|him|her|um|uh|uhm|umm|er|well|so|oh|ah
        lütfen|onu|bunu|şunu|onları|bunları|hemen|şimdi|bir|artık|hadi|sen|şey|yani
        """)
    /// What it can be called in general, without a word more about which one.
    private static let things: [Matter: [[String]]] = [
        .send: list("message|email|e mail|mail|text|reply|mesajı|maili|e postayı|postayı|cevabı|yanıtı"),
        .publish: list("comment|reply|page|gönderiyi|yorumu|sayfayı"), .submit: list("form|answers|formu|cevapları"), .answer: list("invitation|invite|request|daveti|isteği"),
        .upload: list("file|files|picture|photo|dosyayı|dosyaları|resmi|fotoğrafı"), .delete: list("file|files|message|mail|email|dosyayı|dosyaları|mesajı|maili"), .erase: list("file|files|dosyayı|dosyaları"),
        .pay: list("order|siparişi|ödemeyi"), .run: list("command|script|code|komutu|kodu"), .launch: list("app|file|uygulamayı|dosyayı"), .install: list("app|extension|uygulamayı|eklentiyi"),
    ]
    /// What a step does, in the words people would use for it. What is hard to take back leaves out words that say little by themselves:
    /// “that is clear”, “the book”, “evet, al”. When the question has such a word, it counts.
    private static let verbs: [Matter: [[String]]] = [
        .send: list("send|gönder|yolla|at|gönderebilirsin|yollayabilirsin|atabilirsin"),
        .publish: list("post|posted|publish|share|release|tweet|paylaş|yayınla|gönder|paylaşabilirsin|yayınlayabilirsin|gönderebilirsin"),
        .submit: list("submit|send|create|apply|merge|push|commit|press|gönder|oluştur|başvur|teslim et|bas|gönderebilirsin|oluşturabilirsin"),
        .answer: list("answer|cevapla|yanıtla|cevaplayabilirsin|yanıtlayabilirsin"),
        .call: list("call|dial|ring|ara|arayabilirsin"),
        .upload: list("upload|attach|drop|give|add|send|yükle|ekle|bırak|yükleyebilirsin|ekleyebilirsin"),
        .delete: list("delete|remove|trash|move|throw away|sil|kaldır|çöpe at|taşı|silebilirsin|kaldırabilirsin|taşıyabilirsin"),
        .setting: list("""
            change|switch|switch on|switch off|turn on|turn off|turn|turn it on|turn it off|turn that on|turn that off|turn them on|turn them off|switch it on|switch it off
            değiştir|aç|kapat|değiştirebilirsin|açabilirsin|kapatabilirsin
            """),
        .marked: list("press|click|do it|open|yap|bas|tıkla|aç"),
        .unclear: list("press|click|do it|open|search|drag|drop|yap|bas|tıkla|aç|ara"),
        .pay: list("pay|buy|order it|order that|order them|book it|book that|book them|purchase|subscribe|donate|rent|transfer|öde|ödeme yap|ödemeyi yap|satın al|sipariş ver|siparişi ver|onu al|bunu al|kirala|ödeyebilirsin|satın alabilirsin|sipariş verebilirsin"),
        .access: list("allow|share|grant|give access|let it in|authorize|authorise|sign|invite|izin ver|paylaş|davet et|imzala|yetki ver|izin verebilirsin|paylaşabilirsin"),
        .erase: list("delete|erase|empty it|empty the trash|empty the bin|remove|discard|clear it|clear them|reset|wipe|sil|boşalt|kaldır|temizle|sıfırla|çöpe at|onu at|bunu at|silebilirsin|boşaltabilirsin|kaldırabilirsin"),
        .run: list("run|execute|start|çalıştır|başlat|çalıştırabilirsin|başlatabilirsin"),
        .launch: list("open|run|launch|start|aç|çalıştır|başlat|açabilirsin|çalıştırabilirsin"),
        .install: list("install|update|add|yükle|kur|ekle|güncelle|yükleyebilirsin|kurabilirsin|güncelleyebilirsin"),
    ]
    /// What people say to do something. The roots leave out what stands behind a Turkish verb: “silebilirsin”, you may delete it, is about “sil”.
    private struct Phrase {
        let words: [String], roots: Set<String>
        init(_ words: [String]) { self.words = words; roots = Set(words.map { $0.replacing(#/y?[ae]bilirsin$/#, with: "") }) }
    }
    private static let usual = verbs.mapValues { $0.map(Phrase.init) }
    /// The same for every kind of step, except for the settings, whose question names no button.
    private static let phrases = Set(verbs.filter { ![.setting, .marked, .unclear].contains($0.key) }.values.flatMap(\.self) + list("sell|refund|withdraw|sat|iade et|çek")).subtracting(neutral).map(Phrase.init)
    private static let neutral = list("press|click|do it|yap|bas|tıkla")

    /// Words that say the same, English ones first. Two belong together when one line has both.
    private static let kin: [(english: [String], all: Set<String>)] = """
        pay buy purchase order book reserve checkout / öde satın al sipariş rezerve kaufen bezahlen zahlen bestellen buchen pagar comprar payer acheter paga acquista betalen kopen
        send submit / gönder yolla at teslim senden absenden abschicken enviar envoyer invia
        post publish tweet share release / paylaş yayınla yayımla veröffentlichen posten publicar publier pubblica
        send post share / gönder paylaş
        submit post
        answer reply / cevapla yanıtla
        call dial ring / ara anrufen
        upload attach add drop give / yükle ekle bırak
        delete remove erase discard trash empty clear wipe throw / deletion removal sil kaldır boşalt temizle çöpe löschen entfernen leeren eliminar borrar supprimer effacer elimina
        uninstall remove delete / kaldır sil
        reset wipe / sıfırla
        allow grant authorize authorise permit give let / izin yetki permitir zulassen erlauben
        install / kur yükle installieren
        update / güncelle aktualisieren
        install update / yükle güncelle
        run execute rerun / çalıştır ausführen
        open launch / aç
        start / başlat
        create / oluştur
        apply / başvur
        close / closure kapat
        move / taşı
        invite / davet
        subscribe / abone
        rent / kirala mieten
        donate / bağışla spenden
        disable deactivate freeze / deactivation dondur
        end terminate / termination bitir sonlandır feshet kündigen
        sell liquidate / sat verkaufen
        refund return / iade
        withdraw / çek
        """.split(whereSeparator: \.isNewline).map { line in
        let sides = line.split(separator: "/").map { split(String($0)) }
        return (sides[0], Set(sides.flatMap(\.self)))
    }
    /// Words that also fit these buttons, when they are words for such a step at all: “yes, pay” for “Start subscription”, but not for “Start debugging”.
    private static let broader: [(answer: String, names: Set<String>)] = """
        pay: rent subscribe donate tip upgrade renew start join add transfer kirala mieten abone bağışla spenden başlat
        send: forward schedule comment reply share transfer add invite apply davet
        post: create comment reply add oluştur
        submit: create open merge commit push apply comment oluştur başvur
        create: open
        merge: squash rebase
        call: start join answer başlat
        upload: share send open aç
        delete: move taşı
        erase: reset sıfırla
        allow: share invite enable trust accept sign paylaş davet
        share: allow izin
        invite: share add paylaş ekle
        install: add update get ekle güncelle
        add: install yükle kur
        update: install yükle
        start: run launch open çalıştır
        run: start open launch başlat
        open: run start çalıştır başlat
        """.split(whereSeparator: \.isNewline).map { let words = split(String($0)); return (words[0], Set(words.dropFirst())) }
    private static let may: Set = ["may", "might", "can", "could", "must", "should", "cannot"]
    /// “Yes, pay” fits these too, but neither “Submit return” nor “Send payment request”.
    private static let remitting = list("submit order|submit my order|submit your order|submit payment|send money|send payment|send the money|parayı gönder|ödemeyi gönder|siparişi gönder")
    /// These words, and those that say nearly the same.
    private static func kin(of words: Set<String>) -> Set<String> { words.isEmpty ? [] : kin.filter { !$0.all.isDisjoint(with: words) }.reduce(words) { $0.union($1.all) } }

    /// All words that say what a button does.
    private static let deeds: Set<String> = {
        let words = phrases.filter { $0.words.count == 1 }.map { $0.words[0] } + opposites.flatMap { $0.flatMap(\.self) } + kin.flatMap(\.all) + list("""
            change|switch|turn|make|unsubscribe|revoke|block|unblock|report|unfriend|unpublish|unshare|restore|replace|overwrite|revert|shut|restart|edit|modify|track|view|hide|archive|downgrade
            charge|bid|trade|swap|exchange|deposit|convert|claim|redeem|vote|sign|exit|log|deploy|request|squash|rebase|void|reverse|annul|enable|trust|accept|tip|upgrade|renew|join|değiştir|çık|ayrıl|imzala|takip
            """).map { $0[0] }
        // “Approve” is only a yes, “cancel” can be meant for Volaire, and “sale” or “private” do not say what happens.
        return Set(words).subtracting(["on", "off", "kabul", "sale", "withdrawal", "public", "private", "gizli"]).subtracting(reserved).subtracting(single(agreements))
    }()
    private static let orders = list("kabul et|takip et")
    /// What does the opposite of what stands across from it.
    private static let opposites: [[Set<String>]] = [
        ("accept|kabul|approve|approved|onayla|onaylıyorum|onaylandı", "decline|reject|deny|refuse|reddet"),
        ("allow|grant|share|invite|paylaş", "stop|deny|revoke|block|remove|decline|reject|durdur|engelle|reddet|kaldır"),
        ("add|install|update|follow|connect|join|subscribe|ekle|kur|yükle|güncelle", "remove|uninstall|delete|cancel|leave|end|kaldır|sil|iptal"),
        ("open|on|enable|start|aç|başlat|etkinleştir", "close|off|disable|stop|end|kapat|durdur|bitir"),
        ("buy|purchase|pay|order|book|reserve|subscribe|öde|satın|sipariş|rezerve|abone", "sell|sale|refund|return|chargeback|withdraw|withdrawal|sat|satış|satışı|satışa|iade|iadeyi|çek|çekme|çekmeyi|çekim|çekimi"),
        ("share|post|publish|public|paylaş|yayınla", "private|unpublish|gizli"),
    ].map { [Set(list($0).flatMap(\.self)), Set(list($1).flatMap(\.self))] }
    /// In front of a name, these turn around what follows.
    private static let turns = list("don't|never|cancel|stop|undo|leave")
    /// Of these, “yes, cancel it” is clear. “Yes, leave it” is not. The Turkish ones stand behind what they are about.
    private static let undoing = list("cancel|stop|undo|iptal et|iptal|durdur")
    private static let cancelling = list("cancel|iptal et|iptal")
    /// What “Confirm … cancellation” can be about.
    private static let cancellable = single(list("""
        yes|confirm|approve|complete|finish|request|now|today|of|my|your|the|this|order|purchase|booking|subscription|reservation|membership|plan|appointment|trip|flight|ticket|meeting|event
        evet|onayla|tamamla|bitir|şimdi|hemen
        sipariş|siparişin|rezervasyon|rezervasyonun|abonelik|aboneliğin|üyelik|üyeliğin|randevu|randevunun|bilet|biletin|uçuş|etkinlik|toplantı
        """))
    /// All that says yes to paying.
    private static let paying = kin(of: ["pay"]).union(verbs[.pay]!.flatMap(\.self)).subtracting(empty)
    private static let admitting: Set = ["allow", "share", "grant", "invite", "authorize", "sign", "paylaş", "izin", "davet", "imzala"]
    private static let offered: Set = ["free", "no", "without", "flexible", "easy", "ücretsiz", "esnek", "kolay", "zaman"]
    private static let beside = single(list("""
        fee|fees|insurance|protection|cover|coverage|policy|terms|conditions|anytime|any|whenever|later|for|until|before|within|up|possible|available|included|not|soon
        ücreti|ücretini|sigortası|sigortasını|koşulları|koşullarını|politikası|politikasını|hakkı|hakkını|garantisi|yok|mümkün|edilebilir|edilemez|edebilirsin|edebilirsiniz
        """))
    /// “Confirm order” and “Ödeme yap” pay, whatever is noted behind them.
    private static let bought: Set = ["order", "purchase", "booking", "payment", "sipariş", "siparişi", "siparişimi", "ödeme", "ödemeyi", "rezervasyon", "rezervasyonu", "rezervasyonumu"]
    private static let settling: Set = ["confirm", "complete", "place", "submit", "finish", "make", "onayla", "tamamla", "ver", "yap", "gönder", "bitir"]
    private static let passingOn: Set = ["confirm", "approve", "complete", "place", "submit", "send", "onayla", "tamamla", "ver", "yap", "gönder"]
    /// What somebody pays for: “Confirm cancellation fee”.
    private static let paid: Set = ["fee", "fees", "insurance", "protection", "cover", "coverage", "policy", "terms", "conditions"]
    private static let given: Set = ["within", "policy", "available", "possible", "included", "hakkı", "hakkıyla", "garantisi", "koşulları", "yok"]
    /// Turkish says it at the end of the last word: “İzin verme”, “Kaydetme”.
    private static let refusing: Set = ["verme", "etme", "kaydetme", "gönderme", "silme", "paylaşma"]
    /// A yes that is nothing else.
    private static let plain: Set = ["yes", "yeah", "yep", "yup", "evet"]
    /// “Yes, delete”, “No, delete it”.
    private static let inFront = single(agreements + denials).union(["and", "ve"])
    /// These say nothing about a step.
    private static let empty = single(agreements + denials + refusals + fillers)
    private static func single(_ phrases: [[String]]) -> Set<String> { Set(phrases.filter { $0.count == 1 }.map { $0[0] }) }
    /// These change what is said, also when the question has the same word.
    private static let reserved = Set((denials + refusals.filter { $0.count == 1 } + list("""
        not|but|except|only|instead|wait|if|unless|leave|keep|skip|cancel|hold|stop|later|forget|other|another|rather|to
        ama|hariç|sadece|yerine|bekle|eğer|bırak|kalsın|iptal|vazgeç|dur|durdur|sonra|diğer|diğeri|başka|arama|ödeme|alma|atma|ekleme|kapatma|taşıma
        """)).flatMap(\.self))
}

extension Matter {
    fileprivate var aloud: String {
        switch self {
        case .send: "yes, send it"
        case .publish: "yes, post it"
        case .submit: "yes, submit it"
        case .answer: "yes, answer it"
        case .call: "yes, call"
        case .upload: "yes, upload it"
        case .delete, .erase: "yes, delete it"
        case .setting: "yes, change it"
        case .marked, .unclear: "yes, do it"
        case .pay: "yes, pay"
        case .access: "yes, allow it"
        case .run: "yes, run it"
        case .launch: "yes, open it"
        case .install: "yes, install it"
        }
    }
}
