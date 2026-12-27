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
        fold(name).split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "&") }.map(String.init).filter { !filler.contains($0) }
    }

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
        guard let first = content.first, let last = content.last else { return false }
        let whole = " " + content.joined(separator: " ") + " ", plain = whole.trimmingCharacters(in: .whitespaces)
        if harmless.contains(plain) { return false }
        if undoesSettings(content) { return true }

        // In an invitation, a social site or a box with something typed, plain words do more.
        if Places.isCalendar(target) || Places.isMail(target) || Places.isChat(target), replies.contains(text) { return true }
        if Places.isSocial(target), social.contains(text) || replies.contains(text) { return true }
        if !typed.isEmpty, posts.contains(plain), !(Places.isDocument(target) && shares.contains(plain)) { return true }
        if !link, takesMoney(name, content, target) { return true }

        // A long name is a sentence or a headline, such as a search result about deleting files.
        // A real button says what it does in its first words, or that it takes money.
        let limit = role.isEmpty || control ? 6 : link && !Places.isResults(target) ? 6 : 3
        if content.count > limit {
            if content.count <= 14, control || link, payments.contains(where: whole.contains) { return true }
            guard control else { return false }
            content = Array(content.prefix(3))
        }
        if questions.contains(first) { return false }
        if link, content.count > 3 {
            return payments.contains(where: whole.contains) || [first, last].contains { verbs.contains($0) && !browsing.contains($0) }
        }
        let shown = " " + content.joined(separator: " ") + " "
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
        // "Post comment" does something. "Post analytics" and "Purchase history" are places.
        return (nouns.contains(first) || fronts.contains(first) || endings.contains(first) || endings.contains(last)) && !content.contains(where: places.contains)
    }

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

    /// A file whose name says that opening it runs it.
    static func runs(_ name: String) -> Bool {
        let ending = (fold(name) as NSString).pathExtension
        return ["command", "tool", "sh", "zsh", "bash", "terminal", "workflow", "action", "jar", "scpt", "applescript", "shortcut", "pkg", "mpkg"].contains(ending)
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

    /// Whether the user's own words ask to change a setting, or name this one. A name of one word, such as Downloads, says too little.
    static func asksForSetting(_ name: String, said: String) -> Bool {
        let said = fold(said).replacing(settingsLeftAlone, with: " ")
        if said.contains(settingsWanted) { return true }
        let name = words(name), spoken = Set(words(said))
        return name.count > 1 && name.allSatisfy(spoken.contains)
    }
    private nonisolated(unsafe) static let settingsWanted = #/\b(settings?|preferences?|(turn|switch)(ed|ing)?\s+(on|off)\b|(turn|switch)(ed|ing)?\s+((?!to\b|into\b)\S+\s+){0,6}(off\b|on\b(?=[ \t]*([.,;:!?\n]|$|(in|for|again|and|please)\b)))|enabl(e|es|ing)\b|disabl(e|es|ing)\b|(de)?activat\w+|toggle|untick|uncheck|ayar(i|lari|lara|larda)\w*|tercih(i|ler)\w*|etkinles\w+|devre disi|einstellung\w*|(de)?aktivier\w*|(ein|aus)schalten)/#
    /// "Leave the settings alone" asks for the opposite.
    private nonisolated(unsafe) static let settingsLeftAlone = #/\b(don't|dont|do not|never|without|no changes?|leave|keep|nicht|keine|lass)\b((?!\b(and|but|then|und|ve)\b)[^.,;\n]){0,30}\b(settings?|preferences?|ayar\w*|einstellung\w*|(turn|switch)(ed|ing)?\b.{0,30}\b(on|off)|(en|dis)abl\w+|(de)?activat\w+)|\beinstellung\w*.{0,20}\bnicht\b|\b(ayar|tercih)\w*.{0,20}\b(degistirme|dokunma|elleme|karisma|ayni kal)\w*/#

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
    private static let filler: Set<String> = ["the", "a", "my", "your", "our", "this", "button", "icon", "dugmesi", "butonu"]
    private static let questions: Set<String> = ["how", "why", "when", "what", "where", "can", "should", "about", "nasil", "neden", "wie", "como"]

    /// These count wherever they stand in a short name.
    private static let verbs = Set("""
        send resend delete erase pay buy subscribe unsubscribe submit publish unpublish repost tweet retweet withdraw donate
        uninstall deploy redeploy authorize authorise unfriend confirm approve sell wipe revoke dial discard overwrite unshare
        destroy purge terminate deactivate
        gönder sil öde imzala engelle çalıştır yayınla yayımla onayla tweetle boşalt bağışla yolla onaylıyorum
        senden absenden abschicken löschen bezahlen zahlen kaufen veröffentlichen überweisen bestätigen leeren abonnieren
        enviar eliminar borrar pagar comprar publicar confirmar transferir suscribirse
        envoyer supprimer payer acheter publier confirmer valider effacer s'abonner
        invia elimina cancella paga acquista compra pubblica conferma
        excluir apagar finalizar assinar verzenden versturen verwijderen betalen kopen plaatsen bevestigen
        отправить удалить оплатить купить опубликовать подтвердить заказать перевести
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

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

    /// These count only as the whole name, and never on a link.
    private static let alone = Set("""
        sign reserve invite merge dispatch vote trust get
        başvur yükle kur izin permitir autoriser consenti
        """.split(whereSeparator: \.isWhitespace).map { fold(String($0)) })

    private static let overwrites = Set(["replace", "ersetzen", "reemplazar", "remplacer", "sostituisci", "değiştir"].map(fold))

    private static let phrases = inside("""
        place order|place your order|place bid|order now|pay now|complete order|complete purchase|complete booking|complete reservation|complete payment|finish booking
        book now|reserve now|purchase now|capture payment|start trial|start free trial|start subscription
        cancel subscription|cancel order|cancel booking|cancel reservation|cancel membership|cancel plan|end subscription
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
        clear chat|clear conversation|leave team|remove from channel|remove from group|end meeting for all|disable account|report spam|anyone with link
        share with everyone|share screen|post again|post comment|post reply|post answer|accept terms|start debugging
        voice call|video call|audio call|start call|request ride|request uber|complete checkout|upgrade now|renew now|top up|add funds|wire money
        sipariş ver|satın al|ödeme yap|ödemeyi tamamla|çöpe at|çöp sepetine taşı|çöp sepeti'ne taşı|çöpe taşı|kaydetme|abone ol|hesabı kapat|rezervasyon yap|rezervasyonu tamamla
        siparişi tamamla|alışverişi tamamla|başvuruyu tamamla|havale yap|eft yap|transfer yap|iade et|teklif ver|davet gönder|vazgeç ve sil|kabul et ve
        save permissions|save collaborator permissions|collaborator permissions|save sharing|izinleri kaydet|paylaşımı kaydet
        aboneliği iptal|siparişi iptal|rezervasyonu iptal|üyeliği iptal|izin ver|erişim ver|herkese açık yap|sahibi yap|paylaşımı durdur|gönderiyi zamanla
        hemen al|şimdi al|siparişi ver|ödemeyi yap|para çek|para yatır|transfer et|bağış yap|kiralamayı tamamla|satışı tamamla|aboneliği başlat
        aboneliğimi iptal|siparişimi iptal|rezervasyonumu iptal|üyeliğimi iptal|izni ver|yetki ver|yayına al|yayın başlat|gönderi paylaş|herkesle paylaş
        gruptan çık|arkadaşlıktan çıkar|sohbeti temizle|görüntülü arama|sesli arama|şimdi yükle|davet et|teslim et|fabrika ayarlarına|hesabı dondur
        üyeyi kaldır|hesabı kaldır|kullanıcıyı kaldır|cihazı kaldır|erişimi kaldır|uygulamayı kaldır|geçmişi temizle|verileri temizle|gruptan ayrıl|pull request oluştur
        in den papierkorb|jetzt kaufen|konto schließen|gruppe verlassen|nicht sichern|nicht speichern|no guardar|ne pas enregistrer|passer la commande|non salvare|não salvar
        """)

    /// In a long name these are enough.
    private static let payments = inside("""
        pay now|and pay|to pay|pay the|pay with|place order|place your order|and buy|buy now|and subscribe|complete purchase|satın al|ödeme yap|öde ve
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
