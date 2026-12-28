import Foundation
import Testing
@testable import VolaireLive

/// What may be clicked while the user is still speaking, and what waits for the end of the sentence.
struct EarlyClickTests {
    private func target(_ names: String..., role: String = "AXLink", app: String = "Google Chrome", bundle: String = "com.google.Chrome", page: String = "https://example.com/", link: String = "https://example.com/pages/12") -> Target {
        var target = Target(app: app, bundle: bundle, role: role, names: names)
        if role == "AXLink" { target.link = URL(string: link) }
        target.page = page.replacing("https://", with: "")
        return target
    }

    private func isEarly(_ target: Target, _ line: String? = nil) throws -> Bool {
        let step = try Step.parse(line ?? "click 10,10 \(target.names.first ?? "")")
        return Consequence.isHarmless(step, on: target)
    }

    @Test func linksAndTabsAreFollowed() throws {
        #expect(try isEarly(target("All notebooks", page: "https://gemini.google.com/app")))
        #expect(try isEarly(target("Weather in Izmir", page: "https://chatgpt.com/")))
        #expect(try isEarly(target("Pricing")))
        #expect(try isEarly(target("new", page: "https://news.ycombinator.com/news")))
        #expect(try !isEarly(target("New", role: "AXButton")))
        #expect(try isEarly(target("Pull requests", page: "https://github.com/a/b")))
        #expect(try isEarly(target("Issues 12", role: "AXTab", page: "https://github.com/a/b")))
        #expect(try isEarly(target("Kitaplık", page: "https://example.com.tr/")))
    }

    @Test func aButtonHasToSayThatItOnlyShowsSomething() throws {
        #expect(try isEarly(target("Show more", role: "AXButton")))
        #expect(try isEarly(target("Open sidebar", role: "AXButton")))
        #expect(try isEarly(target("Main menu", role: "AXPopUpButton")))
        for name in ["Save", "Continue", "Weather", "More like this post", "OK", "x", "Share", "Uygula"] {
            #expect(try !isEarly(target(name, role: "AXButton")), "\(name)")
        }
    }

    @Test func aLinkThatDoesSomethingWaits() throws {
        for name in ["Log out", "Sign in with Google", "Log in", "Check in online", "Opt out", "Buy now", "Add to cart", "Subscribe", "Unsubscribe", "Delete", "Remove", "Follow", "Like", "Download", "Çıkış yap", "Sepete ekle", "Satın al", "Abmelden", "Kaufen",
                     "Accept all", "Confirm your address", "Reply", "Send", "Call us", "Install", "Run", "Create pull request", "Pull", "Approve", "Mark all as read", "Turn off", "Upgrade", "Empty Trash", "New chat", "Setup.pkg"] {
            #expect(try !isEarly(target(name)), "\(name)")
        }
    }

