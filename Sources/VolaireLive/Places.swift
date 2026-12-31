import Foundation

/// Where a step would land: which kind of app, site or control.
enum Places {
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
    ]
    private static let scripts: Set<String> = ["com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts"]
    private static let editors = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.vscodium",
                                  "dev.zed.Zed", "com.jetbrains.", "com.apple.dt.Xcode", "com.sublimetext", "com.google.android.studio"]
    static let safeInTerminal: Set<String> = ["a", "b", "c", "e", "f", "g", "k", "l", "n", "p", "r", "u", "w", "y",
                                              "up", "down", "left", "right", "home", "end", "tab"]
    private static let mail: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.SparkDesktop", "com.readdle.smartemail-Mac", "com.superhuman.electron",
    ]
    private static let chat: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop",
        "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.teams",
        "org.whispersystems.signal-desktop", "com.facebook.archon", "us.zoom.xos", "com.linear", "com.openai.chat",
        "com.anthropic.claudefordesktop", "com.tencent.xinWeChat", "jp.naver.line.mac", "com.kakao.KakaoTalkMac",
        "com.skype.skype", "com.viber.osx", "im.riot.app", "com.automattic.beeper.desktop",
    ]
    /// Command-Return adds a line or a page here, and sends nothing.
    private static let writers: Set<String> = [
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote", "com.apple.Pages", "com.apple.Numbers", "com.apple.Keynote",
        "com.apple.Notes", "com.apple.TextEdit", "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "md.obsidian",
    ]
    /// Delete removes the selected item in these, not just text.
    private static let collections: Set<String> = [
        "com.apple.Photos", "com.apple.Notes", "com.apple.iCal", "com.apple.reminders", "com.apple.AddressBook", "com.apple.Music", "com.apple.podcasts",
        "com.apple.iBooksX", "com.apple.VoiceMemos", "com.apple.FaceTime", "com.apple.shortcuts", "com.apple.freeform", "com.apple.TV",
    ]
    private static let browsers = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "com.openai.atlas", "ai.perplexity.comet", "org.chromium.Chromium", "com.apple.SafariTechnologyPreview",
        "app.zen-browser.zen", "com.kagi.kagimacOS", "com.duckduckgo.macos.browser",
    ]
    /// Passwords are what these hold, so their text never leaves the Mac.
    static func keepsSecrets(_ bundle: String) -> Bool {
        ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.", "com.agilebits.", "com.bitwarden.", "com.lastpass.", "com.dashlane.", "org.keepassxc.",
         "in.sinew.Enpass", "me.proton.pass", "com.nordpass.", "com.nordsec.nordpass", "com.keepersecurity.", "com.hicknhacksoftware.MacPass",
         "com.sibersystems.", "com.SiberSystems.", "org.keepassx.", "com.keepassium.", "com.markmcguill.strongbox", "com.outercorner.Secrets", "com.callpod."].contains { bundle.hasPrefix($0) }
    }

    /// macOS asks for permissions and passwords through these.
    private static let systemPrompts: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent",
        "com.apple.LocalAuthentication.UIAgent", "com.apple.tcc.AuthorizationPromptService", "com.apple.CoreLocationAgent",
        "com.apple.accessibility.universalAccessAuthWarn", "com.apple.universalAccessAuthWarn", "com.apple.NetAuthAgent",
        "com.apple.security.Keychain-Circle-Notification", "com.apple.KeyboardSetupAssistant", "com.apple.ScreenSaver.Engine",
    ]

    /// Words in a window title. Whole words, because "password" is not Word.
    private static let mailSites = [["gmail"], ["outlook"], ["mail"], ["inbox"], ["superhuman"], ["yandex", "mail"], ["proton", "mail"], ["roundcube"]]
    private static let chatSites = [["whatsapp"], ["messenger"], ["slack"], ["discord"], ["telegram"], ["teams"], ["messages"], ["chat"], ["chatgpt"], ["claude"], ["gemini"]]
    private static let socialSites = [["instagram"], ["linkedin"], ["reddit"], ["facebook"], ["mastodon"], ["bluesky"], ["threads"], ["x"], ["twitter"], ["tiktok"], ["strava"]]
    private static let documentSites = [["google", "docs"], ["google", "sheets"], ["google", "slides"], ["google", "dokumanlar"], ["google", "e", "tablolar"],
                                        ["notion"], ["overleaf"], ["word"], ["excel"], ["powerpoint"], ["coda"]]
    private static let calendarSites = [["google", "calendar"], ["calendar"], ["google", "takvim"], ["takvim"]]
    private static let notebooks = [["colab"], ["colaboratory"], ["jupyter"], ["jupyterlab"], ["kaggle"], ["databricks"], ["notebook"]]
    private static let publicSearch = [["google"], ["bing"], ["duckduckgo"], ["yandex"], ["yahoo"], ["youtube"], ["ecosia"]]

    private static let browserNames: Set<[String]> = [["google", "chrome"], ["google", "chrome", "beta"], ["google", "chrome", "canary"], ["microsoft", "edge"], ["yandex", "browser"]]

    /// The real addresses of the same sites. A page writes its own title, so a title can add a question but only an address can remove one.
    private static let mailHosts = ["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft", "mail.proton.me",
                                    "mail.yahoo.com", "mail.yandex.com", "mail.yandex.com.tr", "mail.superhuman.com", "app.fastmail.com", "mail.zoho.com"]
    /// Where the mail itself is. The same hosts also have booking pages and calendars.
    private static let mailPages = ["mail.google.com/mail", "outlook.live.com/mail", "outlook.office.com/mail", "outlook.office365.com/mail", "outlook.cloud.microsoft/mail", "mail.proton.me",
                                    "mail.yahoo.com", "mail.yandex.com", "mail.yandex.com.tr", "mail.superhuman.com", "app.fastmail.com/mail", "mail.zoho.com/zm"]
    private static let calendarHosts = ["calendar.google.com", "calendar.notion.so", "calendar.proton.me", "calendar.yahoo.com"]
    private static let calendarPages = ["outlook.live.com/calendar", "outlook.office.com/calendar", "outlook.office365.com/calendar", "outlook.cloud.microsoft/calendar", "app.fastmail.com/calendar"]
    private static let chatPages = ["web.whatsapp.com", "app.slack.com", "discord.com", "web.telegram.org", "messenger.com", "teams.microsoft.com", "teams.live.com",
                                    "teams.cloud.microsoft", "messages.google.com", "chat.google.com", "chatgpt.com", "claude.ai", "gemini.google.com"]
    /// Pages that somebody made there, such as a quiz. They are no chat.
    private static let made = ["claude.ai/artifact", "claude.ai/artifacts", "claude.ai/public"]
    private static let socialPages = ["x.com", "twitter.com", "linkedin.com", "instagram.com", "facebook.com", "reddit.com", "tiktok.com", "threads.com", "threads.net", "bsky.app", "strava.com"]
    /// Google's and Coda's forms have the same host as their documents, and they are sent. Notion's calendar and mail are hosts below its own.
    private static let documentPages = ["docs.google.com/document", "docs.google.com/spreadsheets", "docs.google.com/presentation", "notion.so", "app.notion.com", "overleaf.com/project",
                                        ".officeapps.live.com", "word.cloud.microsoft", "excel.cloud.microsoft", "powerpoint.cloud.microsoft", "coda.io/d"]
    private static let searchPages = ["bing.com/search", "duckduckgo.com", "yandex.com/search", "yandex.com.tr/search", "search.yahoo.com", "ecosia.org/search"]

    /// Web apps saved from a browser have identifiers that start with the browser's own.
    static func isBrowser(_ bundle: String) -> Bool { browsers.contains { bundle == $0 || bundle.hasPrefix($0 + ".") } }

    /// What `Target.page` holds: enough to tell a site and its parts, and nothing that identifies what is open there.
    static func address(_ url: URL?) -> String {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host()?.lowercased() else { return "" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var parts = url.pathComponents.filter { $0 != "/" }
        // Google puts the company or the number of the account first, as in docs.google.com/a/example.com/document.
        if host.hasSuffix(".google.com"), parts.count > 2, ["a", "u"].contains(parts[0]) { parts.removeFirst(2) }
        return ([host] + parts.prefix(1)).joined(separator: "/")
    }

    /// Exactly there. This can remove a question, so the hosts below one count only when it is written with a dot in front.
    private static func at(_ target: Target, _ pages: [String]) -> Bool {
        guard isBrowser(target.bundle), !target.page.isEmpty else { return false }
        let host = host(target)
        return pages.contains { $0.contains("/") ? target.page == $0 : host == $0 || ($0.hasPrefix(".") && host.hasSuffix($0)) }
    }

    /// Anywhere on these sites, which is only good enough to add a question.
    private static func on(_ target: Target, _ hosts: [String]) -> Bool {
        guard isBrowser(target.bundle), !target.page.isEmpty, !at(target, made) else { return false }
        let host = host(target)
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    private static func host(_ target: Target) -> String { String(target.page.prefix { $0 != "/" }) }

    /// Whether a part of the title names one of these sites. A document is allowed to have any title.
    private static func isTitled(_ target: Target, _ sites: [[String]]) -> Bool {
        guard isBrowser(target.bundle), !isDocument(target) else { return false }
        return Wording.fold(target.app + " – " + target.window).split { "–—-|·•/:".contains($0) }.map { $0.split { !($0.isLetter || $0.isNumber) }.map(String.init) }
            // Chrome puts its own name behind every title, and that is not Google's search.
            .filter { !browserNames.contains($0) }
            .contains { part in sites.contains { site in part == site || (part.count <= site.count + 2 && (Array(part.prefix(site.count)) == site || Array(part.suffix(site.count)) == site)) } }
    }

    static func isSystemPrompt(_ target: Target) -> Bool { systemPrompts.contains(target.bundle) }
    static func isMailApp(_ target: Target) -> Bool { mail.contains(target.bundle) }
    static func isMailPage(_ target: Target) -> Bool { at(target, mailPages) }
    static func isMail(_ target: Target) -> Bool { isMailApp(target) || on(target, mailHosts) || isTitled(target, mailSites) }
    static func isChat(_ target: Target) -> Bool { chat.contains(target.bundle) || on(target, chatPages) || !at(target, made) && isTitled(target, chatSites) }
    static func isSocial(_ target: Target) -> Bool { on(target, socialPages) || isTitled(target, socialSites) }
    /// Apps for writing to people, in which the open chat has one name. Zoom, Linear and the assistants are something else.
    static func isMessenger(_ bundle: String) -> Bool { chat.contains(bundle) && !["us.zoom.xos", "com.linear", "com.openai.chat", "com.anthropic.claudefordesktop"].contains(bundle) }
    /// Apps for nothing but calls.
    static func callsPeople(_ target: Target) -> Bool { ["com.apple.FaceTime", "com.apple.mobilephone"].contains(target.bundle) }
    static func isMessaging(_ target: Target) -> Bool { isMail(target) || isChat(target) || isSocial(target) }
    static func isDocument(_ target: Target) -> Bool { at(target, documentPages) }
    static func isChatPage(_ target: Target) -> Bool { at(target, chatPages) }
    /// A chat with nobody at the other end, so nobody sees what is opened there.
    static func isAssistant(_ target: Target) -> Bool {
        ["com.openai.chat", "com.anthropic.claudefordesktop"].contains(target.bundle) || on(target, ["chatgpt.com", "claude.ai", "gemini.google.com"])
    }
    /// Whether opening something here stays between the user and their Mac. Opening a message tells whoever sent it,
    /// and with money or a sign-in a plain word can mean anything. A browser that does not say which page it shows could be on any of these.
    static func isQuiet(_ target: Target) -> Bool {
        if isBrowser(target.bundle), target.page.isEmpty { return false }
        if isAssistant(target) || at(target, ["reddit.com", "old.reddit.com"]) && !Address.holdsMessages(target.page) { return true }
        return !isMessaging(target) && !handlesMoney(target) && !letsIn(target) && !Address.holdsMessages(target.page)
    }
    static func isCodeHost(_ target: Target) -> Bool { on(target, ["github.com", "gitlab.com", "bitbucket.org"]) }

    /// What is deleted here is gone.
    static func showsTrash(_ target: Target) -> Bool { target.window.split { "–—-|·•/:".contains($0) }.contains { Wording.isTrash(String($0)) } }

    /// Where money is paid, a button can be called anything. A mail can have any title, so its own site does not count.
    static func handlesMoney(_ target: Target) -> Bool {
        guard isBrowser(target.bundle), !isMailPage(target), !isChatPage(target), !isDocument(target), !isCodeHost(target) else { return false }
        if on(target, ["paypal.com", "stripe.com", "wise.com", "venmo.com", "cash.app", "revolut.com", "klarna.com", "iyzico.com", "papara.com", "pay.google.com", "payoneer.com", "coinbase.com", "binance.com",
                       "monzo.com", "n26.com", "zelle.com", "metamask.io", "kraken.com", "crypto.com", "okx.com", "bybit.com", "btcturk.com", "paribu.com", "robinhood.com", "etrade.com", "interactivebrokers.com",
                       "isbank.com.tr", "garantibbva.com.tr", "akbank.com", "yapikredi.com.tr", "ziraatbank.com.tr", "enpara.com", "qnb.com.tr", "halkbank.com.tr", "vakifbank.com.tr", "denizbank.com", "teb.com.tr", "ing.com.tr"]) { return true }
        if ["pay.", "checkout.", "billing.", "payments.", "bank.", "banking."].contains(where: host(target).hasPrefix) { return true }
        return !Set(Wording.words(page(target) + " " + target.page.replacingOccurrences(of: "/", with: " "))).isDisjoint(with: money)
    }
    private static let money: Set<String> = ["checkout", "payment", "payments", "pay", "cart", "basket", "billing", "order", "purchase", "booking", "reservation", "invoice", "transfer", "donate", "donation", "bank", "subscription",
                                             "money", "wallet", "crypto", "deposit", "withdraw", "withdrawal", "trade", "trading", "iban", "metamask",
                                             "odeme", "sepet", "sepetim", "siparis", "satin", "fatura", "havale", "eft", "para", "cuzdan", "kripto", "bagis", "rezervasyon", "kasse", "zahlung", "uberweisung", "uberweisen", "transferencia", "virement", "bonifico", "warenkorb", "bestellung", "buchung", "pago", "carrito", "paiement", "panier", "pagamento", "carrello"]
    /// Shares and coins change hands here with one press.
    static func trades(_ target: Target) -> Bool {
        isBrowser(target.bundle) && on(target, ["coinbase.com", "binance.com", "kraken.com", "crypto.com", "okx.com", "bybit.com", "btcturk.com", "paribu.com", "robinhood.com", "etrade.com", "interactivebrokers.com", "tradingview.com", "midas.app", "getmidas.com"])
    }
    static func isCalendar(_ target: Target) -> Bool {
        target.bundle == "com.apple.iCal" || target.bundle == "com.microsoft.Outlook" || on(target, calendarHosts) || at(target, calendarPages) || isTitled(target, calendarSites)
    }
    static func isNotebook(_ target: Target) -> Bool {
        on(target, ["colab.research.google.com", "kaggle.com"]) || isTitled(target, notebooks)
            || (isEditor(target) && (target.window.lowercased().contains(".ipynb") || target.names.contains { Wording.words($0).contains("notebook") }))
    }
    static func isPublicSearch(_ target: Target) -> Bool { isResults(target) || isTitled(target, publicSearch) }
    /// Its links are headlines. Google has an address in every country.
    static func isResults(_ target: Target) -> Bool {
        at(target, searchPages) || (isBrowser(target.bundle) && target.page.wholeMatch(of: #/google\.(com|((com|co)\.)?[a-z]{2})/search/#) != nil)
    }
    /// Return with Shift starts a new line in the one-line fields of a chat. In a form it is the same as Return.
    static func breaksLines(_ target: Target) -> Bool { chat.contains(target.bundle) || at(target, chatPages) }

    static func isTerminal(_ target: Target) -> Bool {
        if terminals.contains(target.bundle) { return true }
        let named = target.names.contains { Wording.words($0).contains("terminal") }
        guard isEditor(target) else { return named && target.role == "AXTextArea" }
        // An editor that does not say where the keyboard is may have it in its terminal.
        return named || target.unread || target.role.isEmpty
    }

    /// Apps in which a file or a line is run rather than shown.
    static func takesCommands(_ bundle: String) -> Bool { terminals.contains(bundle) || scripts.contains(bundle) }
    static func isEditor(_ target: Target) -> Bool { isEditor(target.bundle) }
    static func isEditor(_ bundle: String) -> Bool { editors.contains(where: bundle.hasPrefix) }
    static func runsCode(_ target: Target) -> Bool { isEditor(target) || scripts.contains(target.bundle) }

    static func isJetBrains(_ target: Target) -> Bool { target.bundle.hasPrefix("com.jetbrains.") || target.bundle.hasPrefix("com.google.android.studio") }

    /// A palette that starts a task or a command on Return. Commands that only change the view or the text are let through.
    static func runsTask(_ target: Target) -> Bool {
        guard isEditor(target) else { return false }
        let names = target.names.map(Wording.words).filter { $0.contains("run") }
        if names.contains(where: { $0.contains("task") }) { return true }
        return names.contains { $0.contains("command") } && !calmCommands.contains(Wording.words(target.text).first ?? "")
    }
    private static let calmCommands: Set<String> = ["format", "toggle", "view", "preferences", "go", "change", "fold", "unfold", "sort", "transform", "close", "split", "focus", "show", "zoom"]

    static func isWriter(_ target: Target) -> Bool { writers.contains(target.bundle) }

    /// Adds the next bullet or number to every new line of a list, unless the user turned that off. Tried live in Pages only.
    static func continuesLists(_ target: Target) -> Bool { ["com.apple.iWork.Pages", "com.apple.Pages"].contains(target.bundle) && target.role != "AXTextField" }

    /// What these show is the user's own document. In other apps a long text is mostly old messages or output.
    static func showsDocuments(_ bundle: String) -> Bool {
        writers.contains(bundle) || ["com.apple.Preview", "com.adobe.Reader", "com.adobe.Acrobat.Pro", "net.sourceforge.skim-app.skim", "com.readdle.PDFExpert-Mac", "org.libreoffice.script"].contains(bundle)
    }

    /// Everything done here can be undone. On a page only the menus of a document count.
    static func undoes(_ target: Target) -> Bool { isWriter(target) || (target.role == "AXMenuItem" && isDocument(target)) }

    /// Command-Return adds a line here, unless the box is a comment.
    static func isWriting(_ target: Target) -> Bool {
        if target.names.contains(where: Wording.converses) { return false }
        if writers.contains(target.bundle) || isDocument(target) { return true }
        return isEditor(target) && isText(target.role) && !isTerminal(target)
    }

    static func deletesItems(_ target: Target) -> Bool {
        if isText(target.role) || target.role == "AXButton" && !isCalendar(target) { return false }
        return collections.contains(target.bundle) || isMail(target) || isCalendar(target)
    }

    /// Return in a chat sends what is written. In mail it starts a new line or completes a name.
    static func sendsOnReturn(_ target: Target) -> Bool {
        // A chat can have a channel called Inbox, so a title comes after the address.
        if chat.contains(target.bundle) || on(target, chatPages + socialPages) { return true }
        if isMail(target) {
            if target.names.contains(where: { Wording.mailFields.contains(Wording.plain($0)) }) { return false }
            if target.role.isEmpty || (!isMailApp(target) && isText(target.role)) { return true }
            if isMailApp(target) || isMailPage(target) { return false }
        }
        if isChat(target) || isSocial(target) { return true }
        // An app nobody listed still says that its field holds a message. In a document or a commit that is only text.
        return !isBrowser(target.bundle) && isText(target.role) && !writers.contains(target.bundle)
            && target.names.contains { Wording.converses($0) && !Wording.words($0).contains("commit") }
    }

    /// Keys that only move, open or star in Gmail. Other mail sites use some of them to delete.
    static func isHarmlessInMail(_ chord: Chord, _ target: Target) -> Bool {
        at(target, ["mail.google.com/mail"]) && ["j", "k", "/", "c", "o", "?", "u", "n", "p", "g", "x", "s", "r", "a", "f", "z", "l", "."].contains(chord.key)
    }

    /// The panes of System Settings where nobody is let in, as macOS calls them in English, Turkish and German. Others have the same name
    /// as a list of apps under Privacy, such as Focus or Accessibility, or show switches of other panes, such as Menu Bar.
    private static let calmPanes: Set<String> = [
        "appearance", "gorunus", "erscheinungsbild", "battery", "pil", "batterie", "bluetooth", "desktop dock", "masaustu ve dock", "schreibtisch dock", "displays", "ekranlar",
        "keyboard", "klavye", "tastatur", "mouse", "fare", "maus", "notifications", "bildirimler", "mitteilungen", "sound", "ses", "ton", "trackpad", "izleme dortgeni", "wi fi", "wlan",
    ]
    /// macOS can add how things stand: “Battery – Fully Charged”.
    static func isCalm(pane: String) -> Bool { calmPanes.contains(Mandate.words(String(pane.prefix { $0 != "–" })).joined(separator: " ")) }

    /// A switch in System Settings that opens the Mac to others or to an app. Nobody can list every pane that does, so one that is not known to be harmless counts.
    static func changesAccess(_ target: Target) -> Bool {
        guard target.bundle == "com.apple.systempreferences" else { return false }
        if letsAppIn(target) { return true }
        guard ["AXCheckBox", "AXSwitch", "AXRadioButton", "AXPopUpButton"].contains(target.role) else { return false }
        let text = Wording.fold(([target.window] + target.names).joined(separator: " "))
        return ["privacy", "security", "sharing", "remote", "firewall", "filevault", "login", "password", "access", "find my", "vpn", "profile", "lock", "family",
                "camera", "microphone", "recording", "input monitoring", "automation", "location services", "contacts", "calendars", "photos", "files & folders", "files and folders",
                "developer tools", "app management", "bluetooth", "local network",
                "gizlilik", "guvenlik", "paylasim", "paylasma", "uzaktan", "oturum", "parola", "erisim", "kamera", "mikrofon", "ekran kayd", "otomasyon", "konum", "kisiler",
                "datenschutz", "sicherheit", "freigabe", "teilen", "entfernte", "anmelde", "bildschirmaufnahme", "zugriff", "zugang", "ortungs", "automation", "kontakte"].contains(where: text.contains)
            // For the notifications of one app, the window has the name of that app.
            || ["AXCheckBox", "AXSwitch"].contains(target.role) && !isCalm(pane: target.window) && !["allow notifications", "bildirimlere izin ver", "mitteilungen erlauben"].contains(Wording.fold(target.names.first ?? ""))
    }

    /// Since macOS 27.3 an app gets into all others with buttons, where there used to be a switch. The + under such a list puts an app on it.
    private static func letsAppIn(_ target: Target) -> Bool {
        guard ["AXButton", "AXMenuButton", "AXMenuItem"].contains(target.role) else { return false }
        let names = target.names.map(Wording.fold), window = Wording.fold(target.window)
        if names.contains(where: { name in
            ["override", "bypass", "allow", "modify settings", "at any time", "entire mac", "izin ver", "gecersiz kil", "korumalar", "erlauben", "zulassen", "umgehen"].contains(where: name.contains)
                && !name.split(whereSeparator: { !$0.isLetter }).contains { ["don", "dont", "not", "nicht", "verme"].contains($0) }
        }) { return true }
        return ["override", "accessibility", "access", "recording", "monitoring", "management", "automation", "developer", "folders", "erisim", "kaydi", "izleme", "yonetimi", "otomasyon", "klasorler",
                "bedienungshilfen", "zugriff", "uberwachung", "aufnahme", "verwaltung", "automation"].contains(where: window.contains)
            && names.contains { ["+", "add", "ekle", "hinzufugen"].contains($0) || $0.hasPrefix("choose") || $0.hasPrefix("uygulamalari sec") }
    }

    /// A page on which an app or a site is let into an account. Its button often says no more than “Continue”.
    static func letsIn(_ target: Target) -> Bool {
        if on(target, ["accounts.google.com", "appleid.apple.com", "account.apple.com", "login.microsoftonline.com", "login.live.com", "auth0.com", "okta.com"]) { return true }
        return isBrowser(target.bundle) && ["oauth", "oauth2", "authorize", "oidc", "saml", "sso"].contains(target.page.split(separator: "/").dropFirst().first ?? "")
    }

    /// The switch for Wi-Fi or Bluetooth itself, which lets nobody in.
    static func isWireless(_ target: Target) -> Bool {
        ([target.window] + target.names).allSatisfy { ["bluetooth", "wi-fi", "wi fi", "wifi", "wlan", "system settings", "sistem ayarlari", "systemeinstellungen"].contains(Wording.fold($0)) }
    }

    /// A switch or a check box among the settings of the Mac, of an app or of a site.
    static func changesSetting(_ target: Target) -> Bool {
        guard ["AXCheckBox", "AXSwitch"].contains(target.role) else { return false }
        if target.settings || target.bundle == "com.apple.systempreferences" { return true }
        // Settings can also be a page or a tab of that name, such as "Account settings". A document can only be called that.
        guard !isWriter(target) else { return false }
        return Wording.fold(target.window).split { "–—-|·•/:".contains($0) }.map { $0.split(whereSeparator: \.isWhitespace) }.contains { part in
            switch part.count {
            case 1: ["settings", "preferences", "ayarlar", "tercihler", "einstellungen"].contains(part[0])
            case 2: ["settings", "ayarlari", "einstellungen"].contains(part[1])
            default: false
            }
        }
    }

    static func isAddressBar(_ target: Target) -> Bool {
        // A page can call its own field anything, so the name counts only when the browser did not say in time where the field is.
        isBrowser(target.bundle) && isText(target.role) && (target.outsidePage || target.page.isEmpty && (target.submits ?? "").isEmpty && target.names.contains {
            ["address and search bar", "address and search", "smart search field", "address bar", "search or enter address", "search or enter website name",
             "adres ve arama cubugu", "adres ve arama", "adres cubugu", "adress und suchleiste", "barra de direcciones y de busqueda"].contains(Wording.plain($0))
        })
    }

    /// Only a field that calls itself a search in a few words counts. A chat can be named "Find My group".
    static func isSearch(_ target: Target) -> Bool {
        if target.role == "AXSearchField" { return true }
        guard isText(target.role), !target.names.contains(where: Wording.converses) else { return false }
        return target.names.contains { name in
            let words = Wording.words(name)
            guard let first = words.first, let last = words.last, words.count <= 8 else { return false }
            if chat.contains(target.bundle) { return first == "search" || first == "ara" }
            return finds.contains(first) || (words.count <= 4 && finds.contains(last))
        }
    }
    private static let finds: Set<String> = ["search", "find", "ara", "arama", "filter", "jump", "suche", "suchen", "buscar", "rechercher", "cerca", "zoeken", "lookup"]

    /// The page in front, without the browser's own name and profile behind it.
    static func page(_ target: Target) -> String {
        guard isBrowser(target.bundle) else { return "" }
        let end = ["-", "–", "—"].lazy.compactMap { target.window.range(of: " \($0) \(target.app)", options: .backwards) }.first
        return String(target.window[..<(end?.lowerBound ?? target.window.endIndex)]).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Controls

    static func isText(_ role: String) -> Bool { ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) }
    static func isList(_ role: String) -> Bool { ["AXList", "AXTable", "AXOutline", "AXRow", "AXCell", "AXGrid", "AXBrowser", "AXColumn"].contains(role) }
    static func opensMenu(_ role: String) -> Bool { ["AXMenuBarItem", "AXMenuButton", "AXPopUpButton"].contains(role) }
    /// Dragging these is what they are for. A page can still make one that pays at its end.
    static func slides(_ role: String) -> Bool { ["AXSlider", "AXValueIndicator", "AXSplitter", "AXScrollBar"].contains(role) }
    /// A click on these selects at most, whatever they are called. They are there to be moved, or their text to be marked.
    static func isMoved(_ target: Target) -> Bool {
        if isText(target.role) || isAppointment(target) { return true }
        if target.unread || pressable(target.role) || slides(target.role) || target.role == "AXSwitch" { return false }
        return target.bundle == "com.apple.finder" || isWriter(target) && ["com.apple.", "com.microsoft."].contains(where: target.bundle.hasPrefix)
    }
    /// By the bar at the top, or by an edge to change its size. Elsewhere, the same role means that the app says nothing about what it shows,
    /// and there a short way could be a click.
    static func movesWindow(_ target: Target, from start: CGPoint, to end: CGPoint) -> Bool {
        guard !target.unread, target.names.allSatisfy({ $0 == target.window }), hypot(end.x - start.x, end.y - start.y) >= 16 else { return false }
        // A page can have a tool bar of its own.
        if target.role == "AXToolbar" { return !isBrowser(target.bundle) || target.page.isEmpty }
        guard target.role == "AXWindow", let frame = target.frame, frame.insetBy(dx: -4, dy: -4).contains(start) else { return false }
        return start.y - frame.minY < 40 || !frame.insetBy(dx: 3, dy: 3).contains(start)
    }
    /// In these, one yes says nothing about the next drag: another page, or the screen of another device.
    static func changesPlace(_ bundle: String) -> Bool {
        isBrowser(bundle) || ["com.apple.ScreenContinuity", "com.apple.ScreenSharing", "com.apple.RemoteDesktop", "com.microsoft.rdc", "com.parallels.", "com.vmware.fusion", "com.utmapp.UTM", "org.virtualbox.", "com.teamviewer.", "com.philandro.anydesk", "com.citrix."]
            .contains(where: bundle.hasPrefix)
    }
    /// “Call with Bob, 3pm to 4pm” in a calendar. A page can have any title, so only its address counts.
    static func isAppointment(_ target: Target) -> Bool {
        guard target.bundle == "com.apple.iCal" || on(target, calendarHosts) || at(target, calendarPages) else { return false }
        return target.names.contains { $0.contains(#/\b\d{1,2}([:.]\d\d|(:\d\d)?\s?[AaPp]\.?[Mm])|^(All day|Tüm gün|Ganztägig)\b/#) }
    }

    /// The folder with the apps, or its window.
    static func isApplications(_ target: Target) -> Bool {
        guard target.bundle == "com.apple.finder" else { return false }
        if target.path != nil, isFolder(target) { return isInstalled(target) }
        return ([target.window] + target.names).contains { ["applications", "uygulamalar", "programme"].contains(Wording.fold($0)) }
    }
    static func isInstalled(_ target: Target) -> Bool { target.path?.starts(with: #/(/Users/[^/]+)?/Applications/#) == true }
    static func isApp(_ target: Target) -> Bool { target.path?.lowercased().contains(#/\.app/?$/#) == true }
    /// A folder in which things only lie. A link has no slash, and on a disk image one can lead to Terminal or to Applications.
    static func isFolder(_ target: Target) -> Bool {
        guard let path = target.path else { return ["AXOutline", "AXList", "AXTable", "AXBrowser", "AXScrollArea", "AXWindow"].contains(target.role) }
        return path.hasSuffix("/") && !path.hasPrefix("/Volumes/") && !isApp(target)
    }
    /// A file that runs nothing, whatever it is dropped on. An archive is only unpacked.
    static func onlyLies(_ name: String) -> Bool {
        Hands.isDocument(name) || ["zip", "webp", "md", "heif", "avif", "tif", "bmp", "mkv", "m4v", "webm", "flac", "aac", "aiff", "odt", "ods", "odp", "vcf", "psd", "ai", "sketch", "fig"].contains((name as NSString).pathExtension.lowercased())
    }
    /// Roles that say nothing about what a click does.
    static let vague: Set<String> = ["AXWebArea", "AXGroup", "AXUnknown", "AXScrollArea", "AXWindow"]

    /// Controls that Space or Return presses.
    static func pressable(_ role: String) -> Bool {
        ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXMenuBarItem"].contains(role)
    }

    /// A row or a text in an app of Apple's in which a click on one only selects it or shows what is in it.
    /// In others the same roles switch a lamp, open a gate, answer a message or control another device.
    static func listsItsOwn(_ target: Target) -> Bool {
        lists.contains(where: target.bundle.hasPrefix) && (isList(target.role) || ["AXStaticText", "AXImage"].contains(target.role))
    }
    private static let lists = ["com.apple.finder", "com.apple.Notes", "com.apple.reminders", "com.apple.Photos", "com.apple.iBooksX", "com.apple.systempreferences", "com.apple.Dictionary", "com.apple.freeform",
                                "com.apple.iCal", "com.apple.Preview", "com.apple.Maps", "com.apple.weather", "com.apple.AddressBook", "com.apple.TextEdit", "com.apple.iWork.", "com.apple.FontBook"]

    /// Clicking these selects something or shows another view, whatever they are called.
    static func onlySelects(_ target: Target) -> Bool {
        if ["AXRadioButton", "AXCheckBox", "AXDockItem", "AXTab", "AXDisclosureTriangle"].contains(target.role) { return true }
        // Apple's own apps give real buttons a button role. On the web a row can be anything.
        guard target.bundle.hasPrefix("com.apple."), !isBrowser(target.bundle) else { return false }
        return isList(target.role) || ["AXStaticText", "AXImage"].contains(target.role)
    }
}
