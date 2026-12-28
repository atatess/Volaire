import Foundation

/// An app or a site that somebody asks for in so many words, as in “okay, pull up Gemini on Google and then …”.
/// That needs no picture and nobody who works out what they mean, so it opens as soon as its name is certain.
/// Whatever is not clearly like that is left to the model.
struct Opening: Equatable, Sendable {
    /// The app as macOS knows it, or the address of a front page.
    let thing: String
    let isSite: Bool
    /// The one they want it in.
    var browser: String?
    /// What it was called, without spaces.
    let name: String

    /// The command that opens it, as the model would write it. A site opens where the user is, if that is a browser.
    func line(front: String) -> String {
        let app = front.components(separatedBy: " — ")[0]
        guard isSite, let browser = browser ?? (Speech.isBrowser(app) ? app : nil) else { return "open " + thing }
        return "open \(thing) in \(browser)"
    }

    /// Whether the window in front is that already. Another one is of no use then, and the model can see what is there.
    func isShown(front: String) -> Bool {
        let parts = front.components(separatedBy: " — ")
        if !isSite { return Self.key(parts[0]) == Self.key(thing) }
        guard Speech.isBrowser(parts[0]), browser == nil || Self.key(parts[0]) == Self.key(browser ?? "") else { return false }
        return Self.key(parts.dropFirst().joined()).replacing("googlechrome", with: "").contains(name)
    }

    // MARK: Finding them

    private struct Word { let text: String, ends: Bool, pauses: Bool }