    /// Every one of these does something as soon as it is clicked.
    @Test func whatActsAtOnceWaits() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/deeds.tsv")
        let rows = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        #expect(rows.count > 300)
        for row in rows {
            let isApp = row[2].hasPrefix("app:")
            var target = Target(app: isApp ? "App" : "Google Chrome", bundle: isApp ? String(row[2].dropFirst(4)) : "com.google.Chrome", window: row[5], role: row[1], names: [row[3]])
            if !isApp { target.page = row[2] == "-" ? "" : row[2] }
            if row[1] == "AXLink" { target.link = URL(string: row[6].isEmpty ? "https://example.com/pages/12" : row[6]) }
            #expect(try !isEarly(target), "\(row[3]) (\(row[2])): \(row[4])")
        }
    }

    /// The name of a link can be anything. Its address says more.
    @Test func whereALinkLeads() {
        for address in ["https://news.ycombinator.com/item?id=4242", "https://news.ycombinator.com/newest", "https://github.com/a/b/issues", "https://github.com/a/b/pulls?q=is%3Aopen", "https://en.wikipedia.org/wiki/Mars_(planet)",
                        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1", "https://gemini.google.com/notebooks/abc", "https://gemini.google.com/app/1f3c", "https://chatgpt.com/c/12-ab", "https://www.trendyol.com/marka/urun-p-123?boutiqueId=61&merchantId=4",
                        "https://www.amazon.com/dp/B0ABC?ref=sr_1_1&keywords=buy+a+lamp&qid=17", "https://www.google.com/search?q=how+to+cancel&udm=2", "https://www.nytimes.com/2026/12/28/world/how-to-cancel-a-trip-and-get-paid.html",
                        "https://www.reddit.com/r/swift/comments/1a/", "https://docs.google.com/document/d/1/edit", "https://www.google.com/url?q=https://example.com/a&sa=U"] {
            #expect(Address.onlyShows(URL(string: address)!), "\(address)")
        }
        for address in ["https://news.ycombinator.com/vote?id=1&how=up&auth=ab&goto=news", "https://example.com/logout", "https://example.com/users/sign_out", "https://example.com/a?action=delete", "https://example.com/a?do=logout", "https://example.com/item/4/delete",
                        "https://example.com/cart/add?id=4", "https://example.com/unsubscribe/abc", "https://example.com/a#", "https://example.com/a#cancel", "javascript:void(0)", "tel:+905551112233", "mailto:a@example.com", "sms:+905551112233",
                        "https://zoom.us/j/1", "https://us02web.zoom.us/j/1", "https://www.google.com/url?q=https://zoom.us/j/1", "https://t.co/abc", "https://wa.me/905551112233", "https://example.com/app.dmg", "https://user:pass@example.com/", "http://192.168.1.1/reboot", "http://localhost:3000/a",
                        "https://example.atlassian.net/secure/AssignIssue.jspa?id=1", "https://jenkins.example.com/job/a/build", "https://example.com/verify?token=ab", "https://example.com/wp-admin/comment.php?c=1&_wpnonce=ab", "https://en.wikipedia.org/w/index.php?title=A&action=rollback",
                        "https://www.paypal.com/myaccount", "https://accounts.google.com/v3", "https://www.linkedin.com/in/anna", "https://www.airbnb.com/guest/messages/1", "https://www.googleadservices.com/pagead/aclk?sa=L", "https://ornek.com.tr/uyelik/iptal", "https://ornek.com.tr/sepet/ekle/4",
                        "https://example.com/Account/LogOff", "https://example.com/users/log_out", "https://example.com/log-out", "https://example.com/opt-out/abc", "https://admin.example.com/products/12/toggle-active", "https://forum.example.com/viewtopic.php?f=1&t=2&bookmark=1&hash=ab12",
                        "https://katalog.example.edu.tr/odunc/12/uzat", "https://acme.pagerduty.com/incidents/P1/acknowledge", "https://example.com/users/auth/google_oauth2", "https://unsubscribe.example.com/u/abc", "https://example.com/away?to=//zoom.us/j/1",
                        "https://chat.whatsapp.com/ABCDEF", "https://home.example.com/light?state=off", "https://example.com/rate/12/4", "https://example.com/poll/12?choice=2", "https://example.com/queue/12/move-up"] {
            #expect(!Address.onlyShows(URL(string: address)!), "\(address)")
        }
    }

    /// A chat or a video is called whatever it is about.
    @Test func theNameOfAThingToLookAtIsATitle() throws {
        for (name, link, page) in [("Business plan", "https://gemini.google.com/notebook/1f", "gemini.google.com/app"), ("Volaire launch notes", "https://gemini.google.com/app/1f", "gemini.google.com/app"), ("Yeni iş fikirleri", "https://chatgpt.com/c/1", "chatgpt.com"),
                                   ("Fix login bug", "https://github.com/a/b/issues/12", "github.com/a/b"), ("build-app.sh", "https://github.com/a/b/blob/main/Scripts/build-app.sh", "github.com/a/b"), ("Buy Me a Coffee", "https://open.spotify.com/track/0Vj", "open.spotify.com/search"),
                                   ("Order of operations", "https://en.wikipedia.org/wiki/Order_of_operations", "google.com/search"), ("History", "https://en.wikipedia.org/wiki/Istanbul#History", "en.wikipedia.org/wiki/Istanbul"),
                                   ("Next", "https://www.google.com/search?q=gemini&start=10", "google.com/search"), ("Sonraki", "https://example.com.tr/liste?sayfa=2", "example.com.tr/liste"), ("More", "https://news.ycombinator.com/?p=2", "news.ycombinator.com")] {
            #expect(try isEarly(target(name, page: page, link: link)), "\(name)")
        }
        // The model means something else, or the address does more than show it.
        #expect(try !isEarly(target("Business plan", page: "gemini.google.com/app", link: "https://gemini.google.com/app/1f"), "click 10,10 Delete"))
        for (name, link) in [("Next", "https://example.com/checkout/2"), ("Next", "https://example.com/survey"), ("upvote", "https://news.ycombinator.com/vote?id=1&how=up"), ("Edit", "https://github.com/a/b/edit/main/README.md"), ("Log out", "https://gemini.google.com/logout"),
                             ("Business plan", "https://gemini.google.com.example.org/app/1f"), ("Report", "https://github.com/login/oauth/authorize?client_id=1")] {
            #expect(try !isEarly(target(name, link: link)), "\(name) \(link)")
        }
    }

    @Test func aLinkWithoutAnAddressWaits() throws {
        var link = target("Pricing")
        #expect(try isEarly(link))
        link.link = nil
        #expect(try !isEarly(link))
        link = target("Pricing", page: "")
        #expect(try !isEarly(link), "It could be on any page")
    }

    @Test func aTabOnAPageIsOnlyShown() throws {
        var tab = target("Overview", role: "AXRadioButton")
        #expect(try !isEarly(tab), "A choice in a form has the same role")
        tab.tab = true
        #expect(try isEarly(tab))
    }

    @Test func rowsInCalmApps() throws {
        #expect(try isEarly(target("Shopping list", role: "AXStaticText", app: "Notes", bundle: "com.apple.Notes")))
        #expect(try isEarly(target("Report 2026", role: "AXImage", app: "Finder", bundle: "com.apple.finder")))
        #expect(try !isEarly(target("Living Room Lamp", role: "AXStaticText", app: "Home", bundle: "com.apple.Home")))
    }

    /// Opening a message tells who sent it, a contact is called at once, and in a bank any name can stand on anything.
    @Test func somePlacesAlwaysWait() throws {
        #expect(try !isEarly(target("Anna", role: "AXRow", app: "WhatsApp", bundle: "net.whatsapp.WhatsApp")))
        #expect(try !isEarly(target("Anna", role: "AXRow", app: "Messages", bundle: "com.apple.MobileSMS")))
        #expect(try !isEarly(target("Anna", role: "AXCell", app: "FaceTime", bundle: "com.apple.FaceTime")))
        #expect(try !isEarly(target("Overview", page: "https://www.paypal.com/home")))
        #expect(try !isEarly(target("Details", page: "https://accounts.google.com/v3/signin")))
        #expect(try !isEarly(target("Safari", role: "AXDockItem", app: "Dock", bundle: "com.apple.dock")))
        #expect(try !isEarly(target("Notes", role: "AXRow", app: "1Password", bundle: "com.1password.1password")))
    }

    @Test func onlyAPlainClickOnSomethingKnownIsEarly() throws {
        let link = target("Pricing")
        #expect(try !isEarly(link, "double 10,10 Pricing"))
        #expect(try !isEarly(link, "right click 10,10 Pricing"))
        #expect(try !isEarly(link, "click 10,10 Buy"), "What the model calls it counts too")
        #expect(try !isEarly(target(), "click 10,10 Pricing"), "Nothing says what is there")
        for change in [{ $0.unread = true }, { $0.secure = true }, { $0.sheet = true }] as [(inout Target) -> Void] {
            var other = link
            change(&other)
            #expect(try !isEarly(other))
        }
    }

    /// Nothing may be early that would be asked about at the end.
    @Test func whatNeedsAYesIsNeverEarly() throws {
        for row in try ConsequenceTableTests.rows() {
            let step = try Step.parse(row.line)
            guard Consequence.isHarmless(step, on: row.on.target) else { continue }
            #expect(row.expected == "go" && row.chosen ?? "go" == "go", "\(row.id)  \(row.line)  \(row.on.app ?? "") \(row.on.names ?? [])")
        }
    }

    @Test func chatsWithNobodyAtTheOtherEnd() {
        #expect(Places.isAssistant(target("a", page: "https://gemini.google.com/app")) && Places.isAssistant(target("a", app: "ChatGPT", bundle: "com.openai.chat")))
        #expect(!Places.isAssistant(target("a", page: "https://chatgpt.com.example.org/")) && !Places.isAssistant(target("a", page: "https://web.whatsapp.com/")))
    }
}
