import Foundation

/// What the name of a control says about pressing it.
enum Wording {
    /// Lowercase without accents, so `SATIN AL`, `Satın al` and `satın al` are one word.
    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "ı", with: "i").replacingOccurrences(of: "’", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The name without words a model adds to describe it, such as "Send button".
    static func plain(_ label: String) -> String { words(label).joined(separator: " ") }

    static func words(_ name: String) -> [String] {
        fold(name).split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "&") }.map { polite[String($0)] ?? String($0) }.filter { !filler.contains($0) }
    }

    /// “Silin” and “Siliniz” say the same as “Sil”.
    private static let polite: [String: String] = {
        let verbs = """
            sil gönder onayla al yap ver kaldır paylaş ara öde başlat yükle çık ayrıl kapat tamamla ekle bitir engelle çalıştır yayınla yayımla imzala boşalt bağışla yolla temizle sıfırla değiştir dondur katıl vazgeç
            kirala çıkar kur başvur sonlandır ol yaz indir kaydet iste seç kullan sat çek devret ertele bırak
            """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        var forms = ["edin": "et", "ediniz": "et", "reddedin": "reddet", "reddediniz": "reddet"]
        for verb in verbs {
            let y = verb.last.map { "aeiou".contains($0) } == true ? "y" : ""
            for ending in ["in", "un", "iniz", "unuz"] { forms[verb + y + ending] = verb }
        }
        // “Satın al” buys, and has nothing to do with “sat”.
        forms["satin"] = nil
        return forms
    }()

    /// Whether pressing something with this name can reach other people, move money, give access or destroy work.
    /// A target without a role stands for a name the model gave.
    static func isSerious(_ name: String, _ target: Target, typed: String = "") -> Bool {
        let text = fold(name), role = target.role, link = role == "AXLink"
        if target.bundle == "com.apple.calculator" { return false }
        if text.count <= 24, fragments.contains(where: name.contains) { return true }
        let control = Places.pressable(role) && !link
        // By convention these open a dialog first, and its own button asks.
        if control, text.hasSuffix("…") || text.hasSuffix("...") { return false }
        var content = words(name)
        guard let first = content.first else { return false }
        let whole = " " + content.joined(separator: " ") + " ", plain = whole.trimmingCharacters(in: .whitespaces)
        if harmless.contains(plain) { return false }
        if undoesSettings(content) { return true }
        // “Close account menu” closes no account. “Close & delete tab” does more.
        if content.count == 3, first == "close", !verbs.contains(content[1]), !joins.contains(content[1]), erasing.words.isDisjoint(with: [content[1]]), ["menu", "panel", "switcher", "dialog", "popup", "tab"].contains(content[2]) { return false }
        if !link, callsOff(content) || Places.trades(target) && trades(content) { return true }
        // “Reserve, free cancellation” does what “Reserve” does.
        if control, content.count > 1, let lead = name.split(separator: #/\s[-–—]\s|[,;(]/#).first.map({ words(String($0)) }), lead.count == 1, leads.contains(lead[0]) { return true }

        // In an invitation, a social site or a box with something typed, plain words do more.
        if Places.isCalendar(target) || Places.isMail(target) || Places.isChat(target), replies.contains(text) { return true }
        if Places.isSocial(target), social.contains(text) || replies.contains(text) { return true }
        // A menu item with such a name leads to a list of people first.
        if Places.isChat(target) || Places.callsPeople(target), role != "AXMenuItem", passing(plain) != nil { return true }
        if !typed.isEmpty, posts.contains(plain), !(Places.isDocument(target) && shares.contains(plain)) { return true }
        if !link, takesMoney(name, content, target) { return true }
        // “Nodes can send messages” is an answer in a quiz. “Your card will be charged - Subscribe” ends with what the button does.
        // Where people pay, a note belongs to the button: “Siparişi tamamla, 14 gün içinde iade edilebilir”.
        if control, content.contains(where: isModal) {
            let parts = clauses(name), isSentence = states(content)
            if isSentence || parts.count > 1 && states(words(parts[0])), parts.dropFirst().contains(where: { isSerious($0, target, typed: typed) }) { return true }
            if isSentence, !(Places.handlesMoney(target) && (phrases + payments).contains(where: whole.contains)) { return false }
        }

        // A long name is a sentence or a headline, such as a search result about deleting files.
        // A real button says what it does in its first words, or that it takes money.
        let limit = role.isEmpty || control ? 6 : link && !Places.isResults(target) ? 6 : 3
        if content.count > limit {
            if content.count <= 14, control || link, payments.contains(where: whole.contains) { return true }
            guard control else { return false }
            return orders(name, content).contains { isDeed($0, target) }
        }
        // “Run-time nodes” runs nothing.
        if control, isJoined(name), !verbs.contains(first) { content.removeFirst() }
        return isDeed(content, target)
    }

    /// “Cancel flight”, “End lease” and “Toplantıyı iptal et” end something that was agreed on, “Issue refund” sends money back, and “Close position” and “Hisse sat” sell.
    /// “Cancel upload”, “Cancel event creation” and “End of contract” do nothing of that.
    private static func callsOff(_ content: [String]) -> Bool {
        if sells(content) { return true }
        let content = content.drop(while: openers.contains).filter { !adverbs.contains($0) }
        guard content.count > 1, content.count <= 6, let first = content.first, let last = content.last else { return false }
        /// Up to three words later, with nothing in between that makes something else of it.
        func isAbout(_ things: Set<String>) -> Bool {
            guard let place = content.indices.dropFirst().prefix(3).first(where: { things.contains(content[$0]) }) else { return false }
            return !content[1..<place].contains { $0.hasSuffix("ing") && !["upcoming", "recurring", "remaining", "existing", "standing"].contains($0) || making.contains($0) }
                && afterwards.union(places).subtracting(contracted).isDisjoint(with: content[(place + 1)...])
        }
        switch first {
        case "cancel", "end", "stop", "terminate":
            if isAbout(first == "cancel" ? contracted.union(arranged) : contracted) || !regular.isDisjoint(with: content) && isAbout(regularly) { return true }
        default: if refunding.contains(first), isAbout(["refund", "refunds"]), last != "policy" { return true }
        }
        // “Siparişi iptal et” and “Randevu iptal talebini başlat”, but not the answer “Sistem siparişi iptal etmelidir”.
        let orders = ["et", "baslat", "olustur", "tamamla", "gonder", "ilet", "onayla", "yap", "ver", "iptal"].contains(last)
        for (thing, verb) in zip(content.indices, content.indices.dropFirst()) {
            let isIptal = content[verb] == "iptal" || orders && ["iptali", "iptalimi", "iptalini"].contains(content[verb])
            if isIptal, !orders, verb + 1 < content.endIndex, content[verb + 1] != "et" { continue }
            // “Uçuşumu”, “uçuşunuzu”: the ending says whose it is.
            if isIptal || ["sonlandir", "bitir", "feshet"].contains(content[verb]),
               (isIptal ? sozlesmeler + randevular : sozlesmeler).contains(where: { content[thing].hasPrefix($0) && content[thing].count - $0.count <= 6 }) { return true }
        }
        if first == "iptal", orders, content.count == 3, content[content.startIndex + 1].hasPrefix("tale") { return true }
        // “Para iadesi talep et”, “İade talebimi oluştur”.
        guard let refund = content.firstIndex(where: { $0.hasPrefix("iade") && $0.count < 9 }), ["et", "al", "iste", "baslat", "olustur", "gonder", "yap"].contains(last) else { return false }
        return content[(refund + 1)...].dropLast().allSatisfy { $0.hasPrefix("tale") }
    }
    /// “Close position at market”, “Hisselerimi sat” and “Pozisyonu şimdi kapat”.
    private static func sells(_ content: [String]) -> Bool {
        let content = content.drop(while: openers.contains).filter { !adverbs.contains($0) }
        guard content.count > 1, content.count <= 6, let first = content.first, let last = content.last else { return false }
        if first == "close", let place = content.firstIndex(where: ["position", "positions", "trade", "trades"].contains) { return content[(place + 1)...].allSatisfy(["at", "market", "price"].contains) }
        let thing = content[content.count - 2]
        return last == "sat" && isGood(thing) || last == "kapat" && thing.hasPrefix("pozisyon")
    }
    /// On a site for shares and coins, where “Geri al” and “Next Sat” trade nothing.
    private static func trades(_ content: [String]) -> Bool {
        guard ["al", "sat"].contains(content.last), content.count < 5 else { return false }
        return content.count == 1 || content.dropLast().allSatisfy { adverbs.contains($0) || ["limit", "market", "al", "sat"].contains($0) || $0.hasPrefix("piyasa") || isGood($0) }
    }
    /// “Hisselerimi” is about “hisse”, but “Ethan” is no “eth”.
    private static func isGood(_ word: String) -> Bool {
        mallar.contains { word.hasPrefix($0) && word.dropFirst($0.count).wholeMatch(of: #/'?([ln][ae]r)?(im|um|in|un|iniz|unuz)?([ny]?[iu])?/#) != nil }
    }
    private static let adverbs = folded("now today immediately all free entire full hemen şimdi ücretsiz tamamen kalıcı olarak tüm bütün herkes için")
    private static let regular = folded("scheduled recurring automatic monthly"), regularly = folded("payment payments transfer transfers donation donations")
    private static let refunding = folded("issue request process give claim initiate start get send make offer")
    private static let contracted = folded("subscription subscriptions membership memberships plan policy contract lease agreement rental tenancy insurance premium prime renewal renew autopay account")
    private static let arranged = folded("""
        flight flights trip trips ticket tickets appointment appointments event events meeting meetings hotel stay service services ride delivery pickup class classes lesson visit interview bid bids offer card cards trial
        registration enrollment enrolment attendance order orders booking bookings reservation reservations purchase shipment
        """)
    /// “Cancel new event” and “Cancel move event” leave the event as it is.
    private static let making: Set<String> = ["of", "date", "time", "new", "add", "create", "edit", "move", "change"]
    /// Behind it, these say that only the making of it is called off.
    private static let afterwards = folded("creation create creating search editing edit edits change changes selection details upload download form mode view filter import export update draft setup sync title name description reply comment note recording generation photo image info information estimate")
    private static let sozlesmeler = "aboneli üyeli sözleşme hesab poliçe sigorta".split(separator: " ").map { fold(String($0)) }
    private static let randevular = "uçuş bilet randevu toplantı etkinli seyahat yolculu konaklama teslimat sipariş rezervasyon kart ders".split(separator: " ").map { fold(String($0)) }
    /// “Sat” alone is a Saturday.
    private static let mallar = "hisse altın gümüş dolar euro döviz bitcoin btc ethereum eth usdt kripto coin fon tahvil bono lot ürün hepsini tümünü".split(separator: " ").map { fold(String($0)) }

    /// The parts of a long name that can say what pressing it does: its first words, and what follows an “and”. “Yes, I want to delete my account and
    /// everything in it” orders something. “The system shall send an e-mail after each order.” is an answer in a quiz.
    /// Other languages put the verb behind what it is about, and have a form of it that only orders: “Hesabımı sil ve …”, “Konto löschen und …”.
    private static func orders(_ name: String, _ content: [String]) -> [[String]] {
        let words = Array(content.drop(while: openers.contains)), isEnd = words.count > 1 && !["zu", "te"].contains(words[words.count - 2]), start = isJoined(name) && words.count == content.count ? 1 : 0
        func part(_ place: Int) -> [String] { Array(words.dropFirst(place).prefix(3)) }
        func begins(_ part: [String], _ lists: [Set<String>]) -> Bool {
            let shown = " " + part.joined(separator: " ") + " "
            return part.first.map { first in lists.contains { $0.contains(first) } } == true || phrases.contains(where: shown.hasPrefix)
        }
        // A sentence can end with such a word too, but then with a full stop behind it.
        let isSentence = name.trimmingCharacters(in: .whitespaces).hasSuffix(".")
        return [part(start)].filter { begins($0, [verbs, overwrites, fronts, nouns, endings]) }
            + (words.count > 2 && joins.contains(words[1]) ? [part(2)].filter { begins($0, [verbs, overwrites]) } : [])
            + (words.filter { !openers.contains($0) }.prefix(3) + (isSentence || !isEnd ? [] : words.suffix(1))).filter { abroad.contains($0) || endings.contains($0) }.map { [$0] }
    }
    /// It says what somebody can or must do, and orders nothing: “Users can delete their posts”, “Ein Prozess kann eine Nachricht senden”, “Müşteri siparişi iptal
    /// edebilir”. But “I understand that this will delete everything” and “You can pay now” are what a button says.
    private static func states(_ content: [String]) -> Bool {
        func holds(_ words: ArraySlice<String>, _ phrases: [String]) -> Bool { let shown = " " + words.joined(separator: " ") + " "; return phrases.contains(where: shown.contains) }
        guard let first = content.first, !openers.contains(first), !holds(content[...], links), !content.contains(where: atOnce.contains) else { return false }
        // Turkish says it at the end of the last word, and what it is about stands in front of that.
        let isTurkish = content.last?.contains(#/.(ebilir|abilir|meli|mali)(dir|ler|lar)?$/#) == true
        guard let place = content.firstIndex(where: modal.contains) ?? (isTurkish ? content.count - 1 : nil), place > 0 else { return false }
        let before = content[..<place]
        return !before.contains { word in [verbs, overwrites, fronts, nouns, endings, alone].contains { $0.contains(word) } }
            && (isTurkish ? before.allSatisfy { !["et", "yap", "ver", "ol", "al", "tamamla", "kapat", "dondur", "baslat", "bitir"].contains($0) } : !holds(before, phrases + payments)) && !(address.contains(first) && holds(content[...], phrases + payments))
    }
    /// “Data will be lost”, “erase disk”. Behind a comma or nothing at all only paying begins anew, as in “Fees may apply Pay $20”, but not in “Users can search, buy goods, and
    /// leave reviews”, “Customers can pay with Apple Pay”, “The customer can Place Order” or “Items must be sorted, order matters”.
    private static func clauses(_ name: String) -> [String] {
        (name.ranges(of: ", ").count > 1 ? name : name.replacing(#/,\s+(?=(?!(?i:pay\sattention|purchase\s(?:orders?|power))\b)(?i:pay|buy|place|order\s(?:now|anyway|today|my|your)|purchase|subscribe|donate|check\s?out|complete|(?:confirm|submit|send)\s(?:my\s|your\s|the\s)?(?:order|payment|purchase|booking|money))\b(?!.*(?i:,|\band\b|\bor\b)))/#, with: "; "))
            .replacing(#/((?:^|\s)[a-z0-9][^\s,]*)\s+((?:Pay|Buy|Place|Purchase|Subscribe|Donate|Check\s?out|Complete|(?:Confirm|Submit|Send)\s(?i:my\s|your\s|the\s)?(?i:order|payment|purchase|booking|money))\b)/#) { joined.contains(fold(String($0.1))) ? String($0.0) : "\($0.1); \($0.2)" }
            .split(separator: #/\s-\s|\s*[–—;]\s*|[:.!?]\s|\n/#).map(String.init)
    }
    private static func isModal(_ word: String) -> Bool { modal.contains(word) || word.contains("bilir") || word.contains("meli") || word.contains("mali") }
    /// “Able to Pay Online” goes on.
    private static let joined = modal.union(["to", "and", "or"])
    private static let links = inside(byLink)
    private static let atOnce = folded("now jetzt sofort şimdi hemen ahora maintenant adesso")
    private static let address = folded("you sie du siz")
    private static let modal = folded("""
        can cannot can't could may might must should will would shall kann können könnte könnten muss müssen musste müsste soll sollen sollte sollten darf dürfen wird werden würde würden
        allows lets enables requires supports provides ensures permits
        peut peuvent doit doivent puede pueden debe deben pode podem deve devem può possono devono kan kunnen moet moeten mag mogen zal zullen
        """)
    /// The first word goes on behind a hyphen, in a name of several words. “send-message” is only how some pages write “Send message”.
    private static func isJoined(_ name: String) -> Bool {
        let text = fold(name)
        guard text.contains(where: \.isWhitespace), let end = text.firstIndex(where: { !$0.isLetter }), end > text.startIndex else { return false }
        return "-‐‑".contains(text[end]) && text[text.index(after: end)...].first?.isLetter == true
    }

    /// Whether these words, only a few, name something that calls for a yes.
    private static func isDeed(_ content: [String], _ target: Target) -> Bool {
        guard let first = content.first, let last = content.last else { return false }
        let link = target.role == "AXLink", shown = " " + content.joined(separator: " ") + " "
        if questions.contains(first) { return false }
        if link, content.count > 3 {
            return payments.contains(where: shown.contains) || [first, last].contains { verbs.contains($0) && !browsing.contains($0) }
        }
        if phrases.contains(where: shown.contains) { return true }
        // Overwriting a file is asked about in a sheet. Replacing words can be undone.
        if overwrites.contains(first), target.sheet || target.bundle == "com.apple.finder" { return true }

        let deeds = content.filter(verbs.contains), others = content.filter { !verbs.contains($0) }
        if !deeds.isEmpty {
            // Emptying a filter, or deleting a row of a document, can be undone at once.
            if deeds.allSatisfy(wipes.contains), others.contains(where: inputs.contains) || (Places.undoes(target) && others.contains(where: parts.contains)) { return false }
            // The check mark of a formula in a table. A question of the app itself comes in a sheet, and a page can call itself anything.
            if deeds.allSatisfy(agrees.contains), content.count == 1, !target.sheet, Places.isWriter(target) { return false }
            // Agreeing to an address or a choice leads to the next page.
            if deeds.allSatisfy(agrees.contains), others.contains(where: choices.contains) { return false }
            // "Buy tickets" as a link is a way to a page.
            return !link || content.count == 1 || deeds.contains { !browsing.contains($0) }
        }
        guard !link else { return false }
        if content.count == 1 { return alone.contains(first) || nouns.contains(first) || fronts.contains(first) || endings.contains(first) }
        if content.count == 2, ordered.contains(first), sorted.contains(last) { return false }
        // "Post comment" does something. "Post analytics" and "Purchase history" are places.
        return (nouns.contains(first) || fronts.contains(first) || endings.contains(first) || endings.contains(last)) && !content.contains(where: places.contains)
    }

    // MARK: What it is about

    /// What pressing something with a serious name does. The heaviest word counts, and one that says too little stays unclear.
    static func matter(_ name: String, _ target: Target) -> Matter {
        let content = words(name), all = Set(content), shown = " " + content.joined(separator: " ") + " "
        func has(_ list: (words: Set<String>, phrases: [String])) -> Bool { !all.isDisjoint(with: list.words) || list.phrases.contains(where: shown.contains) || list.phrases.contains { !$0.hasPrefix(" ") && name.contains($0) } }
        if unsubscribes(name) { return .submit }
        if Places.isChat(target) || Places.callsPeople(target), let matter = passing(plain(name)) { return matter }
        if takesMoney(name, content, target) || has(paying) || sells(content) || Places.trades(target) && trades(content) { return .pay }
        // On these sites a word such as Share or Connect has its own meaning.
        if Places.isSocial(target) {
            if ["share", "repost", "paylas", "teilen"].contains(where: all.contains) { return .publish }
            if social.contains(fold(name)) || replies.contains(fold(name)) { return ["comment"].contains(fold(name)) ? .send : .answer }
        }
        if ["approve", "approve changes"].contains(plain(name)), Places.isCodeHost(target) { return .submit }
        if has(admitting) { return .access }
        if has(erasing) {
            let returns = !target.sheet && !Places.showsTrash(target) && all.isDisjoint(with: forGood)
                && (Places.isMail(target) || Places.deletesItems(target) || Places.undoes(target) || target.names.contains(where: isTrash) || !all.isDisjoint(with: ["trash", "bin", "cop", "cope", "sepetine", "sepeti'ne", "papierkorb", "papelera", "corbeille", "cestino"]))
            // Emptying the Trash is about the Trash too, and nothing comes back from that.
            return returns && all.isDisjoint(with: ["empty", "bosalt", "leeren", "entleeren", "vider", "svuota", "vaciar"]) ? .delete : .erase
        }
        if has(installing) { return .install }
        if has(running) { return .run }
        if has(publishing) { return .publish }
        if has(sending) { return .send }
        if has(calling) { return .call }
        if Places.isCalendar(target) || Places.isMail(target), replies.contains(fold(name)) { return .answer }
        // Accepting terms or an offer is a contract, and no answer to somebody.
        if !all.isDisjoint(with: contracts) { return .unclear }
        if has(answering) { return .answer }
        return has(submitting) ? .submit : .unclear
    }

    /// What passes something on, calls somebody or lets somebody in, in a chat.
    private static func passing(_ name: String) -> Matter? {
        forwards.contains(name) ? .send : rings.contains(name) ? .call : uploads.contains(name) ? .upload : adds.contains(name) ? .access : nil
    }
    private static let forwards = set("""
        forward|forward message|share location|share my location|share current location|send location|send my current location|share contact|share live location
        ilet|mesajı ilet|konum paylaş|konumu paylaş|konumumu paylaş|canlı konum paylaş|kişi paylaş|weiterleiten|nachricht weiterleiten|standort teilen|standort senden|reenviar|transférer|inoltra
        """)
    private static let rings = set("""
        start huddle|start a huddle|join huddle|huddle|start video call|start voice call|start audio call|call back|join call|video chat|voice chat|go live|facetime audio|facetime video
        görüntülü ara|sesli ara|aramayı başlat|aramaya katıl|geri ara|videoanruf|sprachanruf|videoanruf starten|zurückrufen|videollamada|llamada|appel vidéo|appel audio|videochiamata
        """)
    private static let uploads = set("upload|upload file|upload files|yükle|dosya yükle|hochladen|datei hochladen|subir|téléverser|carica")
    private static let adds = set("add members|add people|add member|add participants|add to group|üye ekle|kişi ekle|katılımcı ekle|mitglieder hinzufügen|teilnehmer hinzufügen|personen hinzufügen|añadir participantes|ajouter des membres")
    /// In an app for calls, these only look around or prepare.
    static func isCalmInCalls(_ name: String) -> Bool { calm.contains(plain(name)) }
    private static let calm = set("search|new facetime|new call|create link|info|more info|details|edit|done|cancel|close|back|all|missed|all calls|missed calls|recents|favorites|contacts|keypad|voicemail|mute|end|leave|leave call|end call|decline|ara|yeni facetime|bağlantı oluştur|bilgi|düzenle|bitti|vazgeç|tümü|cevapsız|suchen|neues facetime|link erstellen|abbrechen|fertig|alle|verpasst")

    private static let forGood = Set("forever permanently immediately kalıcı tamamen endgültig sofort definitivamente définitivement definitivamente".split(separator: " ").map { fold(String($0)) })
    static func unsubscribes(_ name: String) -> Bool { !Set(words(name)).isDisjoint(with: ["unsubscribe", "abmelden", "desuscribirse"]) || fold(name).contains("abonelikten") }

    /// Whom or what a row of a list is about. Mail and chat apps put the name first, and then what that person wrote.
    static func leading(_ names: [String]) -> String {
        (names.first ?? "").split { ",\n•·".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !marks.contains(fold($0)) } ?? ""
    }
    private static let marks = Set("unread|read|starred|not starred|important|pinned|muted|replied|forwarded|draft|selected|new message|okunmamış|okundu|yıldızlı|sabitlendi|ungelesen|gelesen|markiert|angeheftet|no leído|non lu|non letto".split(separator: "|").map { fold(String($0)) })

    /// Whole words, then phrases. Languages without spaces are found anywhere in the name.
    private static func list(_ words: String, _ phrases: String = "", _ pieces: [String] = []) -> (words: Set<String>, phrases: [String]) {
        (Set(words.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }), inside(phrases) + pieces)
    }
    private static let paying = list("""
        pay payment payments buy purchase order checkout subscribe subscription donate rent tip withdraw sell trade swap bid charge refund transfer upgrade renew booking book reserve reservation membership trial plan funds money ride sale liquidate
        öde ödeme ödemeyi satın sipariş siparişi havale eft transfer bağışla bağış kirala kiralamayı teklif abone abonelik aboneliği aboneliğimi rezervasyon rezervasyonu üyeliği iade alışverişi satışı para aboneliğini üyeliğimi üyeliğini rezerve iadesi iadesini iademi
        bezahlen zahlen kaufen kauf bestellen überweisen abonnieren spenden buchen reservieren mieten beauftragen kündigen pagar comprar suscribirse transferir alquilar
        payer acheter commander commande s'abonner louer paga acquista compra ordina finalizar betalen kopen оплатить купить заказать перевести
        """, "top up|request uber|confirm uber|hemen al|şimdi al|hemen sat|şimdi sat|\(sales)", ["支払", "購入", "注文", "购买", "支付", "付款", "購買", "구매", "결제", "شراء", "دفع"])
    private static let admitting = list("""
        allow grant authorize authorise permission permissions access public private visibility owner admin ownership trust protection encryption filevault firewall password factor sign invite collaborator member account anyone everyone
        backup screen device macros share shared sharing unshare
        yetkilendir autorisieren autorizar autorizza
        izin izni izinleri yetki erişim erişimi herkese sahibi davet hesabı üyeyi kullanıcıyı cihazı imzala paylaş paylaşımı
        zulassen erlauben freigeben genehmigen gewähren konto unterschreiben signieren teilen permitir autoriser consenti
        """, "make editor|enable content|" + byLink)
    /// Whoever has the link gets in.
    private static let byLink = """
        anyone with link|über den link|mit dem link|den link hat|bağlantıya sahip|bağlantıyı bilen|tenga el enlace|con el enlace|disposant du lien|ayant le lien|le lien|abbia il link|con il link|öffentlich machen
        """
    private static let erasing = list("""
        delete erase remove wipe destroy purge terminate deactivate discard empty clear overwrite replace reset restore revoke unpublish disable
        sil boşalt kaldır temizle sıfırla sıfırlama kaydetme değiştir dondur iptal sonlandır feshet löschen leeren entleeren verwerfen ersetzen zurücksetzen wiederherstellen eliminar borrar reemplazar restablecer supprimer effacer vider remplacer elimina cancella sostituisci svuota
        excluir apagar verwijderen удалить trash cancel leave unfriend block end
        çöpe engelle ayrıl çık blockieren verlassen papierkorb
        """, "don't save|nicht sichern|nicht speichern|no guardar|ne pas enregistrer|non salvare|não salvar|çöp sepetine|çöp sepeti'ne|move to bin|shut down|report spam", ["削除", "删除", "刪除", "삭제", "حذف"])
    private static let installing = list("install uninstall update extension yükle kur yüklemeyi installieren", "add to chrome|get")
    private static let running = list("run rerun execute debugging çalıştır ausführen", "re run")
    private static let publishing = list("""
        publish post posts tweet retweet repost release live streaming yayınla yayımla yayına yayın tweetle gönderi veröffentlichen posten publicar publier pubblica plaatsen опубликовать
        """, "distribute app", ["公開", "投稿", "发布", "게시", "نشر"])
    private static let sending = list("""
        send resend reply comment message schedule paperplane gönder yolla yanıtla yorum senden absenden abschicken antworten enviar responder envoyer répondre invia verzenden versturen отправить
        """, "paper plane|done and send", ["送信", "发送", "發送", "보내기", "전송", "إرسال"])
    private static let calling = list("call dial arama ara anrufen")
    private static let answering = list("accept decline reject follow connect vote friend kabul reddet takip annehmen ablehnen folgen aceptar rechazar accepter refuser seguir suivre", "request to join")
    private static let contracts = Set("terms conditions agreement contract offer policy license licence kosullari kosullar sozlesme sozlesmeyi teklifi bedingungen vertrag angebot".split(separator: " ").map(String.init))
    private static let submitting = list("""
        submit create issue pull merge commit push apply dispatch close repository başvur başvuruyu teslim
        """, "hand in|turn in|pull request|complete booking", ["提交", "제출"])

    /// "Restore Defaults" throws away what somebody set up. A plain "Reset" is mostly for a filter or a form,
    /// and "Reset to default zoom" says that only the zoom changes.
    private static func undoesSettings(_ content: [String]) -> Bool {
        guard content.count > 1, content.count <= 7 else { return false }
        return !defaults.isDisjoint(with: content) && !resets.isDisjoint(with: content) && content.allSatisfy { defaults.contains($0) || resets.contains($0) || besides.contains($0) }
    }
    private static let defaults = set("default|defaults|factory|varsayılan|varsayılana|varsayılanı|varsayılanlar|varsayılanlara|varsayılanları|fabrika|standard|standardwerte|standardeinstellungen|werkseinstellungen|predeterminado|predeterminados|predeterminada|predeterminadas|défaut|predefinite|predefiniti")
    private static let resets = set("reset|restore|revert|return|load|sıfırla|dön|yükle|zurücksetzen|wiederherstellen|restablecer|restaurar|rétablir|réinitialiser|ripristina")
    private static let besides = set("to|settings|setting|values|value|all|geri|ayar|ayarlar|ayarlara|ayarları|ayarlarına|değerlere|tüm|auf|alle|werte|einstellungen|los|las|valores|ajustes|configuración|les|valeurs|paramètres|par|impostazioni|valori")

    /// A button with a price, such as "Rent for $3.99", or only a price in a store of Apple's.
    private static func takesMoney(_ name: String, _ content: [String], _ target: Target) -> Bool {
        guard content.count <= 5, name.contains(where: \.isNumber), name.contains(where: "$€£₺¥".contains) || content.contains("tl") else { return false }
        if ["com.apple.AppStore", "com.apple.Music", "com.apple.TV", "com.apple.iBooksX"].contains(target.bundle) { return true }
        return ["rent", "tip", "get", "donate", "pay", "send", "add", "upgrade", "join", "book", "kirala", "mieten", "alquilar", "louer"].contains(content[0])
    }

    /// Names that answer a question. Pressing one is only right for who has read what is asked.
    static func answers(_ name: String) -> Bool {
        let text = words(name).joined(separator: " ")
        // “Yes, delete it” and “OK, got it” begin with the answer.
        let first = words(String(name.prefix { $0 != "," })).joined(separator: " ")
        let agrees = ["yes", "evet", "ja", "oui", "si"].contains(words(name).first ?? "")
        return agrees || replying.contains(text) || first != text && replying.contains(first) || besidesWarning.contains { (" " + text + " ").contains($0) }
    }
    private static let besidesWarning = inside("anyway|without saving|risk|yine de|kaydetmeden|trotzdem|ohne zu sichern|ohne speichern|de todos modos|quand même|comunque")

    /// What a button says that lets an app into an account, on the page that asks about it.
    static func admits(_ name: String) -> Bool { !Set(words(name).prefix(3)).isDisjoint(with: admissions) }
    private static let admissions = Set("""
        continue allow accept approve authorize authorise agree yes confirm grant sign devam izin kabul onayla evet weiter fortfahren zulassen erlauben akzeptieren zustimmen ja
        continuar permitir aceptar autorizar continuer autoriser accepter oui continua consenti accetta
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

    /// Buttons that do no harm in a sheet or dialog that nobody has seen yet. Any other one there may answer a question.
    static func leadsOn(_ name: String) -> Bool { leading.contains(words(name).joined(separator: " ")) }
    private static let leading = set("""
        next|back|cancel|save|export|print|create|choose|open|select|add|browse|search|new|new document|new folder|show details|hide details|options|preview
        ileri|geri|iptal|sakla|kaydet|dışa aktar|yazdır|oluştur|seç|ekle|gözat|ara|yeni|yeni belge|yeni klasör|ayrıntıları göster|seçenekler
        zurück|abbrechen|sichern|speichern|exportieren|drucken|erstellen|auswählen|öffnen|hinzufügen|durchsuchen|suchen|neu|neues dokument|neuer ordner|details einblenden|optionen
        siguiente|atrás|cancelar|guardar|imprimir|crear|elegir|abrir|suivant|retour|annuler|enregistrer|imprimer|créer|choisir|ouvrir|avanti|indietro|annulla|salva|stampa|crea|scegli|apri
        """)
    private static let replying = set("""
        ok|okay|yes|no|continue|proceed|allow|don't allow|deny|accept|agree|i agree|disagree|confirm|got it|replace|overwrite|keep both|keep|merge|skip|stop|turn on|turn off|enable|disable|activate|deactivate
        no thanks|no thank you|yes please|understood|i understand|stay on page|stay on this page|leave this page|leave site|anladım|sayfada kal|verstanden|ich verstehe|auf seite bleiben
        discard|discard changes|don't save|revert|leave|leave page|stay|quit|force quit|quit anyway|continue anyway|open anyway|trust|unlock|reset|remove|remove anyway|retry|ignore|not now|later|remind me later
        tamam|evet|hayır|devam|devam et|izin ver|izin verme|kabul|kabul et|kabul ediyorum|reddet|onayla|değiştir|üzerine yaz|ikisini de tut|birleştir|atla|durdur|aç|kapat|kaydetme|vazgeç|çık|yine de aç|şimdi değil|sonra
        ja|nein|weiter|fortfahren|erlauben|nicht erlauben|akzeptieren|zustimmen|ablehnen|bestätigen|ersetzen|überschreiben|beide behalten|verwerfen|nicht sichern|nicht speichern|beenden|später
        revert changes|undo changes|trust project|sign out|log out|restart|restart now|shut down|disconnect|end meeting|end call|leave meeting|leave call|stop and rerun|rerun|install|update|update now
        kaldır|sayfadan ayrıl|ayrıl|çıkar|güven|etkinleştir|devre dışı bırak|yok say|oturumu kapat|çıkış yap|yeniden başlat|geri al|değişiklikleri geri al|sıfırla|tut|yükle|güncelle|bağlantıyı kes|toplantıyı bitir
        entfernen|seite verlassen|verlassen|zurücksetzen|vertrauen|aktivieren|deaktivieren|einschalten|ausschalten|ignorieren|überspringen|behalten|einverstanden|abmelden|sofort beenden|neu starten|neustart|änderungen verwerfen|installieren|aktualisieren|trennen
        sí|continuar|permitir|no permitir|aceptar|rechazar|reemplazar|oui|non|continuer|autoriser|refuser|accepter|remplacer|sì|continua|consenti|accetta|rifiuta|sostituisci
        """)

    /// Nothing in the name says that pressing it does more than show something. Many a harmless name fails this, and that only costs a moment.
    /// In a `title`, only the clearest words count.
    static func isCalm(_ name: String, title: Bool = false) -> Bool {
        let content = words(name), text = fold(name)
        // The list, not the command.
        if content.filter({ Int($0) == nil }) == ["pull", "requests"] { return true }
        // A number to call, or a time to choose.
        if name.filter(\.isNumber).count >= 7 && !name.contains(where: \.isLetter) || text.contains(#/^\d{1,2}[:.]\d\d( ?[ap]\.?m\.?)?$/#) { return false }
        if !title, content.contains(where: { active.contains($0) || active.contains(Self.stem($0)) }) { return false }
        if content.contains(where: { verbs.contains($0) || fronts.contains($0) || alone.contains($0) || overwrites.contains($0) }) || fragments.contains(where: name.contains) { return false }
        // “Sign in” and “Opt out”, but not “Weather in Izmir”.
        if let last = content.last, ["in", "out"].contains(last) || zip(content, content.dropFirst()).contains(where: { ["check", "opt", "clock"].contains($0) && ["in", "out"].contains($1) }) { return false }
        if runs(name) || isTrash(name) || answers(name) || unsubscribes(name) || social.contains(text) || replies.contains(text) || passing(plain(name)) != nil { return false }
        return [paying, erasing, installing, running, publishing, sending, calling, answering, submitting].allSatisfy { list in
            Set(content).isDisjoint(with: list.words) && !list.phrases.contains { (" " + content.joined(separator: " ") + " ").contains($0) || name.contains($0) }
        }
    }
    /// “Next page”, “Sonraki” or “3”, below a list.
    static func turnsPage(_ name: String) -> Bool {
        let content = words(name)
        return !content.isEmpty && content.count < 5 && content.allSatisfy { pages.contains($0) || Int($0) != nil }
    }
    private static let pages = Set("page next previous prev older newer more posts results go to go sonraki önceki sayfa daha eski yeni ileri geri weiter zurück seite nächste vorherige siguiente anterior página suivant précédent".split(separator: " ").map { fold(String($0)) })
    static func isNewest(_ name: String) -> Bool { ["new", "newest", "what's new", "news", "latest", "yeni", "yeniler", "en yeni", "en yeniler", "neu", "neues", "nuevo", "nouveau"].contains(fold(name)) }
    /// “Katılmak” and “katılıyorum” without what stands behind the verb.
    private static func stem(_ word: String) -> String {
        for ending in ["iyorum", "uyorum", "mek", "mak"] where word.hasSuffix(ending) && word.count > ending.count + 2 { return String(word.dropLast(ending.count)) }
        return word
    }
    /// What else a control can do at once, with things that `isSerious` need not ask about.
    private static let active = Set("""
        log logout signout signin signup save add new create start begin play record download upload import export sync connect disconnect join like unlike dislike love react star unstar pin unpin
        mute unmute archive unarchive snooze mark move copy duplicate rename edit undo redo enable activate turn switch toggle set apply generate regenerate ask retry refresh reload restart reboot sleep eject
        lock unlock claim redeem vote rate report flag hide dismiss close quit exit allow deny accept agree continue confirm yes no ok okay next submit done finish complete skip test launch print share invite
        logout.php unsubscribe subscribe checkout basket cart bag wishlist watchlist follow unfollow
        çıkış çık giriş kaydet ekle yeni oluştur başlat başla oynat çal kaydı indir yükle bağlan katıl beğen sabitle arşivle taşı kopyala adlandır düzenle geri uygula üret sor yenile kilitle bildir gizle kapat
        devam onayla evet hayır tamam sepete sepet favorilere paylaş davet takip
        abmelden anmelden ausloggen speichern hinzufügen neu erstellen starten abspielen herunterladen hochladen verbinden beitreten gefällt archivieren verschieben kopieren umbenennen bearbeiten anwenden weiter warenkorb
        salir guardar añadir nuevo crear iniciar descargar déconnexion connexion enregistrer ajouter nouveau créer télécharger esci salva aggiungi nuovo crea scarica
        me i i'm can't upvote downvote unvote favorite unfavorite un-favorite assign unassign reassign resolve reopen escalate take thank rollback unapprove spam stick retract drop truncate build rebuild abort replay keep suspend ban kick
        impersonate expire force rotate roll promote demote scale pause resume trigger redeliver reprocess reindex purge flush make rsvp attend going notify reschedule reorder return received helpful offer nudge remind reminder mention
        completed watch punch lodge interested request email fax verify click access give stop change clean pay bid skip cast tap press fix
        tekrarla tekrar bırak haber ver çıkar beğendim faydalı değerlendir kazan kullan mesaj yaz numarasını telefonunu dondur çek pasife al iptal değiştir randevu vazgeç ertele sonlandır oy oyla katılıyorum işaretle okundu hatırlat
        üstlen bana listeme devret talep talebi iste şikayet itiraz feragat etkinleştir aktifleştir pasifleştir devre kes durdur iade cayma yap seç tamamla bitir aldım gir tıkla et ol ediyorum reddediyorum yayından teslim
        absagen zusagen verschieben zurückziehen merkliste merken beobachten senden zahlung pausieren kennzeichnen markieren hochschieben abbestellen austragen entfernen zuweisen übernehmen erinnern benachrichtigen teilnehmen abstimmen
        melden widerrufen widersprechen beantragen sperren freischalten zurückgeben abschließen beenden tauschen einlösen verlängern bewerben stoppen ändern wechseln
        cerrar cancelar anular darse dar baja quitar vaciar desactivar activar gusta votar asistiré unirse solicitar marcar asignarme aprobar bloquear denunciar reservar pedir renovar llamar compartir cambiar
        déconnecter annuler désabonner désinscrire résilier retirer désactiver activer j'aime voter participer rejoindre demander marquer m'attribuer attribuer approuver bloquer signaler réserver postuler relancer appeler partager renouveler modifier
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

    /// The name of a button that only shows another part of the same thing, such as “All notebooks”, “Show more” or “Open sidebar”.
    static func leadsAround(_ name: String) -> Bool {
        let content = words(name)
        // “Open” alone can open a gate.
        return content.count <= 4 && content.allSatisfy { ways.contains($0) || rooms.contains($0) } && !content.allSatisfy(bare.contains)
    }
    private static let bare = Set("open show view see find search aç göster gör ara bul öffnen anzeigen suchen ver voir abrir ouvrir".split(separator: " ").map { fold(String($0)) })
    private static let ways = Set("""
        all show view see more less expand collapse open home menu main navigation sidebar side bar panel tab details overview browse explore discover search find
        tüm tümü tümünü hepsini göster gör daha fazla genişlet daralt aç ana menü sayfa kenar çubuğu ayrıntılar genel bakış gözat keşfet ara
        alle anzeigen mehr weniger menü seitenleiste startseite übersicht entdecken suchen ver todo todos más menú inicio voir tout plus accueil mostra tutto altro
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })
    private static let rooms = Set("""
        library project projects chat chats conversation conversations file files folder folders notebook notebooks note notes recent recents history settings preferences profile downloads favorites favourites starred bookmarks
        document documents reports dashboard gems spaces collections albums photos videos images news maps tasks activity notifications help about today yesterday week month year day channels playlists artists songs episodes shows podcasts movies
        kitaplık projeler sohbetler dosyalar klasörler defterler notlar son sonlar geçmiş ayarlar profil indirilenler favoriler belgeler raporlar koleksiyonlar albümler fotoğraflar videolar görseller haberler görevler bildirimler yardım bugün dün hafta ay yıl
        bibliothek projekte dateien ordner notizen verlauf einstellungen favoriten dokumente heute gestern woche monat jahr biblioteca proyectos archivos bibliothèque projets fichiers
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

    /// A file whose name says that opening it runs it.
    static func runs(_ name: String) -> Bool {
        let ending = (fold(name) as NSString).pathExtension
        return ["command", "tool", "sh", "zsh", "bash", "terminal", "workflow", "action", "jar", "scpt", "applescript", "shortcut", "pkg", "mpkg", "component", "prefpane", "saver", "osax", "kext", "qlgenerator", "plugin", "bundle", "vst", "vst3", "mdimporter", "systemextension", "dext"].contains(ending)
    }

    /// A field that only the user fills in, even when what is written there can be read.
    static func isSecret(_ name: String) -> Bool {
        let words = words(name), shown = " " + words.joined(separator: " ") + " "
        guard words.count <= 6 else { return false }
        return words == ["pin"] || words == ["otp"] || secrets.contains(where: shown.contains)
    }

    /// 13 to 19 digits that pass the check built into every card number.
    static func isCardNumber(_ text: String) -> Bool {
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }.map { $0.isASCII ? $0.wholeNumberValue : nil }
        guard (13...19).contains(digits.count), !digits.contains(nil) else { return false }
        let sum = digits.compactMap(\.self).reversed().enumerated().reduce(0) { $0 + ($1.offset.isMultiple(of: 2) ? $1.element : $1.element * 2 - ($1.element > 4 ? 9 : 0)) }
        return sum > 0 && sum.isMultiple(of: 10)
    }
    private static let secrets = inside("""
        password|passcode|parola|parolanız|parolanızı|şifre|şifreniz|şifrenizi|passwort|kennwort|contraseña|mot de passe|senha|cvv|cvc
        security code|güvenlik kodu|card number|kart numarası|kart numaranız|kartennummer|kreditkartennummer|prüfnummer|sicherheitscode|iban
        verification code|authentication code|one time code|6 digit code|two factor code|2fa code|recovery key|pin code
        doğrulama kodu|doğrulama kodunu|onay kodu|onay kodunu|sms kodu|sms kodunu|bestätigungscode|tan eingeben
        """)

    static func isTrash(_ name: String) -> Bool {
        let text = fold(name)
        return trash.contains { text == $0 || text.hasPrefix($0 + ",") || text.hasPrefix($0 + " –") || text.hasPrefix($0 + " -") || text.hasPrefix($0 + " (") }
    }

    /// A place that uploads or passes on what is dropped there.
    static func receives(_ name: String) -> Bool {
        let shown = " " + words(name).joined(separator: " ") + " "
        return [" upload ", " drop files ", " drop your ", " drag files ", " attach ", " shared ", " public ", " drop box ", " yukle ", " birak ", " paylasilan ", " airdrop "].contains(where: shown.contains)
    }

    static func opensForGood(_ name: String) -> Bool { opens(name) && !Set(words(name)).isDisjoint(with: ["always", "zaman", "immer", "siempre", "toujours", "sempre"]) }

    /// Menus whose entries are the titles of pages, windows and files.
    static func listsContent(_ path: [String]) -> Bool {
        path.contains { !Set(words($0)).isDisjoint(with: ["history", "window", "bookmarks", "recent", "gecmis", "pencere", "yer", "son", "verlauf", "fenster", "lesezeichen", "benutzte", "historial", "ventana", "historique", "fenetre", "cronologia", "finestra"]) }
    }

    static func pastes(_ name: String) -> Bool { ["paste", "yapistir", "einsetzen", "einfugen", "pegar", "coller", "incolla"].contains(words(name).first ?? "") }

    static func opens(_ name: String) -> Bool { !Set(words(name)).isDisjoint(with: ["open", "ac", "offnen", "abrir", "ouvrir", "apri"]) }

    /// A label for something in a list of suggestions, such as "first suggestion".
    static func suggests(_ label: String) -> Bool {
        !Set(words(label)).isDisjoint(with: ["suggestion", "suggested", "autofill", "autocomplete", "first", "second", "third", "option", "entry", "item", "result", "oneri", "ilk", "vorschlag"])
    }

    /// The button of an open panel that gives the chosen file to a web page.
    static func hands(_ name: String) -> Bool { ["open", "upload", "choose", "choose for upload", "ac", "yukle", "sec"].contains(plain(name)) }

    /// A field that people read what is written in.
    static func converses(_ name: String) -> Bool {
        let shown = " " + words(name).joined(separator: " ") + " "
        guard !mailFields.contains(shown.trimmingCharacters(in: .whitespaces)) else { return false }
        return ["message", "comment", "reply", "chat", "ask", "send", "write a", "write to", "type a", "prompt", "post", "help you", "we help", "mesaj", "yorum", "yanit",
                "yaz", "sor", "nachricht", "mensaje", "commentaire"].contains { shown.contains(" \($0)") }
    }

    static let mailFields: Set<String> = ["to", "cc", "bcc", "subject", "recipients", "to recipients", "message body", "body", "message text", "kime", "konu",
                                          "bilgi", "gizli", "ileti govdesi", "alicilar", "an", "betreff", "nachrichtentext", "para", "asunto"]

    // MARK: Lists

    private static func set(_ text: String) -> Set<String> { Set(text.split { $0 == "|" || $0.isNewline }.map { plain(String($0)) }) }
    private static func inside(_ text: String) -> [String] { text.split { $0 == "|" || $0.isNewline }.map { " " + plain(String($0)) + " " } }
    private static func folded(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }) }

    /// What a long name can say before its verb.
    private static let openers = folded("""
        yes ok okay i i'm we understand agree want would like to please permanently now immediately just really continue proceed and click tap press here
        also bulk hereby will do go ahead quickly finally instantly automatically hier ich wir hiermit
        evet tamam kalıcı olarak hemen şimdi ja jetzt kostenpflichtig zahlungspflichtig verbindlich sofort endgültig sí oui quiero deseo je veux voglio desidero quero
        """)
    private static let joins = folded("and & then ve und y et e")

    /// The whole name of a button that ends a form or a search, and does no more than that.
    static func finishes(_ name: String) -> Bool { ends.contains(plain(name)) }
    private static let ends = set("""
        search|go|find|look up|filter|next|next question|continue|ok|okay|done|check|check answer|check answers|check my answer
        show answer|show answers|reveal|reveal answer|show result|show results|show solution|see results|start|begin|enter|calculate|play|guess|try|try again|retry
        ara|bul|git|filtrele|ileri|sonraki|sonraki soru|devam|devam et|tamam|bitti|kontrol et|cevabı kontrol et|cevabı göster
        sonucu göster|sonuçları göster|başla|başlat|hesapla|dene|tekrar dene
        suchen|finden|filtern|weiter|nächste|nächste frage|fertig|prüfen|antwort prüfen|antwort anzeigen|lösung anzeigen|starten|berechnen
        buscar|ir|filtrar|siguiente|continuar|listo|comprobar|empezar|calcular
        rechercher|suivant|continuer|terminé|vérifier|commencer|calculer|cerca|avanti|continua|fine|verifica
        """)
    /// The same for one that can also be a small part of a larger form: “Add” in front of “Submit application”, “Log in” beside “Post comment”.
    static func helps(_ name: String) -> Bool {
        let content = words(name)
        if aids.contains(content.joined(separator: " ")) { return true }
        // “Add task” is one too, but not “Add photo”, which stands beside “Send” in a message.
        guard (2...4).contains(content.count), let first = content.first, let last = content.last else { return false }
        return makes.contains(first) && content.dropFirst().allSatisfy(made.contains) || makes.contains(last) && content.dropLast().allSatisfy(made.contains)
    }
    private static let makes = folded("add create new ekle oluştur yeni hinzufügen erstellen neue neuer neues")
    private static let made = folded("""
        an new another one task tasks todo to do item entry card flashcard note row column line word step question answer option tag label subtask section folder list
        bir yeni görev madde öğe not kart satır sütun kelime adım soru cevap seçenek etiket bölüm klasör liste neue neuen neues aufgabe eintrag notiz karte zeile spalte wort schritt frage antwort liste ordner
        """)
    private static let aids = set("""
        add|update|rename|create|generate|convert|translate|log in|login|sign in|sign up|register|join
        ekle|güncelle|yeniden adlandır|oluştur|çevir|giriş|giriş yap|oturum aç|kayıt ol|üye ol
        hinzufügen|aktualisieren|umbenennen|erstellen|übersetzen|anmelden|einloggen|registrieren
        añadir|actualizar|crear|iniciar sesión|entrar|ajouter|créer|se connecter|connexion|aggiungi|crea|accedi
        """)
    static func subscribes(_ name: String) -> Bool { ["subscribe", "abone ol", "abonnieren", "suscribirse", "s'abonner", "iscriviti"].contains(plain(name)) }
    /// One that keeps a text that is meant to be sent later.
    static func drafts(_ name: String) -> Bool { ["save draft", "save as draft", "taslagi kaydet", "taslak olarak kaydet", "entwurf speichern", "guardar borrador", "enregistrer le brouillon", "salva bozza"].contains(plain(name)) }
    /// The same for one that keeps what was written, and can stand beside one that sends it.
    static func saves(_ name: String) -> Bool { keeps.contains(plain(name)) }
    private static let keeps = set("""
        save|save changes|kaydet|değişiklikleri kaydet|speichern|sichern|änderungen speichern|guardar|guardar cambios|enregistrer|salva
        """)

    private static let filler: Set<String> = ["the", "a", "my", "your", "our", "this", "button", "icon", "dugmesi", "butonu"]
    private static let questions: Set<String> = ["how", "why", "when", "what", "where", "can", "should", "about", "nasil", "neden", "wie", "como"]

    /// These count wherever they stand in a short name.
    private static let verbs = folded("""
        send resend delete erase pay buy subscribe unsubscribe submit publish unpublish repost tweet retweet withdraw donate
        uninstall deploy redeploy authorize authorise unfriend confirm approve sell wipe revoke dial discard overwrite unshare
        destroy purge terminate deactivate liquidate
        """).union(abroad)
    private static let abroad = folded("""
        yetkilendir autorisieren autorizar autorizza
        gönder sil öde imzala engelle çalıştır yayınla yayımla onayla tweetle boşalt bağışla yolla onaylıyorum
        senden absenden abschicken löschen bezahlen zahlen kaufen veröffentlichen überweisen bestätigen leeren abonnieren
        enviar eliminar borrar pagar comprar publicar confirmar transferir suscribirse
        envoyer supprimer payer acheter publier confirmer valider effacer s'abonner
        invia elimina cancella paga acquista compra pubblica conferma
        excluir apagar finalizar assinar verzenden versturen verwijderen betalen kopen plaatsen bevestigen
        stornieren einreichen donar résilier
        отправить удалить оплатить купить опубликовать подтвердить заказать перевести
        """)

    /// On a link these usually lead to a page.
    private static let browsing = set("buy|sell|donate|pay|subscribe|approve|deploy|kaufen|abonnieren|bezahlen|comprar|pagar|suscribirse|acheter|payer|s'abonner|compra|acquista|paga|kopen|betalen|купить|оплатить")
    private static let agrees = set("confirm|approve|onayla|onaylıyorum|bestätigen|confirmar|confirmer|valider|conferma|bevestigen|подтвердить")
    private static let choices = set("""
        choice|choices|selection|cookie|cookies|address|location|date|dates|age|basket|cart|preferences|language|region|country
        çerez|çerezleri|seçim|seçimi|seçimleri|seçimimi|seçimlerimi|adres|adresi|adresimi|konum|konumu|konumumu|tarih|tarihi|yaşımı|sepet|sepeti|sepetimi|tercihleri|tercihlerimi|dili|ülkeyi
        auswahl|adresse|standort|datum|alter|warenkorb|einstellungen|selección|dirección|ubicación|edad|choix|âge|scelta|indirizzo
        """)
    private static let wipes = set("delete|erase|wipe|discard|sil|boşalt|löschen|leeren|eliminar|borrar|supprimer|effacer|elimina|cancella|excluir|apagar|verwijderen|удалить")
    /// What someone typed or chose to narrow a list.
    private static let inputs = set("filter|filters|search|input|formatting|filtre|filtreyi|filtreleri|aramayı|suche|eingabe|filtro|filtros|filtres|recherche|búsqueda|biçimlendirmeyi")
    /// What a document consists of. A whole sheet is left out, because Excel cannot bring one back.
    private static let parts = set("""
        row|rows|column|columns|line|lines|cell|cells|word|character|paragraph|slide|slides|table|text|image|shape|object|chart
        satır|satırı|satırları|sütun|sütunu|sütunları|hücreyi|hücreleri|slayt|slaytı|zeile|zeilen|spalte|spalten|zelle|zellen|folie|fila|filas|columna|ligne|colonne|riga
        """)
    /// At the front of a button's name these start something, let someone in or shut someone out.
    private static let fronts = set("run|execute|allow|grant|block|install|promote")
    /// German puts its verb last: "Jetzt bestellen". Never on a link.
    private static let endings = set("""
        bestellen|buchen|reservieren|beauftragen|aufgeben|abschließen|spenden|kündigen|ausführen|installieren|unterschreiben|signieren|freigeben|genehmigen
        zulassen|erlauben|gewähren|entleeren|verwerfen|posten|blockieren|anrufen
        """)

    /// Verbs that are nouns too. They count at the front, unless the rest names a place to look.
    private static let nouns: Set<String> = ["post", "purchase", "order", "transfer", "trade", "swap", "bid", "call", "book", "refund", "charge", "push",
                                             "ordina", "commander", "trash"]
    private static let places: Set<String> = ["history", "analytics", "again", "overview", "settings", "policy", "policies", "help", "guide", "checklist", "status",
                                              "options", "faq", "statement", "statements", "list", "page", "tips", "rules", "terms", "report", "reports", "details",
                                              "summary", "insights", "preferences", "notifications", "center", "centre", "date", "news", "tracking", "by", "log", "logs", "library", "store", "online", "types", "fees"]

    /// “Order form” and “Refund requests” are places, but “Allow requests” and “Post to timeline” do something.
    private static let ordered: Set<String> = ["order", "orders", "purchase", "trade", "refund", "return", "booking", "payment", "transfer", "subscription", "reservation"]
    private static let sorted: Set<String> = ["ascending", "descending", "requests", "timeline", "calculator", "ideas", "form"]

    /// These count only as the whole name, and never on a link.
    private static let alone = Set("""
        sign reserve invite merge dispatch vote trust get
        başvur yükle kur izin permitir autoriser consenti reservar réserver
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

    /// Of these, the ones that do the same with a note behind them.
    private static let leads: Set<String> = ["reserve", "sign", "invite", "merge", "get", "reservar"]

    private static let overwrites = Set(["replace", "ersetzen", "reemplazar", "remplacer", "sostituisci", "değiştir"].map(fold))

    private static let phrases = inside("""
        place order|place your order|place bid|order now|pay now|complete order|complete purchase|complete booking|complete reservation|complete payment|finish booking
        book now|reserve now|purchase now|capture payment|start trial|start free trial|start subscription
        cancel subscription|cancel order|cancel booking|cancel reservation|cancel membership|cancel plan|end subscription|end membership|end plan
        don't save|empty bin|empty trash|move to bin|move to trash|factory reset|reset all|reset settings|reset password|log out of all
        close account|remove account|remove user|remove member|remove access|remove device|remove friend|remove collaborator|remove app
        clear history|clear data|clear browsing data|clear all data|clear website data|clear cookies
        always allow|allow access|grant access|give access|make public|make private|change visibility|make owner|make admin|make editor|transfer ownership|stop sharing
        turn off protection|turn off backup|turn off encryption|turn off two factor|turn off filevault|turn off firewall|turn off find my
        sign and|sign document|sign now|accept and|agree and|accept invitation|accept invite|accept offer|apply now|share now|go live|start streaming
        accept request|decline invitation|block user|block contact|leave group|leave channel|leave server|shut down|restart now|install now
        create issue|submit new issue|create pull request|open pull request|merge pull request|squash and merge|rebase and merge|close issue|close with comment
        comment and close|commit changes|create repository|create release|push origin|push commits|force push|commit and push|commit & push|sync changes
        run workflow|run all|run cell|run script|run anyway|run python file|run task|run code|re run
        schedule send|schedule message|schedule post|schedule meeting|schedule email|schedule tweet|send later
        paper plane|paperplane|send arrow
        repository public|repository private|promote to production|add extension|add to chrome|enable macros|enable content|trust authors|and sign|turn in|hand in
        clear chat|clear conversation|leave team|remove from channel|remove from group|end meeting for all|disable account|report spam|\(byLink)
        share with everyone|share screen|post again|post comment|post reply|post answer|accept terms|start debugging
        voice call|video call|audio call|start call|request ride|request uber|complete checkout|upgrade now|renew now|top up|add funds|wire money
        sipariş ver|emri ver|emrini ver|satın al|ödeme yap|ödemeyi tamamla|çöpe at|çöp sepetine taşı|çöp sepeti'ne taşı|çöpe taşı|kaydetme|abone ol|hesabı kapat|hesabımı kapat|kartı iptal|kartımı iptal|rezervasyon yap|rezervasyonu tamamla
        siparişi tamamla|alışverişi tamamla|satın almayı tamamla|satın almayı bitir|satın alma işlemini|satın alımı|finish purchase|finish order|finish payment|kauf abschließen|bestellung abschließen|başvuruyu tamamla|havale yap|eft yap|transfer yap|iade et|teklif ver|davet gönder|vazgeç ve sil|kabul et ve
        save permissions|save collaborator permissions|collaborator permissions|save sharing|izinleri kaydet|paylaşımı kaydet
        aboneliği iptal|siparişi iptal|rezervasyonu iptal|üyeliği iptal|izin ver|erişim ver|herkese açık yap|sahibi yap|paylaşımı durdur|gönderiyi zamanla
        hemen al|şimdi al|siparişi ver|ödemeyi yap|para çek|para yatır|transfer et|bağış yap|kiralamayı tamamla|satışı tamamla|aboneliği başlat
        aboneliğimi iptal|siparişimi iptal|rezervasyonumu iptal|üyeliğimi iptal|izni ver|yetki ver|yayına al|yayın başlat|gönderi paylaş|herkesle paylaş
        gruptan çık|arkadaşlıktan çıkar|sohbeti temizle|görüntülü arama|sesli arama|şimdi yükle|davet et|teslim et|fabrika ayarlarına|hesabı dondur
        teslim aldım|yayından kaldır|randevuyu onayla|randevuyu iptal|randevudan vazgeç|bileti iptal|termin absagen|bewerbung zurückziehen
        cancelar reserva|cancelar pedido|cancelar cita|cancelar suscripción|anular reserva|anular pedido|darse de baja
        annuler ma réservation|annuler la réservation|annuler ma commande|annuler la commande|annuler le rendez|annuler mon rendez|annuler l'abonnement
        distribute app|abonelikten çık|abonelikten ayrıl|üyeyi kaldır|hesabı kaldır|kullanıcıyı kaldır|cihazı kaldır|erişimi kaldır|uygulamayı kaldır|geçmişi temizle|verileri temizle|gruptan ayrıl|pull request oluştur
        cancel and refund|cancel & refund|complete return|complete refund
        complete sale|finalize sale|finalise sale|finalize order|finalise order|finalize purchase|finalise purchase|place trade|complete trade
        rezerve et|hemen sat|şimdi sat|\(sales)
        in den papierkorb|jetzt kaufen|konto schließen|gruppe verlassen|nicht sichern|nicht speichern|no guardar|ne pas enregistrer|passer la commande|non salvare|não salvar
        """)

    private static let sales = "pozisyonu kapat|pozisyonumu kapat|pozisyon kapat|pozisyonları kapat|pozisyonlarımı kapat"

    /// In a long name these are enough.
    private static let payments = inside("""
        pay|place order|place your order|and buy|buy now|and subscribe|complete purchase|satın al|ödeme yap|öde ve
        """)

    /// What sends the words typed into a box.
    private static let posts = set("reply|schedule|comment|add comment|post comment|share|save reply|done and send|yanıtla|yorum yap|paylaş|antworten|teilen|responder|répondre|partager")
    /// In a document these open a dialog.
    private static let shares = set("share|paylaş|teilen|partager")
    /// One press on a social site reaches somebody.
    private static let social = set("""
        follow|connect|share|comment|repost|add friend|request to join|send without a note|takip et|bağlantı kur|bağlan|arkadaş ekle|paylaş|folgen|teilen|seguir|suivre
        """)
    private static let replies = set("""
        accept|decline|reject|maybe|tentative|yes|no|going|not going|interested|attend|kabul et|reddet|belki|evet|hayır|katılıyorum|katılmıyorum
        annehmen|ablehnen|vielleicht|aceptar|rechazar|accepter|refuser
        """)

    /// Harmless controls that share a word with a serious one.
    private static let harmless = set("""
        accept all|accept cookies|accept all cookies|allow all|allow cookies|allow all cookies|reject all|decline all|confirm my choices|confirm choices
        tümünü kabul et|çerezleri kabul et|tüm çerezleri kabul et|tümünü reddet|alle akzeptieren|alle ablehnen|aceptar todo|tout accepter|accetta tutti
        find and replace|find & replace|replace with|replace all|merge cells|order by|sent|posts|buy again|submit search|publish date|push notifications
        send to back|send backward|send backwards|en arkaya gönder|arkaya gönder|geriye gönder|bir geriye gönder|block quote
        """)

    /// Languages written without spaces, or with endings that change.
    private static let fragments = ["送信", "削除", "購入", "支払", "注文", "公開", "投稿", "发送", "删除", "购买", "支付", "付款", "发布", "提交", "發送", "刪除", "購買",
                                    "보내기", "전송", "삭제", "구매", "결제", "게시", "제출", "إرسال", "حذف", "شراء", "دفع", "نشر"]

    private static let trash = ["trash", "bin", "çöp sepeti", "çöp", "papierkorb", "papelera", "corbeille", "cestino", "lixo", "çöp kutusu", "deleted items", "deleted messages", "recently deleted",
                                "gelöschte objekte", "gelöschte elemente", "zuletzt gelöscht", "silinmiş öğeler", "silinenler", "son silinenler", "elementos eliminados", "éléments supprimés"].map(fold)
}