    /// Everything of that kind that the words ask for by now, in this order. While they are `growing`, the newest word can still change,
    /// so a name counts only when others follow it. `apps` has the names of what is installed, each with the one to open it by.
    static func all(in words: String, isGrowing: Bool, apps: [String: String]) -> [Opening] {
        guard !Speech.halts(words), !Speech.corrects(words) else { return [] }
        let words = words.replacing("’", with: "'").split(whereSeparator: \.isWhitespace).map { word in
            Word(text: Wording.fold(word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))), ends: word.last.map { ".!?…".contains($0) } == true, pauses: word.last.map { ",;:".contains($0) } == true)
        }.filter { !$0.text.isEmpty }
        var found: [Opening] = [], start = 0, isNew = true
        while start < words.count {
            // What follows can be the text of a message.
            if writing.contains(words[start].text) || words[start].text.hasPrefix("yaz") { break }
            // Each sentence can begin with one, and what follows an “and” as well.
            if isNew, var next = one(words[start...], isGrowing, apps) {
                if next.opening.isSite, next.opening.browser == nil, let before = found.last, !before.isSite, Speech.isBrowser(before.thing) { next.opening.browser = before.thing }
                found.append(next.opening)
                start = next.end
                isNew = next.goesOn
                if isNew || start >= words.count { continue }
            }
            isNew = words[start].ends
            start += 1
        }
        return found
    }

    /// Whether the last words may be about to name something. A request about them would only have to be made again.
    static func isComing(in words: String) -> Bool {
        let all = words.replacing("’", with: "'").split(whereSeparator: \.isWhitespace).map { Wording.fold($0.trimmingCharacters(in: .punctuationCharacters)) }
        let rest = drop(fillers, from: all[...])
        guard let verb = verbs.first(where: { rest.starts(with: $0) || $0.starts(with: rest) }) else { return false }
        return rest.count <= verb.count + 2
    }

    private static func one(_ words: ArraySlice<Word>, _ isGrowing: Bool, _ apps: [String: String]) -> (opening: Opening, end: Int, goesOn: Bool)? {
        let texts = words.map(\.text), rest = drop(fillers, from: texts[...])
        var at = rest.startIndex
        guard at < texts.endIndex else { return nil }
        var opening: Opening, isTurkish = false
        if let verb = verbs.first(where: { rest.starts(with: $0) }) {
            at += verb.count
            let article = at < texts.endIndex ? texts[at] : ""
            if ["the", "my"].contains(article) { at += 1 }
            guard let named = name(texts[at...], apps, isPlain: ["open", "launch", "start"].contains(verb[0]), after: article) else { return nil }
            (opening, at) = named
            // The site can be open in another tab.
            guard !opening.isSite || !["switch", "jump"].contains(verb[0]) else { return nil }
        } else {
            // “Chrome'da Gemini'yi aç”.
            isTurkish = true
            var browser: String?
            if let first = texts[at...].first, let place = suffixed(first, ["da", "de", "ta", "te", "dan", "den"]) {
                if let app = browsers[key(place)], at + 1 < texts.endIndex { (browser, at) = (app, at + 1) } else if key(place) == "google" { at += 1 }
            }
            guard let named = name(texts[at...], apps, isPlain: true, after: "") else { return nil }
            (opening, at) = named
            if ["uygulamasini", "sitesini", "sitesine", "uygulamasi"].contains(at < texts.endIndex ? texts[at] : "") { at += 1 }
            guard at < texts.endIndex else { return nil }
            // “Açar mısın”, but not “açar ve dinlerim”.
            if ["acar", "acabilir", "girer", "gider", "baslatir"].contains(texts[at]), at + 1 < texts.endIndex, ["misin", "misiniz", "miyiz"].contains(texts[at + 1]) { at += 2 }
            else if ["ac", "acsana", "acin", "acalim", "baslat", "gir", "git", "girsene", "girelim", "gidelim"].contains(texts[at]) || joined.contains(texts[at]) { at += 1 } else { return nil }
            opening.browser = opening.isSite ? browser : nil
        }
        if opening.isSite, !isTurkish {
            for phrase in places where texts[at...].starts(with: phrase.words) {
                at += phrase.words.count
                opening.browser = phrase.browser
                break
            }
        }
        let base = words.startIndex, left = texts.count - at
        // A full stop between the words means that they did not belong together.
        guard !words[base..<base + at - 1].contains(where: \.ends) else { return nil }
        let last = words[base + at - 1], isOver = last.ends || left == 0
        // “Chrome'u açıp YouTube'a gir”, “open Chrome, go to YouTube”. “Open Chrome, Slack and Figma” is a list.
        let goesOn = isTurkish && joined.contains(texts[at - 1]) || !isOver && (last.pauses && Speech.doing.contains(texts[at]) || leading.contains { texts[at...].starts(with: $0) })
        guard isOver || goesOn || follows(texts[at...]) else { return nil }
        // The recogniser takes back the newest word more often than any other.
        guard !isGrowing || left >= (isTurkish ? 1 : 2) else { return nil }
        return (opening, base + at, isOver || goesOn || ["and", "then", "ve", "sonra"].contains(texts[at]))
    }

    /// The longest name that the words begin with, and where it ends.
    private static func name(_ words: ArraySlice<String>, _ apps: [String: String], isPlain: Bool, after article: String) -> (Opening, Int)? {
        for count in [3, 2, 1] where words.count >= count {
            let end = words.startIndex + count, spoken = words.prefix(count)
            guard !spoken.dropLast().contains(where: { $0.contains("'") }) else { continue }
            // “Gemini'yi”, but not “Gemini's”.
            let last = spoken.last!.split(separator: "'").map(String.init)
            // Nor “GitHub'da aç”, which is about something there.
            guard last.count == 1 || last.count == 2 && !["s", "da", "de", "ta", "te", "dan", "den"].contains(last[1]) else { continue }
            let name = key((spoken.dropLast() + [last[0]]).joined())
            let next = end < words.endIndex ? words[end] : "", isApp = ["app", "application", "uygulamasini"].contains(next)
            let isWebsite = ["website", "site", "homepage", "sitesini", "sitesine"].contains(next) || next == "home" && words.dropFirst(count + 1).first == "page"
            let after = isApp || isWebsite ? end + (next == "home" ? 2 : 1) : end
            // Whoever says where on the web they want it does not mean the app.
            let isOnline = isWebsite || places.contains { words[end...].starts(with: $0.words) }
            if let app = apps[name], sites[name] == nil || !isOnline && (isApp || !webFirst(name)) {
                // “My notes” and “the calendar” can be anything, and so can “photos”.
                guard isApp || article != "my" && (!vague.contains(name)) && (!common.contains(name) || isPlain && article != "the") else { return nil }
                return (Opening(thing: app, isSite: false, name: name), after)
            }
            if let site = sites[name] ?? (last[0].contains(".") && count == 1 ? hosts[last[0]] : nil) { return (Opening(thing: site, isSite: true, name: name), after) }
        }
        return nil
    }

    /// For these, people mean the site, also where there is an app of that name.
    private static func webFirst(_ name: String) -> Bool { name.hasPrefix("google") || name == "gemini" }

    private static func suffixed(_ word: String, _ endings: Set<String>) -> String? {
        let parts = word.split(separator: "'")
        return parts.count == 2 && endings.contains(String(parts[1])) ? String(parts[0]) : nil
    }

    private static func follows(_ rest: ArraySlice<String>) -> Bool {
        guard let first = rest.first else { return true }
        if let second = rest.dropFirst().first, ["for me", "for us", "right now", "real quick", "ya da"].contains(first + " " + second) { return first != "ya" }
        return next.contains(first)
    }

    /// Takes away all that people say before they come to the point.
    private static func drop(_ phrases: [[String]], from words: ArraySlice<String>) -> ArraySlice<String> {
        var rest = words
        while let phrase = phrases.first(where: { rest.starts(with: $0) }) { rest = rest.dropFirst(phrase.count) }
        return rest
    }

    static func key(_ name: String) -> String { Wording.fold(name).filter { $0.isLetter || $0.isNumber } }

    // MARK: Words

    private static func list(_ text: String) -> [[String]] {
        text.split { $0 == "|" || $0.isNewline }.map { $0.split(separator: " ").map { Wording.fold(String($0)) } }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    }
    private static let fillers = list("""
        ok|okay|so|well|um|uh|hmm|hey|hi|hello|now|right|alright|great|good|nice|perfect|yeah|yes|yep|please|just|then|and|also|first|first of all|volaire|quickly|maybe|like
        can you|could you|would you|will you|can we|could we|let's|let us|i want you to|i want to|i'd like you to|i'd like to|i would like to|i need you to|i need to|go ahead and|i'm gonna|i wanna|if you could
        open a new tab|open a new tab and|open up a new tab|open up a new tab and|yeni sekme aç|yeni bir sekme aç|yeni sekmede
        tamam|peki|şimdi|hadi|haydi|bana|bir|bi|lütfen|önce|ve|sonra|hey|evet|şey|bir de
        """)
    private static let verbs = list("open|open up|pull up|bring up|go to|go over to|head to|head over to|launch|start|start up|fire up|show me|switch to|switch over to|take me to|navigate to|jump to|load|load up|go on|go on to|go into")
    private static let next: Set<String> = Set("""
        and then so because cause please i i'm i'll i'd can could would will let's we now also to again first real quickly
        ve sonra ardından lütfen şimdi orada oradan bana hemen ben bir
        """.split(whereSeparator: \.isWhitespace).map { Wording.fold(String($0)) })

    /// With these, the next thing to do begins, even without an “and”.
    private static let leading = list("go to|go on|search for|look for|look up")
    private static let joined: Set<String> = ["acip", "girip", "gidip"]
    private static let writing: Set<String> = Set("write type reply tell send add say answer respond text message email mail dictate gonder soyle ekle cevapla yanitla ilet".split(separator: " ").map(String.init))

    private static let browsers = ["chrome": "Google Chrome", "googlechrome": "Google Chrome", "safari": "Safari", "firefox": "Firefox", "arc": "Arc", "brave": "Brave Browser", "edge": "Microsoft Edge", "dia": "Dia"]
    /// Where on the web they want it. “And Chrome” is what “in Chrome” often sounds like.
    private static let places: [(words: [String], browser: String?)] = {
        var all: [(words: [String], browser: String?)] = []
        for word in ["on", "in", "using", "with", "via", "and"] {
            for (name, app) in browsers { all.append(([word] + (name == "googlechrome" ? ["google", "chrome"] : [name]), app)) }
        }
        for phrase in list("on google|in google|on the web|online|in the browser|in my browser|in a browser|on the browser|in a new tab|in the web browser") { all.append((phrase, nil)) }
        return all.sorted { $0.words.count > $1.words.count }
    }()

    /// Apps whose name is an everyday word. In a page, “go to notes” means something else, but “open Notes” rarely does.
    private static let common: Set<String> = ["notes", "calendar", "reminders", "weather", "dictionary", "stickies", "word", "teams", "steam", "screenshot", "console", "terminal", "cursor", "chess", "magnifier", "grapher", "docker", "screensharing", "printcenter"]
    /// With these it stays open even then. The model sees the screen, and knows.
    private static let vague: Set<String> = ["maps", "music", "photos", "messages", "mail", "news", "books", "contacts", "stocks", "clock", "home", "tips", "preview", "settings", "pages", "numbers", "podcasts", "journal", "passwords", "phone",
                                             "games", "tv", "shortcuts", "apps", "paper", "research", "developer", "transporter", "siri", "siriai", "missioncontrol", "timemachine"]
    /// These turn on the camera or the microphone, or change something by themselves.
    private static let never: Set<String> = ["facetime", "photobooth", "quicktimeplayer", "voicememos", "automator", "migrationassistant", "installer", "imagecapture"]

    /// What is installed, looked up once.
    static let installed: [String: String] = {
        var found: [String: String] = [:]
        for folder in ["/System/Applications/Utilities", "/System/Applications", "/Applications"] {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where item.hasSuffix(".app") {
                let app = String(item.dropLast(4)), short = app.replacing(#/ ?\(.*\)$/#, with: "")
                for name in [app, short, app.replacing(#/^Microsoft /#, with: ""), app.replacing(#/\.us$/#, with: "")] where key(name).count > 1 && !never.contains(key(app)) { found[key(name)] = app }
            }
        }
        // “Apple Music” is the app here, although it is a site as well.
        for app in ["Music", "TV", "Notes", "Maps", "Mail", "Calendar", "Podcasts", "Books", "Reminders", "News", "Photos"] where found[key(app)] != nil { found["apple" + key(app)] = app }
        for (name, app) in ["chrome": "Google Chrome", "vscode": "Visual Studio Code", "vsc": "Visual Studio Code", "systempreferences": "System Settings", "imessage": "Messages"] where found[key(app)] != nil { found[name] = app }
        if FileManager.default.fileExists(atPath: "/System/Library/CoreServices/Finder.app") { found["finder"] = "Finder" }
        return found
    }()

    /// Front pages that people call by a name. Where that could be another country's or another kind of thing, the model decides.
    private static let sites: [String: String] = {
        var all: [String: String] = [:]
        for line in """
            google www.google.com|gmail mail.google.com|google docs docs.google.com|google sheets sheets.google.com|google slides slides.google.com|google drive drive.google.com|google calendar calendar.google.com|google maps maps.google.com
            google translate translate.google.com|google photos photos.google.com|google news news.google.com|google scholar scholar.google.com|notebooklm notebooklm.google.com|gemini gemini.google.com|google gemini gemini.google.com|ai studio aistudio.google.com|google colab colab.research.google.com
            youtube www.youtube.com|youtube music music.youtube.com|github github.com|gitlab gitlab.com|twitter x.com|reddit www.reddit.com|wikipedia www.wikipedia.org|instagram www.instagram.com|facebook www.facebook.com|linkedin www.linkedin.com|pinterest www.pinterest.com
            netflix www.netflix.com|twitch www.twitch.tv|tiktok www.tiktok.com|spotify open.spotify.com|apple music music.apple.com|imdb www.imdb.com|chatgpt chatgpt.com|claude claude.ai|perplexity www.perplexity.ai|grok grok.com|hacker news news.ycombinator.com
            product hunt www.producthunt.com|notion www.notion.so|figma www.figma.com|linear linear.app|canva www.canva.com|vercel vercel.com|supabase supabase.com|hugging face huggingface.co|stack overflow stackoverflow.com|arxiv arxiv.org|kaggle www.kaggle.com
            bbc www.bbc.com|bbc news www.bbc.com|cnn www.cnn.com|new york times www.nytimes.com|airbnb www.airbnb.com|skyscanner www.skyscanner.com|tripadvisor www.tripadvisor.com|icloud www.icloud.com
            trendyol www.trendyol.com|hepsiburada www.hepsiburada.com|sahibinden www.sahibinden.com|obilet www.obilet.com|yemeksepeti www.yemeksepeti.com|getir getir.com|n11 www.n11.com|ekşi sözlük eksisozluk.com
            """.split(whereSeparator: { $0 == "|" || $0.isNewline }) {
            let parts = line.split(separator: " ")
            all[key(parts.dropLast().joined())] = "https://" + parts.last!
        }
        return all
    }()
    private static let hosts: [String: String] = Dictionary(sites.values.flatMap { site in
        let host = String(site.dropFirst(8))
        return [(host, site), (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, site)]
    }, uniquingKeysWith: { one, _ in one })
}
