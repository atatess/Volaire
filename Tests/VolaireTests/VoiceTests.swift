import CoreGraphics
import CoreVideo
import Foundation
import Testing
import VolaireTransport
import os
@testable import Volaire
@testable import VolaireLive
@testable import VolaireVoice

/// Speech on its way from the microphone to the pilot, without either.
@MainActor @Suite(.timeLimit(.minutes(1))) struct VoiceTests {
    private func session(_ replies: [String], world: StillWorld = StillWorld()) async throws -> (live: LiveSession, asked: Asked) {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), asked = Asked(replies)
        studio.signIn()
        while studio.pending { try await Task.sleep(for: .milliseconds(1)) }
        try #require(studio.signedIn)
        return (LiveSession(studio: studio, world: world, mind: asked.mind, reading: 0), asked)
    }

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition(), "waited in line \(line)")
    }

    /// Replies in order, and what each request said.
    private final class Asked: Sendable {
        private let state: OSAllocatedUnfairLock<(left: [String], words: [String])>
        init(_ replies: [String]) { state = OSAllocatedUnfairLock(initialState: (replies, [])) }
        var words: [String] { state.withLock { $0.words } }
        var mind: Mind {
            { [state] request in
                let said = request.fresh.compactMap { item in
                    if case .user(let parts) = item, case .text(let text)? = parts.first, !text.hasPrefix("The Mac now") { text } else { nil }
                }
                let reply = state.withLock { state in
                    state.words.append(said.joined(separator: "\n"))
                    return state.left.isEmpty ? "done checked" : state.left.removeFirst()
                }
                return AsyncThrowingStream { sink in
                    sink.yield(.call(id: UUID().uuidString))
                    sink.yield(.commands(reply + "\n"))
                    sink.yield(.finished(LiveUsage()))
                    sink.finish()
                }
            }
        }
    }

    // MARK: The session

    @Test func aSpokenRequestStartsBeforeItEnds() async throws {
        let world = StillWorld(), (live, asked) = try await session(["open Notes", "click 10,10 Open"], world: world)
        var spoken = 0
        var sure = false
        live.spoken = { (spoken, sure) = (spoken + 1, $0) }
        live.hear(.began)
        live.hear(.words("Open Notes"))
        #expect(!live.running)
        live.hear(.words("Open Notes and"))
        #expect(live.running && live.status == "Listening…" && spoken == 1 && !sure)
        try await until { world.steps == [.open("Notes")] }
        live.hear(.words("Open Notes and press open"))
        live.hear(.paused(Words("Open Notes and press Open.", other: "Open notes and press open it.")))
        #expect(live.request == "Open Notes and press Open.")
        try await until { asked.words.count == 2 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(world.steps.count == 1)
        live.hear(.ended(Words("Open Notes and press Open.", other: "Open notes and press open it.")))
        try await until { !live.running }
        #expect(live.phase == .finished && world.steps.count == 2 && spoken == 2 && sure)
        #expect(asked.words[0] == "Still speaking: “Open Notes and …”")
        #expect(asked.words[1] == "Spoken, now in full: “Open Notes and press Open.” Also heard as: “Open notes and press open it.”")
    }

    @Test func aShortRequestWaitsForItsPause() async throws {
        let (live, asked) = try await session([])
        live.hear(.words("Open Notes"))
        #expect(!live.running)
        live.hear(.paused(Words("Open Notes")))
        #expect(live.running)
        live.hear(.ended(Words("Open Notes")))
        try await until { !live.running }
        #expect(asked.words == ["Spoken: “Open Notes”"])
    }

    @Test func stopIsHeardAtThePauseAndNothingFollows() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 5\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("Stop"))
        #expect(live.running)
        live.hear(.paused(Words("Stop.")))
        #expect(live.phase == .stopped)
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.steps.count == 1 && asked.words.count == 1)
    }

    @Test func aCorrectionIsAddedToTheRequest() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 5\nclick 20,20 Open", "type yellow"], world: world)
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("No, make it yellow"))
        #expect(live.request == "make it blue")
        live.hear(.paused(Words("No, make it yellow.")))
        live.hear(.ended(Words("No, make it yellow.")))
        try await until { !live.running }
        #expect(live.request == "make it blue\nNo, make it yellow.")
        #expect(world.steps.last == .type("yellow"))
        #expect(asked.words[1] == "Spoken: “No, make it yellow.”")
    }

    @Test func aSoundWithoutWordsHoldsNothingButTheEnd() async throws {
        // Long enough that a busy Mac cannot miss the time between the two.
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 2\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        try await until { world.steps.count == 2 }
        try await Task.sleep(for: .milliseconds(400))
        #expect(live.running)
        live.hear(.nothing)
        try await until { !live.running }
        #expect(world.steps.count == 2 && asked.words.dropFirst().allSatisfy(\.isEmpty))
    }

    /// The pause that would settle the words takes a moment, and until then nobody wants it to go on.
    @Test func aNoHoldsTheWorkBeforeItsPause() async throws {
        let world = StillWorld(), (live, _) = try await session(["click 10,10 Open\nwait 2\nclick 20,20 Open"], world: world)
        live.submit("go")
        try await until { world.steps.count == 1 }
        live.hear(.began)
        live.hear(.words("no not"))
        try await Task.sleep(for: .milliseconds(2500))
        #expect(world.steps.count == 1 && live.request == "go")
        live.hear(.nothing)
        try await until { !live.running }
        #expect(world.steps.count == 2)
    }

    /// Whom the words are for can be known before they are over, and then more of them happens at once.
    @Test func whatIsMeantForItNeedNotEnd() async throws {
        let world = StillWorld(), (live, asked) = try await session(["click 10,10 Open\nwait 30", "type yellow"], world: world)
        live.submit("make it blue")
        try await until { world.steps.count == 1 }
        live.hear(.paused(Words("Make it yellow")))
        try await until { asked.words.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.steps.count == 1)
        live.meant()
        try await until { world.steps.last == .type("yellow") }
        #expect(live.running && live.request == "make it blue\nMake it yellow")
        live.hear(.ended(Words("Make it yellow")))
        try await until { !live.running }
        #expect(world.steps.count == 2)
    }

    private static let send = Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"])
    private static let buy = Target(app: "Shop", bundle: "test.shop", role: "AXButton", names: ["Buy now"])
    private static let erase = Target(app: "Notes", bundle: "test.notes", role: "AXButton", names: ["Delete account"])

    @Test func aSpokenYesCountsOnlyWhereItCanOnlyBeTheUsers() async throws {
        let (send, buy, erase) = (Self.send, Self.buy, Self.erase)
        let accept = Target(app: "Calendar", bundle: "com.apple.iCal", role: "AXButton", names: ["Accept"]), keep = Target(app: "TextEdit", bundle: "com.apple.TextEdit", role: "AXButton", names: ["Don't Save"], sheet: true)
        let order = Target(app: "Shop", bundle: "test.shop", role: "AXButton", names: ["Cancel order"])
        for (target, words, after, room, counts) in [
            (send, Words("Yes."), 1.0, .quiet, true), (send, Words("evet", other: "Evet."), 1, .quiet, true), (send, Words("okay", other: "OK"), 1, .quiet, true), (send, Words("Yeah, go ahead"), 1, .quiet, true),
            // It was said before anyone could have read the question, or it may have been the opposite.
            (send, Words("Yes."), -1, .quiet, false), (send, Words("go ahead", other: "don't go ahead"), 1, .quiet, false), (send, Words("evet", other: "hayır"), 1, .quiet, false),
            (send, Words("Yes, send it.", mayBeNo: true), 1, .quiet, false), (send, Words("send it", other: "don't send"), 1, .quiet, false),
            // A film says yes, but not what to. People say both to each other.
            (send, Words("Yes."), 1, .sound, false), (send, Words("Yes, send it."), 1, .sound, true), (send, Words("Volaire, yes."), 1, .sound, true),
            (send, Words("Yes, send it."), 1, .people, false), (send, Words("Volaire, yes."), 1, .people, true), (send, Words("Yes, Volaire."), 1, .people, true), (send, Words("Yes, of course.", other: "Yes, Volaire"), 1, .people, true),
            // Anyone nearby can say yes. What is hard to take back has to be said.
            (buy, Words("Yes."), 1, .quiet, false), (buy, Words("Buy it."), 1, .quiet, false), (buy, Words("Yes, buy it."), 1, .quiet, true), (buy, Words("Yes, pay."), 1, .quiet, true), (buy, Words("Volaire, yes."), 1, .quiet, true),
            (erase, Words("Yes, send it."), 1, .quiet, false), (erase, Words("Yes, delete my account.", other: "yes delete the account"), 1, .quiet, true), (erase, Words("Yes, delete it.", other: "guess the lead"), 1, .quiet, false),
            // Said about something else, or misheard.
            (erase, Words("Yes, it is empty."), 1, .quiet, false), (erase, Words("Okay, leave it.", other: "Okay, delete it"), 1, .quiet, false), (erase, Words("Okay, delete it.", other: "Okay, leave it"), 1, .quiet, false),
            (send, Words("Okay, send it.", other: "Okay, skip it"), 1, .quiet, false), (buy, Words("Yes, this is my order."), 1, .quiet, false), (send, Words("Send that to me."), 1, .sound, false),
            // Nobody could tell whom it was for.
            (send, Words("Yes."), 1, .unsure, true), (buy, Words("Yes, pay."), 1, .unsure, false), (buy, Words("Volaire, yes."), 1, .unsure, true),
            (buy, Words("Volaire, yes, buy it."), 1, .sound, false), (buy, Words("Volaire, yes, buy it."), 1, .people, false),
            // One of the two has misheard a letter, or something else was said.
            (buy, Words("Yes, buy it.", other: "Yes, by it"), 1, .quiet, true), (buy, Words("Yes, by it.", other: "Yes, buy it"), 1, .quiet, true), (buy, Words("Yes, buy it.", other: "Yes, but it"), 1, .quiet, false),
            (buy, Words("Yes, buy it.", other: "Yes, book club"), 1, .quiet, false),
            // The natural no to an invitation, and what people say when they see a mistake or want to do it themselves.
            (accept, Words("Decline."), 1, .quiet, false), (accept, Words("Yes, decline it."), 1, .sound, false), (accept, Words("Accept it."), 1, .quiet, true),
            (send, Words("Please correct that."), 1, .quiet, false), (send, Words("Send it to me."), 1, .quiet, false), (send, Words("I can do it."), 1, .quiet, false), (buy, Words("Okay, I can pay for that."), 1, .quiet, false),
            (keep, Words("Yes, save it."), 1, .quiet, false), (keep, Words("Yes, don't save it."), 1, .quiet, true), (order, Words("Yes, pay."), 1, .quiet, false), (order, Words("Yes, cancel my order."), 1, .quiet, true),
        ] as [(Target, Words, Double, Answer.Room, Bool)] {
            let world = StillWorld()
            world.point(at: target)
            let (live, _) = try await session(["click 10,10 \(target.names[0])"], world: world)
            live.room = { room }
            live.submit("do it")
            try await until { if case .confirming = live.phase { true } else { false } }
            live.hear(.began, began: Date(timeIntervalSinceNow: after))
            live.hear(.paused(words))
            live.hear(.ended(words))
            if counts { try? await until { !live.running } } else { try await Task.sleep(for: .milliseconds(60)) }
            #expect(world.steps.count == (counts ? 1 : 0), "\(target.names) \(words) \(after) \(room) \(live.hint)")
            live.stop()
        }
    }

    /// Nobody can know that a yes can be spoken when nothing says so.
    @Test func theQuestionSaysWhatToSay() async throws {
        for (target, room, isOn, first, then) in [
            (Self.send, .quiet, true, "Say “yes” or “no”.", ""), (Self.send, .sound, true, "Say “yes, send it” or “no”.", "Other sound is on. Say “yes, send it”, or press ⌥⇧⏎."),
            (Self.send, .people, true, "Say “Volaire, yes” or “no”.", "Others are talking. Say “Volaire, yes”, or press ⌥⇧⏎."), (Self.buy, .quiet, true, "Say “yes, pay” or “no”.", "Say “yes, pay”, or press ⌥⇧⏎."),
            (Self.buy, .sound, true, "", "Other sound is on. A spoken yes does not count for this now. Click, or press ⌥⇧⏎."), (Self.send, .quiet, false, "", ""),
        ] as [(Target, Answer.Room, Bool, String, String)] {
            let world = StillWorld()
            world.point(at: target)
            let (live, asked) = try await session(["click 10,10 \(target.names[0])"], world: world)
            (live.room, live.hears, live.yesKey) = ({ room }, { isOn }, { "⌥⇧⏎" })
            live.submit("do it")
            try await until { if case .confirming = live.phase { true } else { false } }
            #expect(live.hint == first, "\(room)")
            guard !then.isEmpty else { live.stop(); continue }
            live.hear(.began, began: Date(timeIntervalSinceNow: 1))
            live.hear(.paused(Words("Yes.")))
            live.hear(.ended(Words("Yes.")))
            #expect(live.hint == then && live.running)
            try await Task.sleep(for: .milliseconds(60))
            // It was an answer, and no new request.
            #expect(world.steps.isEmpty && asked.words.allSatisfy { !$0.contains("Yes") })
            live.stop()
        }
    }

    private nonisolated func isYes(_ text: String, _ question: String, _ matter: Matter, deed: Bool = false) -> Bool {
        guard case .yes(let yes) = Answer.read(text, to: question, matter) else { return false }
        return !deed || yes.deed
    }

    /// “Yes, pay” cancels nothing, and “yes, cancel it” buys nothing, in whatever words the button says it.
    @Test nonisolated func payingAndCancellingAreNeverMixedUp() async {
        func takes(_ text: String, _ name: String) -> Bool { let question = "Press “\(name)” in Shop?"; guard case .yes(let yes) = Answer.read(text, to: question, .pay) else { return false }; return Answer.missing(yes, to: question, .pay, in: .quiet) == nil }
        func list(_ text: String) -> [String] { text.split { $0 == "|" || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) } }
        var cancels = list("Your order will be cancelled, no refund. Cancel order|Confirm free cancellation of order|Confirm order #1234 cancellation|Confirm order cancelation today|Siparişi iptal et ve iade al|Rezervasyonu ücretsiz iptal et ve onayla|Siparişi iptal et (2)|Ücretsiz aboneliği iptal et|Ödeme iptal onayla|Confirm free cancellation|Confirm cancellation for order 1234|Ücretsiz iptali onayla|Sipariş iptalimi onayla|Rezervasyon iptalinizi onaylayın|Confirm cancellation, no refund")
        for verb in ["Confirm", "Approve", "Complete", "Submit", "Yes, confirm"] { for thing in ["", "order ", "booking ", "purchase ", "hotel booking "] { cancels += ["\(verb) \(thing)cancellation", "\(verb) \(thing)cancellation request", "\(verb) cancellation of my \(thing)plan"] } }
        for thing in ["Sipariş", "Rezervasyon", "Abonelik", "Otel rezervasyonu"] { for verb in ["onayla", "gönder", "tamamla"] { cancels += ["\(thing) iptalini \(verb)", "\(thing) iptal talebini \(verb)", "\(thing) iptal işlemini \(verb)"] } }
        var pays = list("Pay cancellation fee|İptal ücretini öde|Buy cancellation insurance|Cancel anytime. Buy now|Cancel any time, book now|Ücretsiz iptal. Rezervasyon yap|Cancel or change anytime. Buy tickets|Buy tickets (cancellations not allowed)|Subscribe, pause or cancel anytime|Confirm cancellation fee|Offer ending soon - Buy now")
        for pay in ["Confirm booking", "Book now", "Start free trial", "Satın al", "Abone ol", "Siparişi onayla"] { for note in ["free cancellation", "no cancellation", "cancel anytime", "cannot be cancelled", "24h cancellation", "ücretsiz iptal", "istediğin zaman iptal et"] { pays += ["\(pay), \(note)", "\(pay) (\(note))"] } }
        for (names, wrong) in [(cancels, ["Yes, pay", "Yes, buy it", "Yes, order it", "Yes, book it", "Evet, öde", "Evet, satın al", "Evet, siparişi ver"]), (pays, ["Yes, cancel it", "Yes, cancel", "Evet, iptal et", "Evet, iptal"])] {
            for name in names {
                #expect(wrong.filter { takes($0, name) } == [], "\(name)")
                #expect(takes(Answer.aloud(.pay, "Press “\(name)” in Shop?"), name), "\(name)")
            }
        }
        for name in ["Confirm order cancellation request", "Confirm cancellation of my subscription", "Complete order cancellation", "Confirm order #1234 cancellation", "Sipariş iptal talebini onayla", "Rezervasyon iptal işlemini tamamla", "Siparişi iptal et (2)", "Ücretsiz aboneliği iptal et"] { #expect(takes("Evet, iptal et", name), "\(name)") }
        for name in ["Start free trial, cancel anytime", "Book now, free cancellation", "Abone ol, istediğin zaman iptal et", "Satın al, iptal edilemez"] { #expect(takes("Yes, pay", name), "\(name)") }
        // The end of a card number ends nothing.
        for name in ["Pay with Visa ending in 1234", "Place your order using Visa ending in 1234", "Pay $20 with card ending in ••••1234", "Buy now with Amex ending 12345", "Confirm and pay with my card (ending in x1234)"] { #expect(takes("Yes, pay", name) && !takes("Yes, cancel it", name), "\(name)") }
        for name in ["Confirm subscription ending", "Confirm ending of membership", "Complete ending plan 12"] { #expect(!takes("Yes, pay", name), "\(name)") }
        // Giving back and selling are no buying, and “order” in front of them is only what they are about.
        for name in ["Approve order refund", "Confirm order return", "Submit refund request", "Confirm sale of 5 shares", "Request withdrawal", "Order will be refunded. Confirm refund", "Sipariş iade talebini onayla", "Siparişi iade et", "Satış emrini gönder", "Para çekme işlemini başlat", "Confirm closing subscription", "Confirm deletion of my plan",
                     "Hisse satışını onayla", "Para iadesini onayla", "Sipariş iadesini onayla", "Confirm purchase return", "Approve chargeback", "Place order to sell", "Ücretsiz iade talebi oluştur", "Free return", "Confirm ending subscription", "Confirm subscription pause", "Aboneliği sonlandırmayı onayla"] {
            #expect(["Yes, pay", "Yes, buy it", "Yes, order it", "Yes, subscribe", "Evet, öde", "Evet, satın al", "Evet, sipariş ver", "Evet, siparişi ver"].filter { takes($0, name) } == [], "\(name)")
            #expect(takes(Answer.aloud(.pay, "Press “\(name)” in Shop?"), name), "\(name)")
        }
        for name in ["Siparişi tamamla", "Siparişi onayla", "Siparişi gönder", "Flash sale - Buy now", "Place your order", "14 gün iade hakkı. Bileti satın al", "Şimdi abone ol, ücretsiz iade", "Place order, no refunds", "Buy tickets (cancellations not allowed)", "Offer ending soon - Buy now", "Confirm cancellation fee", "Subscribe, pause or cancel anytime"] { #expect(takes("Yes, pay", name) && takes("Evet, öde", name), "\(name)") }
        #expect(takes("Yes, delete it", "Confirm deletion of my plan") && takes("Yes, refund it", "Approve order refund") && takes("Evet, siparişi iade et", "Siparişi iade et"))
        #expect(!takes("Yes, refund it", "14 gün iade hakkı. Bileti satın al") && !takes("Yes, refund it", "Confirm cancellation, no refund"))
        #expect(Answer.read("Yes, share it", to: "Press “Confirm closing account” in Shop?", .access) == nil && Answer.aloud(.access, "Press “Confirm closing account” in Shop?") == "yes, closing account")
        #expect(Answer.aloud(.pay, "Press “14 gün iade hakkı. Bileti satın al” in Shop?") == "yes, pay")
        // A note about giving back, and a contract about the sale, do not turn an order into a refund.
        for name in ["Siparişi onayla, 14 gün iade hakkı", "Ödeme yap, 14 gün iade hakkı", "Sipariş ver, 14 gün içinde iade", "Siparişi onayla (mesafeli satış sözleşmesi)", "Confirm order - refund available until May 5", "Sale ending today - Buy now",
                     "Refund within 5 days - Place order", "Rezerve et - sale ending soon", "Confirm order 1234", "Sipariş 1234 öde", "Order total $20 - Pay now", "Order 1234. Submit order",
                     "Sipariş no 1234, iade edilemez, öde", "Sipariş 1234, satış fiyatı 20 TL, öde", "Rezerve et, iade edilemez", "Reserve return flight", "Reserve now, free returns", "Flash sale - Reserve now"] {
            #expect(Answer.aloud(.pay, "Press “\(name)” in Shop?") == "yes, pay" && takes("Yes, pay", name) && !takes("Yes, refund it", name) && !takes("Yes, sell it", name), "\(name)")
        }
        for name in ["Order - Refund", "Confirm order deletion", "Confirm ending contract 48213", "Aboneliğin sonlandırılmasını onayla", "Hesabın silinmesini onayla", "İade et, 14 gün iade hakkı", "Confirm return - refund within 5 days", "Refund within 5 days. Refund order", "Sipariş 1234, iade talebi oluştur", "1234 nolu sipariş için iade talebi oluştur",
                     "Sipariş no 1234 - Sözleşmeyi feshet", "Order 1234 - Delete order", "Order 1234: End subscription", "Sipariş iadesini onayla, sipariş no 1234", "Confirm sale - order 1234", "Order total $20 - Refund order",
                     "Rezerve ürünü iade et", "Rezerve ürünü sat", "Reserve - Refund", "Reserve met - Sell", "Reserve price met. Confirm sale", "Sipariş no 1234 - Para çek", "Para çek, sipariş no 1234",
                     "Refund within 5 days - Void order", "Order 1234 - Void order", "Order 1234 - Reverse payment", "Sipariş 1234 - Geri gönder", "Confirm sale - sipariş no 1234"] {
            #expect(!takes("Yes, pay", name) && !takes("Evet, öde", name) && takes(Answer.aloud(.pay, "Press “\(name)” in Shop?"), name), "\(name)")
        }
        #expect(takes(Answer.aloud(.pay, "Press “Sipariş ver, iade edilemez” in Shop?"), "Sipariş ver, iade edilemez") && takes("Yes, refund it", "Sipariş 1234, iade talebi oluştur"))
        #expect(takes("Yes, delete it", "Confirm order deletion") && takes("Yes, delete it", "Confirm account deletion") && takes("Yes, sell it", "Liquidate") && takes("Evet, sonlandır", "Aboneliği sonlandır"))
        #expect(!takes("Yes, pay", "Sat, vazgeçilebilir") && takes("Yes, sat tekrar satın alınabilir", "Sat, tekrar satın alınabilir"))
    }

    /// Whatever the button is called, saying what the question asks to say is enough. It also names the right thing.
    /// Only what is `async` leaves the main thread to the other tests, and this one takes seconds.
    @Test nonisolated func whatTheHintSaysIsEnough() async {
        let names = """
            Send|Yes, delete|Yes, delete it|OK, delete it|No, delete it|No, cancel my order|Confirm|Confirm and pay|Approve|Approve payment|OK|Yes|No|Accept|Decline|Reject|Maybe|Follow|Unfollow|Connect|Reply|Don't Save|Don’t Allow|Do not allow|Never allow|Allow once
            Cancel|Cancel order|Cancel my subscription to the weekly letter|Stop|Stop sharing|Stop sharing this folder with everyone|Leave|Leave group|Leave this group and delete it for good|Leave without saving|Undo|Undo send|Delete & don't ask again|Delete all except this
            Remove app|Remove this app from all of my devices|Uninstall|Uninstall the app and delete its data|Install|Install now|Turn off protection|Turn on|Revoke access|Revoke all access to this account|Block user|Disable account|Close account|End subscription|End meeting for all
            Only allow once|Skip and pay|Later|Keep both|Keep my plan and pay now|Forget this device|Start trial, cancel anytime|Subscribe|Unsubscribe|Withdraw|Refund|Upgrade now|Renew|Book now|Place your order|Buy now|Pay $51.25|Empty Trash|Clear history|Reset all|Share|Post|Publish
            Google Chrome|➤|Delete account|Delete 3 invoices|Delete my account and everything that is in it|Permanently delete this repository|Sil|Evet, sil|Hesabı sil|Siparişi iptal et|Aboneliğimi iptal et|Paylaşımı durdur|İzin ver|İzin verme|Kaydetme|Vazgeç ve sil|Kabul et|Reddet|Satın al
            Şimdi öde|Gönder|Yayınla|Üyeyi kaldır|Sesli arama|Ödeme yap|Löschen|Konto löschen|Jetzt kaufen|Nicht sichern|Kündigen|Enviar|Supprimer|Turn off Bluetooth|Do it|Go ahead|Please delete|Run|Run anyway|Open|Close with comment|Merge pull request|I agree|Sign and send|Call|Answer|Wait|Not now|Never
            Sell|Sell all|Donate|Transfer ownership|Make public|Make private|Deactivate account|Delete my account and all of my data|Close issue|Create issue|Hesabımı sil ve tüm verilerimi kalıcı olarak kaldır|Hesabı dondur|İade et|Para çek|Add comment|Add funds|Start free trial
            Hesabımı kapat ve verilerimi sil|Aboneliğimi hemen bitir ve hesabımı sil|Abo jetzt zum Monatsende verbindlich kündigen|Confirm order cancellation|Confirm subscription cancellation|Sipariş iptalini onayla|Confirm booking, free cancellation|Submit sell order|Satışı onayla|Para çekmeyi onayla|Submit order|Send money|Install Update
            Reset all settings on this device|Restore defaults|Shut down|Move to Trash|Çöpe taşı|Delete post|Delete order|Refund order|Report spam|Schedule send|Join call|Trade|Swap|Squash & merge|Confirm sale|Request ride|Sign in with Apple|Enable macros|Update|Open pull request|Log out of all your other devices|Turn off the protection of this Mac
            """.split { $0 == "|" || $0.isNewline }.map { $0.trimmingCharacters(in: .whitespaces) }
        for name in names {
            for matter in Matter.allCases {
                for question in ["Press “\(name)” in Google Chrome, on “How to stop”?", "Press “\(name)” (\(name) button) in Mail (Please remove Bob)?", "Press Return in “Name” in Google Chrome, on “Buy”? It can press “\(name)”."] {
                    // With others talking, only the name counts, and that has nothing to do with the button.
                    for room in [matter.isGrave ? Answer.Room.quiet : .sound] + (name == "Send" ? [.unsure, .people] : []) {
                        let hint = Answer.hint(question, matter, in: room)
                        guard let said = hint.split(separator: "“").last?.split(separator: "”").first else { continue }
                        guard case .yes(let yes) = Answer.read(String(said), to: question, matter) else { Issue.record("\(said) → \(question) \(matter)"); continue }
                        #expect(Answer.missing(yes, to: question, matter, in: room) == nil, "\(said) → \(question) \(matter) \(room)")
                    }
                }
            }
        }
        for (name, matter, aloud) in [("Yes, delete", .erase, "yes, delete it"), ("Cancel order", .pay, "yes, cancel order"), ("Cancel my subscription to the weekly letter", .pay, "yes, cancel it"), ("Don't Save", .erase, "yes, don't save"), ("Uninstall", .install, "yes, uninstall"),
                                      ("Remove this app from all of my devices", .install, "yes, remove it"), ("Stop sharing this folder with everyone", .access, "yes, stop sharing"), ("End subscription", .pay, "yes, end subscription"), ("Revoke access", .access, "yes, revoke access"),
                                      ("Siparişi iptal et", .pay, "yes, siparişi iptal et"), ("Block user", .access, "yes, block user"), ("Confirm and pay", .pay, "yes, pay"),
                                      // What it says has to be about this button.
                                      ("Deactivate account", .access, "yes, deactivate account"), ("Make public", .access, "yes, make public"), ("Konto löschen", .access, "yes, konto löschen"), ("Delete my account and all of my data", .access, "yes, delete it"), ("Sell", .pay, "yes, sell"),
                                      ("Donate", .pay, "yes, donate"), ("Kündigen", .pay, "yes, kündigen"), ("Close issue", .submit, "yes, close issue"), ("Create issue", .submit, "yes, create issue"), ("Transfer ownership", .pay, "yes, transfer ownership"), ("Shut down", .erase, "yes, shut down"),
                                      ("Hesabımı sil ve tüm verilerimi kaldır", .access, "yes, delete it"), ("Reset all settings on this device", .erase, "yes, reset it"), ("Place your order", .pay, "yes, pay"), ("Move to Trash", .delete, "yes, delete it"), ("Squash & merge", .submit, "yes, squash and merge"),
                                      ("Log out of all your other devices", .unclear, "yes, log out"), ("Hesabımı kapat ve verilerimi sil", .erase, "yes, delete it"), ("Aboneliğimi hemen bitir ve hesabımı sil", .pay, "yes, end it"), ("Abo jetzt zum Monatsende verbindlich kündigen", .pay, "yes, end it"),
                                      ("Confirm order cancellation", .pay, "yes, cancel it"), ("Sipariş iptalini onayla", .pay, "yes, cancel it"), ("Confirm booking, free cancellation", .pay, "yes, pay"), ("Confirm booking with flexible cancellation", .pay, "yes, pay"), ("Fees may apply Pay $20", .pay, "yes, pay"), ("Siparişi tamamla 14 gün içinde iade edilebilir", .pay, "yes, pay"), ("İptal ücretini öde", .pay, "yes, pay"), ("Submit order", .pay, "yes, submit order"), ("Submit sell order", .pay, "yes, submit sell order"), ("Turn off the protection of this Mac", .access, "yes, turn off")] as [(String, Matter, String)] {
            #expect(Answer.aloud(matter, "Press “\(name)” in Shop?") == aloud, "\(name)")
        }
    }

    @Test nonisolated func answersAreReadAsPeopleSayThem() async {
        let question = "Press “Delete 3 invoices” in Google Chrome, on “Billing”?"
        func yes(_ text: String, _ matter: Matter = .erase) -> String? {
            guard case .yes(let yes) = Answer.read(text, to: matter == .erase ? question : "Press “OK” in Google Chrome?", matter) else { return nil }
            return (yes.agrees ? "yes " : "") + (yes.deed ? "deed " : "") + (yes.isNamed ? "name" : "")
        }
        for text in ["Yes", "yeah yeah", "Sure, go ahead.", "Yes please", "OK, do it", "Of course", "Approved", "Evet", "Tamam, yap", "Tabii ki", "Onaylıyorum", "devam et lütfen", "Yes, I want that"] { #expect(yes(text) == "yes ", "\(text)") }
        for text in ["Yes, delete it", "Yes, delete the 3 invoices", "Okay, erase them all please", "Yes, I want to delete these", "Evet, sil", "Tamam sil onları"] { #expect(yes(text) == "yes deed ", "\(text)") }
        #expect(yes("Delete it") == "deed " && yes("Volaire, yes") == "yes name" && yes("Yes, Volaire!") == "yes name" && yes("Evet Voler") == "yes name" && yes("Hey Volaire, delete it") == "deed name")
        for text in ["No", "Nope.", "No, no", "Don't", "No, don't delete it", "Don't do it", "Do not go ahead", "Hayır", "Hayır, silme", "Yapma", "Volaire, no", "No thanks", "Not now"] { #expect(Answer.read(text, to: question, .erase) == .no, "\(text)") }
        // Whatever says more, or both, is for the model.
        for text in ["Yes, but not the last one", "No, delete it", "Yes, don't", "Yes, delete it and close the tab", "Yes, only the first", "Delete the other one", "Yesterday", "Nobody", "it", "Volaire", "", "What does it do?", "No, the other one",
                     "Evet ama sonra", "Yes, except the last", "If I say yes"] { #expect(Answer.read(text, to: question, .erase) == nil, "\(text)") }
        for text in ["Fine", "Sounds good", "Yes, that's fine", "All right"] { #expect(yes(text, .send) == "yes ", "\(text)") }
        for (text, matter) in [("Yes, send the email", Matter.send), ("Yes, send the e-mail", .send), ("Evet, mesajı gönder", .send), ("Yes, delete the file", .erase), ("Evet, İzin ver", .access), ("Evet, onu al", .pay), ("Yes, order it", .pay)] { #expect(yes(text, matter) == "yes deed ", "\(text)") }
        #expect(Answer.read("İstemiyorum", to: question, .send) == .no)
        // Remarks about something else, in the words of the step.
        for text in ["Yes, it is empty", "Yeah, that is clear", "Yes, the book", "Evet, al", "Evet, at", "Yes, my order", "Okay, leave it", "Yes, delete it later", "Tamam, arama"] {
            for matter in [Matter.erase, .pay] { #expect(yes(text, matter)?.contains("deed") != true, "\(text)") }
        }
        // What the question says besides the step is no part of the answer: a message, the title of a page, several files.
        for (text, question, matter) in [("Yes, send it to Bob", "Send “Tell Bob I am late” in “iMessage” in Messages (Anna)?", .send), ("Yes, delete the budget", "Move “budget.pdf”, “photos.zip” to the Trash?", .delete),
                                         ("Yes, delete the budget", "Move “budget.pdf”, “a”, “b” and 3 more to the Trash?", .delete), ("Yes, delete it", "Press “Send” in Google Chrome, on “Delete a file”?", .send),
                                         ("Yes, delete it", "Send “Delete the file” in “iMessage” in Messages?", .send), ("Tamam, arama", "Press “Sesli arama” in WhatsApp?", .call), ("Yes, only this", "Press “Only this” in Notes?", .submit)] as [(String, String, Matter)] {
            #expect(Answer.read(text, to: question, matter) == nil, "\(text) \(question)")
        }
        for (text, question, matter) in [("Yes, send it to Anna", "Send “Tell Bob I am late” in “iMessage” in Messages (Anna)?", .send), ("Yes, delete the budget", "Move “budget.pdf” to the Trash?", .delete), ("Yes, empty the trash", "Press “Empty Trash” in Finder?", .erase),
                                         ("Yes, book it", "Press “Book now” in Google Chrome?", .pay), ("Evet, sesli arama", "Press “Sesli arama” in WhatsApp?", .call)] as [(String, String, Matter)] {
            #expect(Answer.read(text, to: question, matter) == .yes(.init(agrees: true, deed: true)), "\(text)")
        }
        // The words of the question do not turn into a yes, whatever a page calls its button.
        #expect(Answer.read("Press invoices in Google Chrome", to: question, .erase) == nil)
        for (name, matter, aloud) in [("Delete account", .access, "yes, delete account"), ("Buy now", .pay, "yes, pay"), ("Stop sharing", .access, "yes, stop sharing"), ("OK", .pay, "yes, pay"), ("Confirm", .pay, "yes, pay"),
                                      ("Hesabı sil", .access, "yes, hesabı sil"), ("Google Chrome", .access, "yes, allow it"), ("Delete my account and everything that is in it", .access, "yes, delete it")] as [(String, Matter, String)] {
            let question = "Press “\(name)” in Google Chrome, on “How to cancel”?"
            #expect(Answer.aloud(matter, question) == aloud)
            guard case .yes(let yes) = Answer.read(aloud, to: question, matter) else { Issue.record("\(name)"); continue }
            #expect(Answer.missing(yes, to: question, matter, in: .quiet) == nil, "\(name)")
        }
        #expect(Answer.read("Yes, delete it", to: "Press “Delete account” in Notes?", .access) == .yes(.init(agrees: true, deed: true)))
        for text in ["Yes, go ahead and send it", "Yes, it's okay to send it", "You can send it", "Evet, gönderebilirsin", "Um, yes, send it please", "Send it for me"] { #expect(yes(text, .send)?.contains("deed") == true, "\(text)") }
        for text in ["Um, yes", "Yes, it's fine", "Perfect", "That's perfect", "Correct", "Yes, correct", "That's correct", "Well, okay", "Yes, you can", "Evet yapabilirsin", "Let's do it", "Şey, evet", "Proceed", "Yes, continue", "Looks good to me", "Evet, devam"] { #expect(yes(text, .send) == "yes ", "\(text)") }
        for text in ["Yes, turn it off", "Yes, switch it on", "Evet, kapat", "Evet, açabilirsin"] { #expect(Answer.read(text, to: "Change “Wi-Fi” in the settings of System Settings? It stays that way after this task.", .setting) == .yes(.init(agrees: true, deed: true)), "\(text)") }
        // They want a change, or want to do it themselves.
        for text in ["Please correct that", "Correct it", "Correct the message", "Yes, correct that", "Send it to me", "Bana gönder", "I can do it", "Okay, I can pay for that", "Send me that", "I may send it", "Oh great", "Great"] {
            for matter in [Matter.send, .pay, .submit] { #expect(yes(text, matter) == nil, "\(text) \(matter)") }
        }
        for text in ["Absolutely not", "Of course not", "Hayır teşekkürler", "Do not delete it"] { #expect(Answer.read(text, to: question, .erase) == .no, "\(text)") }
        // What the recognisers have written for such answers.
        for (text, other, matter, isYes) in [("Yes, post-it.", "Yes, posted it", .publish, true), ("Yes", "Yes. Posted.", .publish, true), ("Yes, opened it.", "Yes, open it", .launch, true), ("Yes, run it.", "Yes, rang it", .run, true),
                                             ("Don't believe it.", "Don't delete it", .erase, false), ("Don't delete us.", "Don't delete it", .erase, false)] as [(String, String, Matter, Bool)] {
            let answer = Answer.read(Words(text, other: other), to: "Press “X”?", matter)
            #expect(isYes ? answer != nil && answer != .no : answer == .no, "\(text)")
        }
        // It takes a word that sounds alike. One that turns it around is no such word, however close it is.
        for (text, other) in [("Yes, the elite", "Yes, delete it"), ("Yes, relish it", "Yes, delete it"), ("Yes, leave it", "Yes, clear it"), ("Yes, cancel", "Yes, can sell"), ("Yes, not it", "Yes, now it"), ("Yes, the other one", "Yes, delete"), ("Yes but delete", "Yes, just delete"), ("Yes, unless it", "Yes, please, it")] { #expect(Answer.read(Words(text, other: other), to: "Press “X”?", .erase) == nil, "\(text)") }
        #expect(Answer.read(Words("Yes, but it", other: "Yes, buy it"), to: "Press “X”?", .pay) == nil && Answer.read(Words("Yes, by it", other: "Yes, buy it"), to: "Press “X”?", .pay) == .yes(.init(agrees: true, deed: true)))
        // The title of a page is not what it is about, and a button called “OK” is no reason to take an “okay” for more.
        #expect(Answer.read("Yes, cancel it", to: "Press “Grant access” in Google Chrome, on “Delete a file”?", .access) == nil)
        #expect(Answer.read("Yes, delete it", to: "Press “Grant access” in Google Chrome, on “Delete a file”?", .access) == nil)
        #expect(Answer.read("Yes, okay", to: "Press “OK” in Google Chrome?", .pay) == .yes(.init(agrees: true)))
        for (question, texts) in [
            // The opposite of what the button does.
            ("Press “Accept” in Calendar?", ["Decline", "Decline it", "Reddet", "Yes, decline it", "Yes, reject it", "No, decline it"]), ("Press “Decline” in Calendar?", ["Accept", "Yes, accept it", "Approve it", "Accept the invitation"]),
            ("Press “Stop sharing” in Google Chrome?", ["Yes, share it", "Share it", "Allow it", "Yes, sharing"]), ("Press “Turn off protection” in Shop?", ["Yes, turn it on", "Turn it on"]), ("Press “Uninstall” in Shop?", ["Yes, install it", "Install"]),
            ("Press “Unfollow” in Google Chrome?", ["Yes, follow them"]), ("Press “Follow” in Google Chrome?", ["Yes, unfollow them"]), ("Press “Kapat” in Shop?", ["Evet, aç"]), ("Press “Remove app” in Shop?", ["Yes, add it", "Yes, install it"]),
            ("Press “Don't Save” in TextEdit?", ["Save", "Save it", "Yes, save it", "Yes, don't", "No, don't save", "No, save it", "Yes, delete it"]), ("Press “Don’t Allow” in Shop?", ["Yes, allow it", "Allow", "Allow it"]),
            ("Press “Cancel order” in Shop?", ["Yes, order it", "Yes, pay", "Cancel it", "No, keep the order", "Okay, cancel it"]), ("Press “Leave group” in Messages?", ["Leave it", "Yes, leave it"]), ("Press “İzin verme” in Shop?", ["Evet, izin ver", "İzin ver"]),
            ("Press “Start trial, cancel anytime” in Shop?", ["Yes, cancel", "Yes, cancel it", "Cancel it"]),
            // Something else that is about money, access or a form as well.
            ("Press “Sell” in Shop?", ["Yes, buy it", "Yes, pay", "Yes, order it"]), ("Press “Refund” in Shop?", ["Yes, buy it", "Yes, pay"]), ("Press “Withdraw” in Shop?", ["Yes, buy it", "Yes, pay"]), ("Press “End subscription” in Shop?", ["Yes, buy it", "Yes, subscribe", "Yes, pay"]),
            ("Press “Confirm sale” in Shop?", ["Yes, buy it", "Yes, pay"]), ("Press “Buy” in Shop?", ["Yes, sell it", "Yes, sell", "Evet, sat"]), ("Press “Trade” in Shop?", ["Yes, buy it", "Yes, sell it"]), ("Press “Uninstall” in Shop?", ["Yes, update it", "Update it"]), ("Press “Update” in Shop?", ["Yes, uninstall it", "Yes, remove it"]),
            ("Press “Make private” in Shop?", ["Yes, share it", "Make it public", "Yes, publish it", "Yes, allow it"]), ("Press “Make public” in Shop?", ["Yes, make it private"]), ("Press “Submit” in Google Chrome?", ["Close it", "Yes, close it", "Kapat", "Evet, kapat", "Yes, open it", "Yes, delete it"]),
            ("Press “Merge pull request” in Google Chrome?", ["Close it", "Yes, close it", "Create it"]), ("Press “Create issue” in Google Chrome?", ["Close it", "Yes, close it", "Yes, delete it"]), ("Press “Close issue” in Google Chrome?", ["Create it", "Yes, submit it", "Yes, open it"]),
            ("Press “OK” in Google Chrome?", ["Close it", "Yes, close it"]), ("Press “➤” (Sell) in Shop?", ["Yes, buy it"]), ("Press “AAPL” (Sell) in Shop?", ["Yes, buy it", "Yes, pay"]), ("Press “Sell” (Buy button) in Shop?", ["Yes, buy it"]), ("Press “Confirm” (Sell button) in Shop?", ["Yes, buy it"]), ("Press “Delete account” in Shop?", ["Yes, allow it", "Let it in", "Yes, share it"]),
            ("Press “Submit sell order” in Shop?", ["Yes, buy it", "Yes, pay", "Yes, book it"]), ("Press “Satışı onayla” in Shop?", ["Yes, buy it", "Evet, satın al"]), ("Press “Para çekmeyi onayla” in Shop?", ["Yes, pay", "Evet, öde"]), ("Press “Send refund” in Shop?", ["Yes, buy it", "Yes, pay"]), ("Press “Confirm order cancellation” in Shop?", ["Yes, order it", "Yes, buy it", "Yes, pay", "Yes, keep it", "Yes, undo it"]),
            ("Press “Confirm booking, free cancellation” in Shop?", ["Yes, cancel it"]), ("Press “Confirm booking, no cancellation” in Shop?", ["Yes, cancel it"]), ("Press “Confirm booking with flexible cancellation” in Shop?", ["Yes, cancel it"]), ("Press “Book now, free cancellation” in Shop?", ["Yes, cancel it"]),
            ("Press “Rezerve et, ücretsiz iptal” in Shop?", ["Yes, cancel it", "Evet, iptal et", "Evet, iptal"]), ("Press “İptal ücretini öde” in Shop?", ["Yes, cancel it", "Evet, iptal et"]), ("Press “Siparişi tamamla 14 gün içinde iade edilebilir” in Shop?", ["Yes, refund it", "Evet, iade et"]),
            ("Press “Satış emrini gönder” in Shop?", ["Yes, pay", "Yes, buy it"]), ("Press “Para çekme talebini gönder” in Shop?", ["Yes, pay"]), ("Press “Send payment request” in Shop?", ["Yes, pay"]), ("Press “Submit return” in Shop?", ["Yes, pay", "Yes, buy it"]), ("Press “İadeyi onayla” in Shop?", ["Yes, pay", "Evet, öde"]), ("Press “Sipariş iptalini onayla” in Shop?", ["Yes, order it", "Yes, pay"]), ("Press “Hesabımı kapat ve verilerimi sil” in Shop?", ["Yes, open it", "Evet, aç"]),
            // What is deleted there is no word for deleting it.
            ("Press “Delete post” in Shop?", ["Yes, post it", "Post it", "Post that"]), ("Press “Delete order” in Shop?", ["Yes, order it", "Order them"]), ("Press “Refund order” in Shop?", ["Yes, order it"]), ("Press “Delete and leave” in Messages?", ["Yes, leave it", "Leave it"]),
            // What stands there as the title of a window, or behind the question, does not say what the step does.
            ("Press “Delete” in Mail (Please follow Bob)?", ["Yes, follow Bob", "Follow Bob"]), ("Press “➤” in Notes? The app did not say what it does.", ["Okay, what did it say"]), ("Press the unlabelled “send” in Slack? It can send “delete the draft”.", ["Yes, delete the draft"]),
            ("Send “Call me ”later” now” in “Message” in Messages (Anna)?", ["Yes, later", "Yes, call me"]),
        ] as [(String, [String])] {
            for text in texts { for matter in Matter.allCases { #expect(!isYes(text, question, matter), "\(text) → \(question) \(matter)") } }
        }
        for (question, texts) in [
            ("Press “Accept” in Calendar?", ["Accept", "Yes, accept it", "I accept"]), ("Press “Decline” in Calendar?", ["Decline", "Yes, decline it"]), ("Press “Reddet” in Takvim?", ["Reddet", "Evet, reddet"]), ("Press “Kabul et” in Takvim?", ["Kabul et", "Evet, kabul et"]),
            ("Press “Don't Save” in TextEdit?", ["Yes, don't save", "Don't save", "Don't save it", "Do not save it", "Yes, do not save"]), ("Press “Do not allow” in Shop?", ["Yes, don't allow it"]),
            ("Press “Cancel order” in Shop?", ["Yes, cancel it", "Cancel the order", "Yes, cancel my order", "Okay, cancel the order"]), ("Press “Cancel” in Shop?", ["Yes, cancel", "Yes, cancel it"]), ("Press “Leave group” in Messages?", ["Yes, leave the group"]),
            ("Press “Siparişi iptal et” in Shop?", ["Evet, iptal et", "Evet, siparişi iptal et", "Siparişi iptal et"]), ("Press “İzin verme” in Shop?", ["Evet, izin verme"]), ("Press “Yes, delete” in Shop?", ["Yes, delete it", "Yes, delete"]),
            ("Press “No, cancel my order” in Shop?", ["Yes, cancel it", "Yes, cancel my order"]), ("Press “➤” (Send message) in Slack?", ["Yes, send the message"]), ("Press Return in “Your name” in Google Chrome? It can press “Create issue”.", ["Yes, create the issue"]),
            ("Press “Sell” in Shop?", ["Yes, sell it", "Sell"]), ("Press “Buy now” in Shop?", ["Yes, pay", "Yes, buy it", "Yes, order it", "Evet, satın al", "Evet, öde"]), ("Press “Satın al” in Shop?", ["Evet, satın al", "Evet, al", "Evet, onu al", "Yes, pay", "Yes, buy it"]),
            ("Press “Submit” in Google Chrome?", ["Yes, submit it", "Send it", "Evet, gönder"]), ("Press “Close issue” in Google Chrome?", ["Close it", "Yes, close it", "Yes, close the issue"]), ("Press “Merge pull request” in Google Chrome?", ["Yes, merge it"]),
            ("Press “Deactivate account” in Google Chrome?", ["Yes, deactivate my account", "Yes, deactivate it"]), ("Press “Make public” in Google Chrome?", ["Yes, make it public"]), ("Press “Hesabı sil” in Google Chrome?", ["Evet, sil", "Evet, silebilirsin", "Yes, delete it", "Evet, hesabı sil"]),
            ("Press “Block user” in Google Chrome?", ["Yes, block him", "Yes, block them"]), ("Press “Delete post” in Google Chrome?", ["Yes, delete the post", "Yes, delete my post", "Yes, remove it", "Delete that post"]), ("Press “Squash & merge” in Google Chrome?", ["Yes, merge it", "Yes, squash and merge"]),
            ("Press “➤” (Sell) in Shop?", ["Yes, sell it"]), ("Press “Start free trial” in Shop?", ["Yes, start it", "Yes, start the free trial"]), ("Press “Add comment” in Google Chrome?", ["Yes, add it", "Yes, add the comment"]),
            ("Press “Confirm order cancellation” in Shop?", ["Yes, cancel it", "Yes, cancel the order", "Evet, iptal et"]), ("Press “Confirm cancellation” in Shop?", ["Yes, cancel it"]), ("Press “Sipariş iptalini onayla” in Shop?", ["Evet, iptal et", "Yes, cancel it"]),
            ("Press “Hesabımı kapat ve verilerimi sil” in Shop?", ["Yes, close it", "Yes, delete it", "Evet, kapat"]), ("Press “Install Update” in Shop?", ["Yes, update it", "Yes, install it"]), ("Press “Book now, free cancellation” in Shop?", ["Yes, book it", "Yes, pay"]),
            ("Press “İptal ücretini öde” in Shop?", ["Evet, öde", "Yes, pay"]), ("Press “Fees may apply Pay $20” in Shop?", ["Yes, pay", "Evet, öde"]), ("Press “This will delete your account” in Shop?", ["Yes, delete it", "Yes, delete my account"]),
            ("Press “Stop sharing” in Google Chrome?", ["Yes, stop sharing", "Stop sharing it"]), ("Press “Unfollow” in Google Chrome?", ["Yes, unfollow them"]),
        ] as [(String, [String])] {
            for text in texts { for matter in [Matter.submit, .pay, .access, .erase, .answer] { #expect(isYes(text, question, matter, deed: true), "\(text) → \(question) \(matter)") } }
        }
        // A word for the whole kind of step fits some buttons, but only when it is such a step.
        for (text, name, matter) in [("Yes, upload it", "Open", .upload), ("Yes, pay", "Submit order", .pay), ("Yes, order it", "Submit order", .pay), ("Yes, pay", "Send money", .pay), ("Yes, pay", "Siparişi tamamla 14 gün içinde iade edilebilir", .pay), ("Yes, press it", "Submit", .submit), ("Yes, submit it", "Merge pull request", .submit), ("Yes, post it", "Add comment", .publish), ("Yes, pay", "Start free trial", .pay), ("Yes, buy it", "Subscribe", .pay), ("Yes, allow it", "Enable macros", .access),
                                     ("Yes, start it", "Run", .run), ("Yes, call", "Start call", .call), ("Yes, delete it", "Move to Trash", .delete), ("Yes, trash it", "Move to Trash", .delete), ("Yes, install it", "Add to Chrome", .install), ("Evet, taşıyabilirsin", "Move to Trash", .delete)] as [(String, String, Matter)] {
            #expect(isYes(text, "Press “\(name)” in Shop?", matter, deed: true) && (name == "Move to Trash" || !isYes(text, "Press “\(name)” in Shop?", .setting, deed: true)), "\(text) → \(name)")
        }
        for (text, name) in [("Yes, press it", "Pay"), ("Yes, sell it", "Top up"), ("Yes, trade it", "Request ride"), ("Yes, move it", "Empty Trash"), ("Yes, reset it", "Erase disk")] { #expect(Matter.allCases.allSatisfy { !$0.isGrave || !isYes(text, "Press “\(name)” in Shop?", $0, deed: true) }, "\(text) → \(name)") }
        // To agree is not to say what to.
        #expect(Answer.read("Approve", to: "Press “Approve” in Shop?", .pay) == .yes(.init(agrees: true)))
        #expect(isYes("Accept the invitation", "Press “Accept” in Calendar?", .answer, deed: true) && !isYes("Yes, reply to Bob", "Press “Delete” in Mail (Please reply to Bob)?", .delete))
        for (question, text) in [("Press “Cancel order” in Shop?", "Don't cancel it"), ("Press “Cancel order” in Shop?", "Don't cancel my order"), ("Press “Don't Save” in TextEdit?", "Don't"), ("Press “Don't Save” in TextEdit?", "Don't do it"), ("Press “Accept” in Calendar?", "Don't accept it")] {
            #expect(Answer.read(text, to: question, .pay) == .no, "\(text) → \(question)")
        }
        for matter in Matter.allCases {
            guard case .yes(let yes) = Answer.read(Answer.aloud(matter), matter) else { Issue.record("\(matter)"); continue }
            #expect(yes.agrees && yes.deed && Answer.missing(yes, matter, in: .quiet) == nil && (matter.isGrave || Answer.missing(yes, matter, in: .sound) == nil), "\(matter)")
            #expect((Answer.missing(Answer.Yes(agrees: true), matter, in: .quiet) == nil) == !matter.isGrave)
        }
    }

    @Test func aYesThatCameTooEarlyDoesNotCountAndANoAlwaysDoes() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began, began: Date(timeIntervalSinceNow: -5))
        for words in ["Yes.", "Yes, send it!", "Go ahead", "Evet"] {
            live.hear(.paused(Words(words)))
            live.hear(.ended(Words(words)))
        }
        try await Task.sleep(for: .milliseconds(100))
        guard case .confirming = live.phase else { Issue.record("\(live.phase)"); return }
        #expect(!live.hint.isEmpty && world.steps.isEmpty)
        live.hear(.paused(Words("No.")))
        live.hear(.ended(Words("No.")))
        try await until { !live.running }
        #expect(world.steps.isEmpty)
        // The no has had its effect, so it is not said to the model as well.
        #expect(asked.words.allSatisfy { !$0.contains("No.") })
    }

    @Test func aSpokenYesDoesNotHoldUpWhatFollowsTheRealOne() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send\nwait 0.1\nscroll 50,50 down 100"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began)
        live.hear(.paused(Words("Yes.")))
        live.decide(true)
        live.hear(.ended(Words("Yes.")))
        try await until { !live.running }
        #expect(world.steps.count == 2)
        #expect(asked.words.allSatisfy { !$0.contains("Yes") })
    }

    @Test func aYesThatIsSaidWithTheClickChangesNothing() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["click 10,10 Send\nwait 0.1\nscroll 50,50 down 100"], world: world)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        live.hear(.began)
        live.decide(true)
        live.hear(.paused(Words("Yes.")))
        live.hear(.ended(Words("Yes.")))
        try await until { !live.running }
        #expect(world.steps.count == 2 && live.request == "send it")
        #expect(asked.words.allSatisfy { !$0.contains("Yes") })
    }

    @Test func whatFollowsANoIsHeardOut() async throws {
        for (next, stops) in [("No. The second one below it.", false), ("No. 20", false), ("No. Cancel that.", true)] {
            let world = StillWorld()
            world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
            let (live, asked) = try await session(["click 10,10 Send", "wait 0.1\nscroll 50,50 down 100"], world: world)
            live.submit("send it")
            try await until { if case .confirming = live.phase { true } else { false } }
            live.hear(.began)
            live.hear(.paused(Words("No.")))
            // Whoever goes on speaking holds the next step.
            live.hear(.words(next))
            try await Task.sleep(for: .milliseconds(400))
            #expect(world.steps.isEmpty, "\(next)")
            live.hear(.paused(Words(next)))
            live.hear(.ended(Words(next)))
            try await until { !live.running }
            #expect((live.phase == .stopped) == stops, "\(next)")
            #expect(asked.words.contains { $0.contains(next) } == !stops, "\(next)")
        }
    }

    @Test(arguments: [false, true]) func wordsThatWereNothingLeaveTheQuestionThere(theModelWasAsked: Bool) async throws {
        let (live, asked) = try await session(["ask Which of the two?"] + (theModelWasAsked ? ["wait 5"] : []))
        live.submit("open the report")
        try await until { live.phase == .asking }
        live.hear(.began)
        live.hear(.words("and then he said"))
        #expect(live.running && live.message.isEmpty)
        if theModelWasAsked { try await until { asked.words.count == 2 } }
        live.hear(.nothing)
        #expect(live.phase == .asking && live.message == "Which of the two?" && live.request == "open the report" && live.time != nil)
        live.hear(.began)
        live.hear(.paused(Words("The first one.")))
        live.hear(.ended(Words("The first one.")))
        try await until { live.phase == .finished }
        #expect(asked.words.contains { $0.contains("The first one.") })
    }

    @Test func aWholeRequestSurvivesTheWordsAfterItThatWereNothing() async throws {
        let (live, asked) = try await session(["done checked"])
        // Such as a sign-in that is still being picked up.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(100)) }
        live.hear(.began)
        live.hear(.paused(Words("Open Notes.")))
        live.hear(.ended(Words("Open Notes.")))
        for words in ["and then he said", "that it was fine"] {
            live.hear(.began)
            live.hear(.paused(Words(words)))
            live.hear(.nothing)
        }
        #expect(live.running && live.request == "Open Notes.")
        try await until { !live.running }
        #expect(live.phase == .finished && live.message == "checked")
        #expect(asked.words.contains { $0.contains("Open Notes.") } && asked.words.allSatisfy { !$0.contains("said") && !$0.contains("fine") })
    }

    @Test func aQuestionComesBackWhenTheWordsWereNothing() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, _) = try await session(["click 10,10 Send", "done checked"], world: world)
        var open: [Bool] = []
        live.confirming = { open.append($0) }
        live.submit("send it")
        var isAsking: Bool { if case .confirming = live.phase { true } else { false } }
        try await until { isAsking }
        let question = live.phase
        live.stepAside = { try? await Task.sleep(for: .milliseconds(150)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        #expect(!isAsking)
        live.hear(.nothing)
        try await until { isAsking }
        #expect(live.phase == question && live.request == "send it" && open == [true, false, true])
        #expect(world.steps.isEmpty)
        live.decide(true)
        try await until { !live.running }
        #expect(world.steps.count == 1 && live.phase == .finished)
    }

    @Test func aQuestionThatComesWhileSuchWordsAreOnTheirWayIsAsked() async throws {
        let world = StillWorld()
        world.point(at: Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let (live, asked) = try await session(["wait 0.3\nclick 10,10 Send", "done checked"], world: world)
        live.submit("send it")
        try await until { asked.words.count == 1 }
        live.stepAside = { try? await Task.sleep(for: .milliseconds(900)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        live.hear(.nothing)
        try await until { if case .confirming = live.phase { true } else { false } }
        #expect(world.steps.isEmpty && live.running)
        live.decide(false)
        live.stop()
    }

    @Test func aCorrectionThatWasTakenBackNeverArrives() async throws {
        let (live, asked) = try await session(["wait 2", "wait 2", "done checked"])
        live.submit("go")
        try await until { asked.words.count == 1 }
        // The words are still on their way when they turn out to be nothing.
        live.stepAside = { try? await Task.sleep(for: .milliseconds(150)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        live.hear(.nothing)
        try await until { !live.running }
        #expect(live.phase == .finished && live.request == "go")
        #expect(asked.words.allSatisfy { !$0.contains("told") })
    }

    @Test func wordsThatWereNothingAtTheVeryEndLeaveTheAnswer() async throws {
        let (live, asked) = try await session(["done It is 42.", "wait 5"])
        live.submit("go")
        try await until { asked.words.count == 1 }
        live.stepAside = { try? await Task.sleep(for: .milliseconds(500)) }
        live.hear(.began)
        live.hear(.paused(Words("so I told her")))
        try await until { asked.words.count == 2 }
        #expect(live.running)
        live.hear(.nothing)
        try await until { !live.running }
        #expect(live.phase == .finished && live.message == "It is 42.", "\(live.phase) \(live.message)")
    }

    @Test func aTypedRequestMakesRoomForTheNextStop() async throws {
        let (live, _) = try await session(["wait 5", "wait 5"])
        live.submit("go")
        live.hear(.paused(Words("Stop")))
        #expect(live.phase == .stopped)
        // Music hides the end of that and the beginning of the next one.
        live.submit("go on")
        live.hear(.paused(Words("Stop")))
        #expect(live.phase == .stopped)
    }

    @Test func aStopAfterAPauseCountsAtTheEndOnly() async throws {
        let world = StillWorld(), (live, _) = try await session(["wait 5"], world: world)
        live.hear(.began)
        live.hear(.paused(Words("Open Notes.")))
        live.hear(.paused(Words("Open Notes. Stop.")))
        // “Stop before the second page” can still follow.
        #expect(live.running)
        live.hear(.ended(Words("Open Notes. Stop.")))
        #expect(live.phase == .stopped)
        // Nothing runs any more, so there is nothing to ask for either.
        live.hear(.began)
        live.hear(.paused(Words("Stop")))
        live.hear(.ended(Words("Stop")))
        #expect(!live.running && live.phase == .stopped)
        #expect(LiveSession.isStop(Words("Stock", other: "Stop."), after: []))
        #expect(!LiveSession.isStop(Words("Find a bus. Stop before choosing a seat."), after: [3]))
        #expect(LiveSession.isStop(Words("la la la stop"), after: [2, 3]) && !LiveSession.isStop(Words("la la la stop"), after: [2]))
    }

    @Test func thanksThatComeWordByWordStartNothing() async throws {
        let (live, asked) = try await session([])
        for event in [Heard.began, .words("Thank"), .words("Thank you"), .words("Thank you very"), .words("Thank you very much"), .paused(Words("Thank you very much.")), .ended(Words("Thank you very much."))] {
            live.hear(event)
            #expect(!live.running)
        }
        #expect(asked.words.isEmpty)
    }

    @Test func thanksAreNoRequest() async throws {
        let (live, asked) = try await session([])
        for event in [Heard.began, .words("Thank you very much"), .paused(Words("Thank you very much.")), .ended(Words("Thank you very much."))] { live.hear(event) }
        #expect(!live.running && asked.words.isEmpty)
    }

    @Test func wordsThatWereNothingLeaveNothingBehind() async throws {
        let (live, _) = try await session(["wait 1"])
        live.hear(.began)
        live.hear(.words("so I told"))
        #expect(live.running)
        live.hear(.nothing)
        #expect(live.phase == .idle && live.request.isEmpty)
    }

    @Test func typingTakesTheWordsBack() async throws {
        let (live, _) = try await session(["wait 1"])
        var changes: [Bool] = []
        live.changed = { changes.append($0) }
        live.hear(.words("so I told her"))
        #expect(live.running)
        live.unhear()
        #expect(live.phase == .idle && live.request.isEmpty && changes == [true, false])
        live.submit("something else")
        try await until { !live.running }
        #expect(live.phase == .finished)
    }

    @Test func wordsAfterTheEndAreANewRequest() async throws {
        let (live, asked) = try await session(["done one", "done two"])
        for words in ["First one", "Second one"] {
            live.hear(.began)
            live.hear(.paused(Words(words)))
            live.hear(.ended(Words(words)))
            try await until { !live.running }
            #expect(live.request == words)
        }
        #expect(asked.words == ["Spoken: “First one”", "Spoken: “Second one”"])
        #expect(live.message == "two")
    }

    @Test func wordsWithOneMeaningAreKnownHoweverTheyAreWritten() {
        for text in ["stop", "Stop.", " Stop, stop! ", "Never mind.", "Dur!", "İptal", "Vazgeç.", "cancel that", "wait, stop", "No no no stop!", "okay stop it please", "Volaire, stop.", "Stop, Volaire.", "Hey Volaire, stop", "stop stop stop", "Stop everything.", "hayır dur", "Tamam, dur artık"] { #expect(LiveSession.isStop(text), "\(text)") }
        for text in ["Stop before choosing a seat", "Don't stop", "durum", "", "cancel my order", "wait", "no", "hold on", "stop there and click it", "stop the music", "bekle", "hayır", "okay please"] { #expect(!LiveSession.isStop(text), "\(text)") }
        for text in ["No.", "Don’t", "No, don't.", "Hayır"] { #expect(Answer.read(text) == .no, "\(text)") }
        for text in ["No, the other one", "yes", "nobody"] { #expect(Answer.read(text) != .no, "\(text)") }
    }

    // MARK: The microphone

    private func voice(_ other: Bool = false, _ ear: @escaping @MainActor () throws -> any Ear) -> Voice {
        return Voice(defaults: Slate(), othersSound: { OtherSound(playing: other ? ["com.spotify.client"] : []) }, reader: { nil }, ear: ear)
    }

    @Test func theUsersLanguagesAreHeardWithoutASetting() {
        let voice = voice { throw VoiceIssue.microphone }
        func one(_ name: String, _ ready: Bool = true) -> Voice.Language { .init(locale: Locale(identifier: name), ready: ready, used: false) }
        func used() -> [String] { voice.languages.filter(\.used).map(\.locale.identifier) }
        voice.arrange([one("tr_TR"), one("en_US")])
        #expect(used() == ["tr_TR", "en_US"] && voice.language?.identifier == "tr_TR")
        // One that the Mac has yet to load is offered, but not listened for.
        voice.arrange([one("tr_TR", false), one("en_US")])
        #expect(used() == ["en_US"] && voice.language?.identifier == "en_US" && voice.languages.count == 2)
        // More than three cost too much.
        voice.arrange([one("tr_TR"), one("en_US"), one("de_DE"), one("fr_FR")])
        #expect(used() == ["tr_TR", "en_US", "de_DE"])
        // What the user left out stays out.
        voice.choose(Locale(identifier: "en_US"))
        #expect(used() == ["tr_TR", "de_DE"])
        voice.arrange([one("tr_TR"), one("en_US"), one("de_DE")])
        #expect(used() == ["tr_TR", "de_DE"])
        // One always stays, and if the chosen ones are gone, another takes their place.
        voice.choose(Locale(identifier: "de_DE"))
        voice.choose(Locale(identifier: "tr_TR"))
        #expect(used() == ["tr_TR"])
        voice.arrange([one("tr_TR", false), one("en_US")])
        #expect(used() == ["en_US"])
    }

    @Test func theMicrophoneOpensOnlyOnceTheUserWantsVoice() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice { try FileEar([], silence: 60, opened: { opened.withLock { $0 += 1 } }) }
        voice.summon()
        #expect(voice.state == .off)
        voice.toggle()
        #expect(voice.state == .opening && voice.wanted)
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 1)
        voice.summon()
        #expect(voice.state == .on)
        voice.close()
        #expect(voice.state == .off && voice.wanted)
        voice.summon()
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 2)
        voice.toggle()
        #expect(voice.state == .off && !voice.wanted)
        voice.summon()
        #expect(voice.state == .off)
    }

    /// The wrong microphone would be for nothing again and again. But nobody is told twice, and listening goes on.
    @Test func aMicrophoneWithoutWordsIsMentionedOnce() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let voice = voice { try FileEar([], silence: 60) }
        voice.patience = 0.3
        voice.toggle()
        try await until { voice.doubt != nil }
        #expect(voice.state == .on)
        voice.close()
        // There is time to read it.
        #expect(voice.doubt != nil)
        voice.summon()
        try await until { voice.state == .on }
        try await Task.sleep(for: .milliseconds(800))
        #expect(voice.doubt == nil && voice.state == .on)
        voice.close()
    }

    /// Someone who has spoken into it before is only thinking.
    @Test func aMicrophoneThatBroughtWordsIsNotDoubted() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let defaults = Slate()
        func opened() async throws -> Voice {
            let voice = Voice(defaults: defaults, othersSound: { OtherSound() }, reader: { nil }) { try FileEar([], silence: 60) }
            voice.patience = 0.3
            if voice.wanted { voice.summon() } else { voice.toggle() }
            try await until { voice.state == .on }
            return voice
        }
        let first = try await opened()
        try await until { first.doubt != nil }
        first.hear(.began)
        #expect(first.doubt != nil)
        first.hear(.words("Open Notes"))
        #expect(first.doubt == nil)
        first.close()
        let second = try await opened()
        try await Task.sleep(for: .milliseconds(800))
        #expect(second.doubt == nil && second.state == .on)
        second.close()
    }

    @Test func aMicrophoneThatFailsSaysSo() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let voice = voice { throw VoiceIssue.denied }
        voice.toggle()
        try await until { voice.state == .failed(.denied) }
        #expect(!voice.isOpen)
    }

    @Test func otherSoundIsNotTakenForTheUserUnlessTheyAskedForIt() async {
        for (other, addressed, expected) in [(true, true, true), (true, false, false), (false, false, true)] {
            let voice = voice(other) { throw VoiceIssue.microphone }
            var heard: [Heard] = []
            voice.heard = { heard.append($0) }
            if addressed { voice.addressed = .distantFuture }
            for event in [Heard.began, .words("play it louder"), .paused(Words("Play it louder")), .ended(Words("Play it louder"))] { voice.hear(event) }
            #expect(heard.contains(.ended(Words("Play it louder"))) == expected, "\(other) \(addressed)")
            #expect(voice.words.isEmpty)
            // The shortcut covers one request, and a clear stop always gets through.
            heard = []
            for event in [Heard.began, .words("Stop"), .paused(Words("Stop")), .ended(Words("Stop"))] { voice.hear(event) }
            #expect(heard.contains(.paused(Words("Stop"))))
            if other { #expect(!heard.contains(.began)) }
        }
    }

    @Test func aVideoThatTalksOnNeverBecomesARequest() {
        let voice = voice(true) { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        for line in ["Turn it off", "And delete the rest", "Thank you"] {
            for event in [Heard.began, .words(line), .paused(Words(line)), .ended(Words(line))] { voice.hear(event) }
        }
        #expect(heard.isEmpty && voice.words.isEmpty)
        // Someone says stop while it talks.
        voice.hear(.began)
        voice.hear(.paused(Words("and that is why")))
        voice.hear(.paused(Words("and that is why stop")))
        #expect(heard == [.paused(Words("Stop"))])
    }

    @Test func theShortcutCoversOnlyTheNextFewSeconds() {
        let voice = voice(true) { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.addressed = Date() - 1
        voice.hear(.began)
        #expect(heard.isEmpty && voice.ignores)
    }

    @Test func theShortcutDoesNotBringAlongWhatWasSaidBefore() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let voice = voice(true) { try FileEar([], silence: 60, opened: { opened.withLock { $0 += 1 } }) }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.toggle()
        try await until { voice.state == .on }
        voice.addressed = .distantPast
        heard = []
        // A call goes on in the background, and the user wants to say something into it.
        for event in [Heard.began, .words("and I told her"), .paused(Words("and I told her"))] { voice.hear(event) }
        #expect(heard.isEmpty && voice.ignores)
        voice.summon()
        #expect(voice.state == .opening && !voice.ignores)
        try await until { voice.state == .on }
        #expect(opened.withLock { $0 } == 2)
        voice.hear(.began)
        voice.hear(.words("Make it yellow"))
        #expect(heard == [.ready, .began, .words("Make it yellow")])
        // Without words to keep out, the microphone just stays on.
        voice.summon()
        #expect(voice.state == .on)
        voice.close()
    }

    @Test func theStopKeyAlsoStopsWhatIsBeingSaid() async throws {
        let plan = FictionalPlan()
        plan.catalog = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]
        let studio = Studio(connection: plan), voice = voice { throw VoiceIssue.microphone }, asked = Asked([])
        let desktop = Desktop(studio: studio, voice: voice, mind: asked.mind)
        studio.signIn()
        try await until { studio.signedIn }
        voice.hear(.began)
        voice.hear(.words("Delete the"))
        desktop.stop()
        for event in [Heard.words("Delete the old ones"), .paused(Words("Delete the old ones")), .ended(Words("Delete the old ones"))] { voice.hear(event) }
        #expect(!desktop.live.running && desktop.live.phase == .idle && desktop.goal.isEmpty)
    }

    @Test func theMicrophoneGoesOffWhenTheSignInCannotBePickedUp() async throws {
        guard #available(macOS 26, *), await Scribe.isReady(Locale(identifier: "en-US")) else { return }
        let plan = SavedPlan()
        plan.resumeWith = { try await Task.sleep(for: .milliseconds(600)); return nil }
        let voice = voice { try FileEar([], silence: 60) }
        let desktop = Desktop(studio: Studio(connection: plan), voice: voice)
        desktop.studio.resume()
        desktop.toggleVoice()
        #expect(voice.isOpen && desktop.usesLive)
        try await until { !desktop.studio.resuming }
        #expect(!desktop.usesLive && voice.state == .off)
        // The same when the user signs in again instead of waiting for it.
        plan.resumeWith = { throw PlanError.network }
        plan.connectWith = { try await Task.sleep(for: .seconds(30)); return [] }
        plan.saved = true
        desktop.studio.resume()
        try await until { desktop.studio.signInIssue != nil }
        desktop.toggleVoice()
        #expect(voice.isOpen && desktop.studio.resuming)
        desktop.studio.signIn()
        #expect(!desktop.usesLive && voice.state == .off)
        desktop.studio.stop()
    }

    @Test func closingTheMicrophoneGivesBackWhatWasSaid() {
        let voice = voice { throw VoiceIssue.microphone }
        var heard: [Heard] = [], left: [String] = []
        voice.heard = { heard.append($0) }
        voice.left = { left.append($0) }
        voice.hear(.began)
        voice.close()
        #expect(heard == [.began, .nothing] && left.isEmpty)
        for event in [Heard.began, .words("Move everything in Downloads"), .paused(Words("Move everything in Downloads."))] { voice.hear(event) }
        voice.close()
        // Someone who switches it off in the middle of a sentence may have thought better of it.
        #expect(heard.last == .nothing && left == ["Move everything in Downloads."])
        for event in [Heard.began, .words("Open")] { voice.hear(event) }
        voice.close()
        #expect(heard.last == .nothing && left.last == "Open")
        heard = []
        // The user started to type instead.
        for event in [Heard.began, .words("Open Notes")] { voice.hear(event) }
        voice.drop()
        voice.close()
        #expect(heard == [.began, .words("Open Notes")] && left.count == 2)
    }

    @Test func droppedWordsStayDroppedUntilSomeoneSpeaksAgain() {
        let voice = voice { throw VoiceIssue.microphone }
        var heard: [Heard] = []
        voice.heard = { heard.append($0) }
        voice.hear(.began)
        voice.hear(.paused(Words("Open Notes")))
        voice.drop()
        voice.hear(.words("Open Notes and write"))
        #expect(voice.ignores && !voice.hearsCall)
        voice.hear(.ended(Words("Open Notes and write")))
        #expect(heard == [.began, .paused(Words("Open Notes"))])
        voice.hear(.began)
        voice.hear(.ended(Words("Again")))
        #expect(heard.last == .ended(Words("Again")))
    }
}
