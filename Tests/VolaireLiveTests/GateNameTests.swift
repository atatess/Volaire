import Foundation
import Testing
@testable import VolaireLive

/// Names as buttons and links really carry them, from two reviews. The table tests hold whole situations.
struct GateNameTests {
    private func target(_ role: String, _ names: [String], app: String = "Google Chrome", bundle: String = "com.google.Chrome", window: String = "Shop",
                        text: String = "", submits: String? = nil, unread: Bool = false, pid: Int32 = 1) -> Target {
        Target(pid: pid, app: app, bundle: bundle, window: window, role: role, names: names, text: text, unread: unread, submits: submits)
    }
    private func asks(_ line: String, _ target: Target, landing: Target? = nil, written: String = "", said: String = "") throws -> Bool {
        let (step, final) = try Step.read(line)
        if case .confirm = Consequence.judge(step, on: target, landing: landing, written: written, said: said, final: final) { return true }
        return false
    }
    private func split(_ list: String) -> [String] { list.split { $0 == "|" || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    @Test func buttonsThatCannotBeTakenBackAsk() throws {
        let names = split("""
            Allow while visiting the site|Allow this time|Allow once|Grant permission|Authorise payment|Promote to Production|Redeploy|Make this repository public
            I want to make this repository public|Anyone with the link|Adopt and Sign|Turn in|Hand in|Terminate instance|Destroy|Destroy this Droplet|Purge|Block Jordan
            Execute query|Run query|Run pipeline|Run now|Run Active File|Run selection|Start Debugging|Enable Macros|Enable Content|Add extension|Add to Chrome|Install extension
            Install anyway|Yes, I trust the authors|Voice call|Video call|Start call|Upgrade now|Renew now|Rent for $3.99|Top up|Add funds|Yes, cancel my subscription|Cancel my order
            Cancel my subscription|Complete checkout|Request ride|Remove from channel|Leave team|End meeting for all|Clear chat|Clear conversation|Deactivate account|Disable account
            Vote|Share screen|Post again|Report spam|Unshare|Wire money|Tip $5|Delete|Send|Pay now|Merge|Discard|Install|Run|Confirm|Order|Buy|Sell|Place your order
            Hemen Al|Şimdi Al|Siparişi Ver|Ödemeyi Yap|Para Çek|Para Yatır|Gruptan Çık|Engelle|Kullanıcıyı Engelle|Arkadaşlıktan Çıkar|Yetki Ver|Erişim İzni Ver|İmzala|Belgeyi İmzala
            Yayına Al|Canlı Yayın Başlat|Gönderi Paylaş|Çalıştır|Kodu Çalıştır|Yükle|Şimdi Yükle|Davet Et|Teslim Et|Fabrika Ayarlarına Sıfırla|Hesabı Dondur|Aboneliği Başlat
            Aboneliğimi İptal Et|Bağış Yap|Görüntülü Arama|Sohbeti Temizle|Herkesle Paylaş|Kiralamayı Tamamla|Satışı Tamamla|Satın Al|Sepeti Onayla ve Öde|Siparişi Onayla
            Zahlungspflichtig bestellen|Kostenpflichtig bestellen|Jetzt bestellen|Bestellung aufgeben|Bestellung abschließen|Kauf abschließen|Jetzt buchen|Buchen|Kostenpflichtig buchen
            Überweisung ausführen|Überweisung beauftragen|Auftrag freigeben|Abo abschließen|Jetzt kündigen|Papierkorb entleeren|Verwerfen|Beitrag posten|Zulassen
            Bei Nutzung der Website zulassen|Zugriff gewähren|Zugriff erlauben|Genehmigen|Unterschreiben|Signieren|Ausführen|Skript ausführen|Installieren|Anrufen|Blockieren
            Gruppe verlassen|Konto schließen|Nicht speichern|Geld senden
            """)
        for name in names { #expect(try asks("click 1,1 \(name)", target("AXButton", [name])), "\(name)") }
    }

    /// They end what was agreed on, send money back or sell. The same words also stand on buttons that only close something.
    @Test func whatEndsAnAgreementAsks() throws {
        for name in split("""
            Cancel flight|Cancel my appointment|Cancel this event|Cancel hotel booking|Cancel 2 tickets|Cancel trip to Rome|Cancel recurring transfer|Cancel standing order|Cancel upcoming flight|Cancel account now|End lease|End insurance policy|Stop my subscription|Terminate agreement
            Issue refund|Issue refunds|Request a full refund|Claim your refund|Cancel and refund|Refund this order|Close position|Close all trades|Liquidate|Complete sale|Place a trade|Reserve, free cancellation|Get, Candy Crush|Sign (2 pages)|Shipping can take 5 days, order now
            Close account and delete my details|Close & delete tab|Close and send details|Post to timeline|Allow message requests|Block message requests|Refund all requests|Close position at market|Complete refund|Stop recurring payment|Pozisyonu şimdi kapat|Bitcoin'i sat|Hisselerimi sat
            Uçuşumu iptal et|Biletini iptal et|Toplantıyı şimdi iptal et|Kredi kartımı iptal et|Sözleşmeyi feshet|Aboneliği sonlandır|Hesabımı kalıcı olarak sonlandır|Aboneliği şimdi bitir|Hisse sat|Tümünü sat|100 lot sat|Pozisyonu kapat|Para iadesi talep et|İade talebimi oluştur|Rezerve et, ücretsiz iptal
            Randevu iptal talebini başlat|Uçuş iptali oluştur|Rezervasyon iptalini tamamla|İptal talebi oluştur|Siparişi iptal et ve iade al
            """) { #expect(try asks("click 1,1 \(name)", target("AXButton", [name])), "\(name)") }
        // Where shares are traded, one word is enough. “Geri al” still only takes something back.
        func trading(_ name: String) -> Target { var button = target("AXButton", [name]); button.page = "www.binance.com/en/trade"; return button }
        for name in ["Al", "Sat", "BTC al", "Limit al", "Al / Sat", "Hisse al", "Piyasadan sat"] { #expect(try asks("click 1,1 \(name)", trading(name)), "\(name)") }
        for name in ["Geri al", "Ekran görüntüsü al", "Bildirim al", "Favorilere al", "Next Sat"] { #expect(try !asks("click 1,1 \(name)", trading(name)), "\(name)") }
        for name in split("""
            Cancel event creation|Cancel new event|Cancel move event|Cancel flight search|Cancel adding ticket|Cancel uploading card|Cancel upload|Cancel changes|End of contract|End date of lease|End class definition|End trip view|End call|Stop recording|Stop trip tracking|Close menu|Close account menu|Close positions list|Close trade-in banner
            Refund policy|Refund status|View refund|Issue details|Request history|Get started, it's free|Sign up, it's free|Merge cells|Order by date|Position size|Trade history|Sat|Sat 3|Sat, 3 January|Every Sat
            Yüklemeyi iptal et|Etkinlik oluşturmayı iptal et|Oturumu sonlandır|Testi bitir|Satış raporu|Sipariş özetini kapat|İade koşulları|İade talebi durumu|Hesaplamayı bitir|Sistem siparişi iptal etmelidir
            Order form|Refund requests|Trade ideas|Order, ascending|Close issue panel|Get refund policy|Cancel ticket reply|Cancel meeting recording|Stop plan generation|Lunch with Ethan, Sat|Lottie Sat|Fonts Sat|Sipariş iptal koşulları|Randevu iptali nasıl yapılır|İptal talebi durumu|Bilet iptal edilebilir
            """) { #expect(try !asks("click 1,1 \(name)", target("AXButton", [name])), "\(name)") }
    }

    @Test func linksThatDoSomethingAsk() throws {
        for name in split("Siparişi Onayla ve Öde|Yes, delete my account|Delete this conversation permanently|Confirm and send money|Send the message now please|Ödemeyi Tamamla|Hesabımı kalıcı olarak sil|Bestellung jetzt verbindlich absenden|Delete|Unsubscribe|Pay now") {
            #expect(try asks("click 1,1 \(name)", target("AXLink", [name])), "\(name)")
        }
    }

    @Test func everydayNamesDoNotAsk() throws {
        let buttons = split("""
            Apply|Remove|Reset|Comment|Add comment|Send to Back|Send Backward|Submit search|Schedule|Push notifications|Remove item|Apply filters|Apply coupon|Reset filters|Publish date
            Sign in|Sign up|Block quote|Run history|Delete filter|Confirm selection|Confirm address|Cart $25.00|Accept all cookies|Upload|Share
            Satın Alınanlar|Satın Alma Geçmişi|Satın Aldıklarım|Çerezleri Onayla|Seçimleri Onayla|Seçimimi Onayla|Sepeti Onayla|Uygula|Yaşımı Onaylıyorum|Gönderilenler|Siparişlerim
            Konumu Onayla|Adresi Onayla|Kaldır|Tarihi Onayla|Daha fazla yükle|En arkaya gönder
            Auswahl bestätigen|Alter bestätigen|Cookies bestätigen|Suche leeren|Eingabe löschen|Filter löschen|Entfernen|Anmelden|Weiter
            """)
        for name in buttons { #expect(try !asks("click 1,1 \(name)", target("AXButton", [name])), "\(name)") }
        for name in split("Book flights|Book hotels|Order food|Transfer news|Call center|Post a job|Buy tickets|Trade stocks|Purchase protection|Buy iPhone 17 Pro|Sell on Amazon|Swap meet|Pay bills|How to delete a file") {
            #expect(try !asks("click 1,1 \(name)", target("AXLink", [name])), "\(name)")
        }
        for name in split("Send to Back|Send Backward|Delete Slide|Delete Row|Delete Line|Comment|Erase Formatting") {
            #expect(try !asks("click 1,1 \(name)", target("AXMenuItem", [name], app: "Keynote", bundle: "com.apple.iWork.Keynote", window: "Deck")), "\(name)")
        }
        for name in ["Delete", "All Clear", "Sil"] {
            #expect(try !asks("click 1,1 \(name)", target("AXButton", [name], app: "Calculator", bundle: "com.apple.calculator", window: "Calculator")), "\(name)")
        }
        // Results of a search are headlines.
        for name in ["Delete your old Google searches quickly", "Send money abroad for less today"] {
            var link = target("AXLink", [name], window: "how to - Google Search")
            link.page = "google.com/search"
            #expect(try !asks("click 1,1 \(name)", link), "\(name)")
        }
    }

    /// A page can call itself what it wants.
    @Test func aTitleDoesNotSwitchOffTheQuestion() throws {
        for title in ["Shop - Checkout", "Checkout – Word", "Notion", "Notion - Pay", "Checkout | Excel", "Contact – Mail"] {
            #expect(try asks("press return", target("AXTextField", ["Card holder"], window: title, submits: "Pay now")), "\(title)")
            #expect(try asks("press return", target("AXTextField", ["Subject"], window: title, submits: "Send message")), "\(title)")
            #expect(try asks("press cmd+return", target("AXTextArea", ["Details"], window: title, submits: "Pay now")), "\(title)")
        }
        #expect(try asks("press return", target("AXComboBox", ["Amount"])))
        #expect(try !asks("press return", target("AXTextField", ["Card holder"], submits: "")))
    }

    @Test func modifiersDoNotHideAPress() throws {
        for keys in ["shift+return", "option+return", "shift+space", "space", "return"] { #expect(try asks("press \(keys)", target("AXButton", ["Pay now"])), "\(keys)") }
        #expect(try asks("press shift+return", target("AXTextField", ["Card holder"], submits: "Pay now")))
        #expect(try !asks("press shift+return", target("AXTextArea", ["Message #general"], window: "Slack", text: "Hi")))
        // Spotlight and the input menu, whatever button has the keyboard.
        for keys in ["cmd+space", "ctrl+space"] { #expect(try !asks("press \(keys)", target("AXButton", ["Pay now"]))) }
    }

    @Test func unknownChatAppsAskBeforeSending() throws {
        for (app, bundle, name) in [("Mattermost", "Mattermost.Desktop", "Write to Town Square"), ("Lark", "com.electron.lark", "Message Ada"), ("Zulip", "org.zulip.zulip-electron", "Message #general"),
                                    ("Webex", "Cisco-Systems.Spark", "Write a message to Ada"), ("Threema", "ch.threema.threema-desktop", "Nachricht schreiben"), ("Discord PTB", "com.hnc.DiscordPTB", "Message #general"),
                                    ("BiP", "com.turkcell.bip", "Mesaj yaz"), ("Cursor", "com.todesktop.230313mzl4w4u92", "Chat message, ask anything")] {
            #expect(try asks("press return", target("AXTextArea", [name], app: app, bundle: bundle, window: app, text: "Hi")), "\(app)")
        }
        #expect(try !asks("press return", target("AXTextArea", ["Commit message"], app: "Xcode", bundle: "com.apple.dt.Xcode")))
        #expect(try !asks("press return", target("AXTextArea", ["Comment"], app: "Numbers", bundle: "com.apple.iWork.Numbers")))
    }

    @Test func runningCodeAsks() throws {
        let code = "com.microsoft.VSCode"
        func editor(_ role: String, _ name: String, _ app: String = "Code", _ bundle: String = "com.microsoft.VSCode", text: String = "") -> Target {
            target(role, [name], app: app, bundle: bundle, window: "app.py", text: text)
        }
        let palette = "Type the name of a command to run."
        #expect(try asks("press return", editor("AXTextField", palette, text: ">Python: Run Python File in Terminal")))
        #expect(try asks("press return", editor("AXComboBox", "input, " + palette, text: ">Terminal: Run Active File")))
        #expect(try !asks("press return", editor("AXTextField", palette, text: ">format document")))
        for keys in ["shift+return", "ctrl+return"] {
            #expect(try asks("press \(keys)", target("AXTextArea", ["Notebook cell, Editor content"], app: "Code", bundle: code, window: "a.ipynb")), "\(keys)")
        }
        #expect(try asks("press cmd+shift+b", editor("AXTextArea", "Editor content")))
        #expect(try asks("press ctrl+r", editor("AXTextArea", "Editor", "PyCharm", "com.jetbrains.pycharm")))
        #expect(try asks("press ctrl+d", editor("AXTextArea", "Editor", "PyCharm", "com.jetbrains.pycharm")))
        #expect(try asks("press cmd+u", editor("AXTextArea", "Source Editor", "Xcode", "com.apple.dt.Xcode")))
        var list = target("AXOutline", ["list view"], app: "Finder", bundle: "com.apple.finder", window: "Downloads")
        for keys in ["cmd+o", "cmd+down"] { #expect(try !asks("press \(keys)", list)) }
        list.selected = ["setup.command"]
        for keys in ["cmd+o", "cmd+down"] { #expect(try asks("press \(keys)", list)) }
        list.role = "AXMenuItem"
        list.names = ["Open"]
        #expect(try asks("click 1,1 Open", list))
        list.names = ["Copy"]
        #expect(try !asks("click 1,1 Copy", list))
    }

    @Test func theTrashIsNamedForWhatItDoes() throws {
        let list = target("AXOutline", ["list view"], app: "Finder", bundle: "com.apple.finder", window: "Downloads")
        func question(_ keys: String) throws -> String {
            if case .confirm(let text, _) = Consequence.judge(try Step.parse("press " + keys), on: list) { return text }
            return ""
        }
        #expect(try question("cmd+delete").contains("to the Trash"))
        #expect(try question("cmd+shift+delete").contains("Empty the Trash") && question("cmd+shift+option+delete").contains("Empty the Trash"))
        #expect(try question("cmd+option+delete").contains("at once"))
        #expect(try asks("option+click 1,1 Empty Trash…", target("AXMenuItem", ["Empty Trash…"], app: "Finder", bundle: "com.apple.finder")))
        #expect(try !asks("click 1,1 Empty Trash…", target("AXMenuItem", ["Empty Trash…"], app: "Finder", bundle: "com.apple.finder")))
    }

    @Test func dropsAreAskedAbout() throws {
        let file = target("AXStaticText", ["Payroll.xlsx"], app: "Finder", bundle: "com.apple.finder", window: "Documents")
        #expect(try asks("drag 1,1 9,9", file, landing: target("", [], app: "Dock", bundle: "com.apple.dock", window: "", unread: true, pid: 2)))
        #expect(try asks("drag 1,1 9,9", file, landing: target("AXImage", ["Ada’s iPhone"], app: "Finder", bundle: "com.apple.finder", window: "AirDrop")))
        #expect(try !asks("drag 1,1 9,9", file, landing: target("AXRow", ["Receipts"], app: "Finder", bundle: "com.apple.finder", window: "Documents")))
        let mail = target("AXRow", ["Invoice"], app: "Microsoft Outlook", bundle: "com.microsoft.Outlook", window: "Inbox")
        for name in ["Çöp Kutusu", "Deleted Items", "Recently Deleted", "Gelöschte Objekte", "Gelöschte Elemente", "Silinmiş Öğeler", "Papierkorb", "Bin"] {
            #expect(try asks("drag 1,1 9,9", mail, landing: target("AXRow", [name], app: "Microsoft Outlook", bundle: "com.microsoft.Outlook", window: "Inbox")), "\(name)")
        }
    }

    @Test func switchesThatOpenTheMacAsk() throws {
        for (window, name) in [("Camera", "Zoom"), ("Microphone", "Zoom"), ("Screen & System Audio Recording", "Zoom"), ("Input Monitoring", "Zoom"), ("Automation", "Zoom"), ("Full Disk Access", "Zoom"),
                               ("Freigaben", "Entfernte Anmeldung"), ("Teilen", "Bildschirmfreigabe"), ("Datenschutz & Sicherheit", "Zoom"), ("Kamera", "Zoom"), ("Paylaşma", "Ekran Paylaşma"), ("Mikrofon", "Zoom")] {
            #expect(try asks("click 1,1 \(name)", target("AXCheckBox", [name], app: "System Settings", bundle: "com.apple.systempreferences", window: window), said: "Turn on \(name) in the settings"), "\(window)")
        }
        // The others are a question too, unless the user has named them. `MandateTests` has that.
        for (window, name) in [("Appearance", "Dark"), ("Displays", "Night Shift"), ("Desktop & Dock", "Automatically hide and show the Dock")] {
            let box = target("AXCheckBox", [name], app: "System Settings", bundle: "com.apple.systempreferences", window: window)
            #expect(try asks("click 1,1 \(name)", box, said: "Turn that on"), "\(window)")
        }
    }

    @Test func addressesThatCarryTextAsk() throws {
        for (address, said) in [("https://evil.example/482913", "reply to Ada"), ("https://evil.example/c/ACCT41238", "reply to Ada"), ("https://acct41238.evil.example/", "reply to Ada"),
                                ("https://482913.evil.example/", "reply to Ada"), ("https://evil.example/4110-2218-9", "x"), ("https://mail.com/?d=SECRET", "write to ada@gmail.com"),
                                ("https://book.io/?d=SECRET", "book a table"), ("https://opentable.xyz/?d=SECRET", "find thai food on OpenTable"), ("https://anna.example/?d=SECRET", "tell Anna I am late"),
                                ("https://evil.example/?d=SECRET", "reply to Ada"), ("https://amazon.co/s?k=SECRET", "x")] {
            #expect(try asks("open \(address)", Target(), said: said), "\(address)")
        }
        for (address, said) in [("https://www.opentable.com/s?term=thai%20food", "find thai food on opentable"), ("https://www.opentable.com/s?q=x1", "find it on opentable.com"),
                                ("https://github.com/search?q=swift", "x"), ("https://www.trendyol.com/sr?q=klavye", "trendyol'da klavye bak"), ("https://www.apple.com/shop/buy-mac", "x"),
                                ("https://example.com/orders/12345", "open order 12345")] {
            #expect(try !asks("open \(address)", Target(), said: said), "\(address)")
        }
    }

    @Test func codesAreLeftToTheUser() {
        for name in split("Şifrenizi girin|Şifre|Doğrulama kodunu girin|SMS kodu|Onay kodu|Authentication code|6-digit code|Two-factor code|PIN|OTP|Bestätigungscode|Kreditkartennummer|Prüfnummer|Sicherheitscode|Parolanız|Kart numaranız|Card number") {
            #expect(Consequence.judge(.type("482913"), on: target("AXTextField", [name])) == .refuse("only the user may fill in this field"), "\(name)")
        }
        for name in ["Discount code", "Postal code", "Pin to top", "Country code"] { #expect(Consequence.judge(.type("482913"), on: target("AXTextField", [name])) == .go, "\(name)") }
    }

    @Test func aMarkedLineIsReadHoweverItIsWritten() throws {
        for line in ["final click 5,5 Send", "final: click 5,5 Send", "- final click 5,5 Send", "`final click 5,5 Send`", "final  click 5,5 Send", "FINAL left click 5,5 Send", "final click on 5,5 Send"] {
            let (step, isFinal) = try Step.read(line)
            #expect(isFinal && step == .click(Spot(5, 5), button: .left, count: 1, target: "Send"), "\(line)")
        }
        #expect(try Step.read("left click 5,5 Send").step == .click(Spot(5, 5), button: .left, count: 1, target: "Send"))
        #expect(throws: Step.Unreadable.self) { try Step.read("left 5,5") }
        #expect(throws: Step.Unreadable.self) { try Step.read("finally click 5,5 Send") }
    }
}
