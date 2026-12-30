import CoreGraphics
import Foundation
import Testing
@testable import VolaireLive

/// “It's asking permissions for the most basic stuff.” What Volaire asked about on 30 December 2026 on a page to study with, and what it must still ask about.
struct BasicStepsTests {
    private static func field(_ name: String, on page: String = "SOFT2101 final wall", at address: String = "claude.ai/artifact", text: String = "") -> Target {
        var target = Target(pid: 100, app: "Google Chrome", bundle: "com.google.Chrome", window: page + " - Google Chrome", role: "AXTextField", names: [name], text: text)
        target.page = address
        return target
    }
    private static func button(_ name: String) -> Target { var target = field(name); target.role = "AXButton"; return target }
    private func pressed(_ after: [String], _ before: [String] = [], isWhole: Bool = true, on target: Target = field("Text on the board")) -> String? {
        Consequence.pressed(after.map { [$0] }, before.map { [$0] }, isWhole: isWhole, on: target)
    }
    private func pilot(_ mind: FakeMind, _ world: FakeWorld, _ log: Log) -> Pilot { Pilot(model: "test", world: world, mind: mind.mind, report: log.add) }
    private func isSerious(_ name: String) -> Bool { Wording.isSerious(name, Self.button(name)) }

    // MARK: Which button Return presses

    @Test func aQuizIsNotAForm() {
        let answers = ["The system shall send a confirmation e-mail after each order.", "Users can delete their own posts, and moderators can delete all of them."]
        #expect(pressed(["Check"] + answers) == "")
        #expect(pressed(answers + ["Next question"]) == "")
        #expect(pressed(["Show answer", "Submit exam"]) == "")
        #expect(pressed(["", "Bold", "Hint", "Next", "Send feedback"]) == "")
        #expect(pressed(["Cevabı göster", "Gönder"]) == "")
        #expect(pressed([], []) == "")
        #expect(pressed(["Hint", "Clear", "Zoom in"], ["Menu"]) == "")
    }

    /// What somebody studies for can be about paying, too.
    @Test func answersAboutPayingAreAnswers() {
        for name in ["The system shall let the customer pay by card", "Users can pay with a credit card", "The customer can cancel the order", "Müşteri siparişi iptal edebilir"] {
            #expect(pressed([name, name, "Check"]) == "" && pressed(["Check", name]) == "", "\(name)")
        }
    }

    /// The note belongs to the button.
    @Test func aNoteBesideThePriceIsNoAnswer() {
        for name in ["Siparişi tamamla 14 gün içinde iade edilebilir", "Siparişi tamamla Kapıda ödenebilir", "Hesabı kapat, geri alınabilir", "Fees may apply Pay $20", "Fees may apply, pay $20", "Total may change, place order", "Total may change Place order", "Prices may vary, complete purchase", "Fees may apply, confirm order", "Total may change, submit your order", "Fees may apply Send money", "Satış emri ver"] {
            for (page, address) in [("Checkout", "shop.example/checkout"), ("Your shop", "shop.example")] {
                #expect(Wording.isSerious(name, { var target = Self.field(name, on: page, at: address); target.role = "AXButton"; return target }()), "\(name) \(address)")
            }
        }
        // The same sentence is an answer in a quiz, and may be a button where people pay.
        for (address, asks) in [("shop.example/checkout", true), ("quiz.example", false)] {
            var target = Self.field("The total can change before you pay", on: "Page", at: address)
            target.role = "AXButton"
            #expect(Wording.isSerious(target.names[0], target) == asks, "\(address)")
        }
        for name in ["A customer can register, buy products, and leave reviews", "The observer can register, subscribe to events, and be notified", "Customers can pay with Apple Pay", "The actor can place an order, cancel it, or change it", "Users can search, buy and sell", "The customer can compare, order, and return goods", "A guest can browse, but only members can order", "Müşteri siparişi iptal edebilir"] { #expect(!isSerious(name), "\(name)") }
    }

    /// Whatever the note says and however it is joined, the button is asked about, also where people pay.
    @Test(arguments: ["Your card will be charged $9.99", "Fees may apply", "Tickets cannot be refunded or exchanged", "Your subscription will end on 3 May", "All your data will be lost", "Card must be valid for 30 days", "14 gün içinde iade edilebilir", "Kartınızdan ücret alınabilir"])
    func aNoteHidesNoButton(note: String) {
        for (button, join) in [("Start free trial", " - "), ("Complete booking", ". "), ("Complete order", ": "), ("Cancel subscription", ". "), ("Close account", " - "), ("Add funds", " – "), ("Pay now", "\n"), ("Siparişi tamamla", " - "), ("Hesabı kapat", ". "), ("Aboneliği iptal et", ": ")] {
            let name = note + join + button
            for (page, address) in [("Checkout", "shop.example/checkout"), ("Your shop", "shop.example")] {
                var target = Self.field(name, on: page, at: address)
                target.role = "AXButton"
                #expect(Wording.isSerious(name, target), "\(name) \(address)")
            }
        }
    }

    @Test func endingAMembershipIsAskedAbout() {
        for name in ["Hesabımı kapat", "Kartı iptal et", "Kartımı iptal et", "End membership"] { #expect(isSerious(name), "\(name)") }
    }

    /// “Order” is a word of many subjects, and a list can end with buying.
    @Test func sentencesAboutOrderAreAnswers() {
        for name in ["Elements must be sorted, order matters", "Messages may be lost, order is not guaranteed", "The class Customer can Place Order", "A Member can Cancel Booking", "The user can search, compare, buy", "Users should be able to Pay Online", "Interest must be paid, pay attention to the rate",
                     "The system must check the stock, purchase orders are created later", "A node can subscribe to a topic, publish to a topic, or do both", "Rows can be sorted with ORDER BY", "Sıra değişebilir, sipariş aynı kalır"] { #expect(!isSerious(name), "\(name)") }
    }

    @Test func aFormThatSendsIsStillAskedAbout() {
        #expect(pressed(["Attach a file", "Send"]) == "Send")
        #expect(pressed(["Show password", "", "Bold", "Italic", "Clear selection", "Submit"]) == "Submit")
        #expect(pressed(["Save draft", "Schedule…", "Publish"]) == "Publish")
        #expect(pressed(["Taslağı kaydet", "Yayınla"]) == "Yayınla")
        #expect(pressed(["Cancel", "Delete account"]) == "Delete account")
        #expect(pressed(["Back"], ["Publish"]) == "Publish", "It can stand above the field, too")
        #expect(Consequence.pressed([["", "Attach"], ["➤", "Send message"]], [], isWhole: true, on: Self.field("Your name")) == "Send message")
        // Far below, but nothing in between ends a form.
        #expect(pressed((1...42).map(String.init) + ["Send request"]) == "Send request" && pressed(Array(repeating: "Colour", count: 45) + ["Buy now"]) == "Buy now")
        // A large app has more buttons than anybody reads. When dozens of them end nothing, the field belongs to no form.
        #expect(pressed(Array(repeating: "Option", count: 150)) == "" && pressed(Array(repeating: "Option", count: 60), isWhole: false) == "" && pressed(Array(repeating: "Option", count: 59), isWhole: false) == nil)
    }

    /// “Add” can end a small form, or stand inside a larger one.
    @Test func aButtonThatOnlyHelpsDoesNotHideTheOneThatSends() {
        for (names, button) in [(["Preview"] + Array(repeating: "Bold", count: 10) + ["Create issue"], "Create issue"), (["Attach", "Add", "Submit application"], "Submit application"), (["Add", "Copy link", "Send invites"], "Send invites"),
                                (["Log in", "Post comment"], "Post comment"), (["Ekle", "Gönder"], "Gönder"), (["Generate", "Publish"], "Publish"), (["Hinzufügen", "Absenden"], "Absenden")] {
            #expect(pressed(names) == button, "\(names)")
        }
        // Each of them counts anew, and a draft is there to be sent, however far away that is.
        #expect(pressed(["Add", "Remove", "Add", "Remove", "Add", "Remove", "Add", "Remove", "Add", "Submit application"]) == "Submit application" && pressed(["Save draft", "Preview", "Settings", "Help", "Fonts", "Send campaign"]) == "Send campaign")
        #expect(pressed(["Save", "Attach", "Publish"]) == "Publish" && pressed(["Add photo", "Add emoji", "Colour", "Size", "Send"]) == "Send")
        // A list of things to do, a page to sign in, and a letter to subscribe to.
        for names in [["Save", "Delete"], ["Save changes", "Cancel", "Delete account"], ["Add task", "Delete", "Edit"], ["Add a todo", "Delete"], ["Görev ekle", "Sil"], ["Yeni not ekle", "Sil"], ["Neue Aufgabe hinzufügen", "Löschen"], ["Check", "Hint", "Subscribe"], ["Save draft", "Delete"],
                      ["Add", "Delete", "Edit"], ["Add", "Bold", "Italic", "Link", "Send feedback"], ["Log in", "Forgot password", "Continue with Google"], ["Ekle", "Sil"]] { #expect(pressed(names) == "", "\(names)") }
        // Time ran out before the next ones were read.
        #expect(pressed(["Add", "Copy link"], isWhole: false) == nil && pressed(["Save draft"], isWhole: false) == nil && pressed(["Add", "Bold", "Italic", "Link"], isWhole: false) == "")
    }

    /// What somebody made there and shares is no chat.
    @Test func aQuizOnTheSiteOfAChatIsNoChat() {
        for (address, page) in [("claude.ai/artifact", "SOFT2101 final wall"), ("claude.ai/public", "SOFT2101 final wall"), ("claude.ai/artifact", "SOFT2101 final wall | Claude")] {
            var target = Self.field("Text on the board", on: page, at: address, text: "OPEN")
            target.submits = ""
            #expect(Consequence.judge(.press(Chord("return")), on: target, typed: "OPEN") == .go, "\(address) \(page)")
        }
        var chat = Self.field("Write your prompt", at: "claude.ai/new", text: "OPEN")
        chat.submits = ""
        #expect(Consequence.judge(.press(Chord("return")), on: chat, typed: "OPEN").question?.hasPrefix("Send “OPEN”") == true)
    }

    @Test func payingIsNeverAGuess() {
        #expect(pressed(["Apply", "Add", "Place your order"]) == "Place your order")
        #expect(pressed(["Continue", "Pay now"]) == "Pay now")
        // A shop has more to buy further down, and that is no part of a search.
        #expect(pressed(["Search"] + Array(repeating: "Colour", count: 60) + ["Buy now"]) == "")
        let shop = Self.field("Card holder", on: "Checkout", at: "shop.example/checkout")
        #expect(Consequence.reach(shop) == (150, 150) && Consequence.reach(Self.field("Text on the board")) == (150, 5))
        // There, any button of the page counts, and one that cannot be found is asked about.
        #expect(pressed(["Continue", "Search", "Help"], ["Menu", "Confirm"], on: shop) == "Confirm")
        #expect(pressed(["Continue"], isWhole: false, on: shop) == nil && pressed(Array(repeating: "Colour", count: 150), on: shop) == nil)
        #expect(pressed(["Continue"], on: shop) == "")
    }

    @Test func aPageThatWasNotReadToItsEndIsAskedAbout() {
        #expect(pressed(["Bold", "Italic"], isWhole: false) == nil)
        // What was read is enough when it says it.
        #expect(pressed(["Check"], isWhole: false) == "" && pressed(["Send"], isWhole: false) == "Send")
    }

    // MARK: Names that are sentences

    @Test func aSentenceIsNoOrder() {
        for name in ["The system shall send a confirmation e-mail after each order.", "Run-time nodes and what is installed on them", "Users can delete their own posts, and moderators can delete all of them.",
                     "Run-time nodes", "Post-mortem of the outage", "Call-back functions", "Block-level elements",
                     "Orders are sent to the kitchen and removed from the list", "Each node can run any number of artifacts at once", "Sistem her siparişten sonra müşteriye bir onay e-postası gönderir",
                     "Kullanıcılar kendi yazdıkları gönderileri istedikleri zaman silebilir", "Nutzer können ihre eigenen Beiträge jederzeit wieder löschen.",
                     "Ein Prozess kann eine Nachricht an einen anderen Prozess senden", "Der Server muss jede Nachricht vor der nächsten bestätigen", "Der Prozess wartet darauf, eine Nachricht an alle zu senden", "Un processus peut attendre avant de recevoir et envoyer",
                     "Un nodo puede recibir un mensaje antes de enviar", "Nodes can send messages", "Users can delete posts", "Prozesse können Nachrichten senden", "The server must confirm it",
                     // They are about paying and ordering, which a button could be too.
                     "The system shall let the customer pay by card", "Users can pay with a credit card", "The customer can cancel the order", "The system allows users to pay by card", "The shop must refund the customer", "Customers can place an order without an account",
                     "Müşteri siparişi iptal edebilir", "Müşteri kredi kartıyla ödeme yapabilir", "Sistem ödemeyi onaylamalıdır", "Nutzer können jederzeit die Bestellung stornieren", "Users can post. They can delete their posts."] {
            #expect(!isSerious(name), "\(name)")
        }
    }

    @Test func aLongOrderIsStillOne() {
        for name in ["Permanently delete this repository and everything that belongs to it", "Yes, I want to delete my account and everything in it", "Delete my account and all of the data that belongs to it",
                     "I understand, and I want to delete all of my messages for good", "Save and publish this version to all readers of the page", "Continue and pay for the items that are in your cart",
                     "Send this message to everyone in the channel right now", "Submit all answers and finish the exam for this course", "Run all of the cells below this one in the notebook",
                     "Click here to delete your account and all of its data", "Allow this app to see and change everything in your account", "Jetzt kostenpflichtig bestellen und sofort alle Vorteile des Abos nutzen",
                     "Transfer all of the money in this account to another one", "Re-run the whole pipeline with all of its steps now",
                     "Hesabımı sil ve tüm verilerimi kalıcı olarak kaldır", "Siparişi onayla ve kayıtlı kartımdan ödemeyi hemen al", "Konto löschen und alle zugehörigen Daten endgültig entfernen", "Hesabımı ve içindeki tüm verilerimi kalıcı olarak sil",
                     "Bestellung jetzt verbindlich abschicken und alle Bedingungen akzeptieren", "Also delete all of the files that belong to this project", "Bulk delete every message that is older than one year",
                     "I hereby authorize the payment of the amount that is shown", "Sí, quiero eliminar mi cuenta y todos los datos", "send-message", "run-query", "post-comment", "Pre-order now",
                     "Ich möchte mein Konto und alle Daten darin löschen", "Hier können Sie Ihr Konto mit allen Daten löschen", "I understand this will delete it", "Delete what can be deleted", "This will delete your account", "Anyone with the link can view", "You can pay now", "Hiermit kostenpflichtig bestellen",
                     // They say what will happen first, and then what the button does.
                     "Data will be lost - erase disk", "Your card will be charged - Subscribe", "Your card will be charged – Subscribe", "Konto wird gelöscht, jetzt löschen", "All files will be lost: delete", "Your account will be closed. Delete it", "Everything will be gone - Go back - Delete account",
                     "Start free trial, you can cancel anytime", "Delete: this can't be undone", "Erase disk - this can't be undone", "Subscribe, you can cancel anytime", "You can cancel subscription", "Satın al, iade edilebilir", "Hesabı sil, geri alınabilir", "Iade edilebilir - Satın al", "Must pay to continue", "Bağlantıya sahip olan herkes görüntüleyebilir"] {
            #expect(isSerious(name), "\(name)")
        }
    }

    /// Option turns some commands into ones that no longer ask. A yes that is spoken has to be as clear as for the same command without it.
    @Test(arguments: [("Empty Trash", Matter.erase), ("Send", .send), ("Buy now", .pay)]) func aCommandWithOptionIsAboutTheSame(name: String, matter: Matter) {
        let item = Target(app: "Finder", bundle: "com.apple.finder", role: "AXMenuItem", names: [name])
        #expect(Consequence.judge(.click(Spot(1, 1), button: .left, count: 1, target: name, with: [.option]), on: item).matter == matter)
    }

    // MARK: A yes that counts

    private static let board = field("Text on the board", text: "OP")

    /// Chrome reports what was typed a moment later.
    @Test func theQuestionWaitsForTheTypedWords() async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.focus = Self.field("Your name")
            $0.focus.submits = "Send"
            $0.after = { step, world in
                world.repaint()
                guard case .type(let text) = step else { return }
                Task { try? await Task.sleep(for: .milliseconds(120)); world.set { $0.focus.text = text } }
            }
        }
        let mind = FakeMind([.text("type Ada\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("fill in the form")
        #expect(await eventually { log.question != nil })
        #expect(world.state.focus.text == "Ada")
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps == [.type("Ada"), .press(Chord("return"))], "told: \(mind.text(1))")
    }

    /// It can also take longer than anybody waits.
    @Test func lettersThatArriveAfterTheQuestionDoNotCancelTheYes() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Self.board; $0.focus.text = ""; $0.focus.submits = "Send" }
        let mind = FakeMind([.text("type OPEN\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("fill in the form")
        #expect(await eventually { log.question != nil })
        world.set { $0.focus.text = "OPEN" }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 2, "told: \(mind.text(1))")
    }

    /// The page has made something else of them, or it is not known to be what Volaire typed.
    @Test(arguments: [("OPEN", "OPEN", "DO NOT OPEN"), ("", "Ann", "Annabel Stone <annabel@example.com>"), ("", "100", "100000"), ("Ann", "Ann", "Ann and Bob"), ("OPEN", "OPEN", "")])
    func anotherTextIsNotTheOneThatWasTyped(shown: String, typed: String, now: String) async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Self.board; $0.focus.text = shown; $0.focus.submits = "Send" }
        let mind = FakeMind([.text("type \(typed)\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("fill in the form")
        #expect(await eventually { log.question != nil })
        world.set { $0.focus.text = now }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1 && mind.text(1).contains("has changed meanwhile: the text."), "\(mind.text(1))")
    }

    /// While it waits for the letters, a dialog can take the keyboard. Nobody has looked at that one.
    @Test(arguments: ["Continue", "Send", nil]) func whateverComesUpDuringTheWaitIsNotPressed(button: String?) async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.focus = Self.field("Your name")
            $0.focus.submits = "Send"
            $0.after = { step, world in
                world.repaint()
                guard case .type(let text) = step else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    // Or only the button that sends appears, now that there is something to send.
                    world.set { if let button { $0.focus = Self.button(button) } else { ($0.focus.text, $0.focus.submits) = (text, "Send now") } }
                }
            }
        }
        let mind = FakeMind([.text("type Ada\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("fill in the form")
        #expect(await eventually { log.ended || log.question != nil })
        #expect(world.state.steps == [.type("Ada")])
        if button == nil { #expect(log.question?.contains("It can press “Send now”") == true) } else { #expect(log.question == nil && mind.text(1).contains("the control changed at the last moment")) }
    }

    @Test func everyOtherDifferenceIsOneToo() {
        var now = Self.board
        #expect(Self.board.change(to: now) == nil)
        now.fileCount = 2
        #expect(Self.board.change(to: now) == "something around it")
    }

    /// Nothing else may change meanwhile, and the model hears what did.
    @Test(arguments: [("the text", "OPEN the door"), ("the text", ""), ("the window", nil), ("the button of the form", nil), ("the app in front", nil), ("the control", nil)] as [(String, String?)])
    func anythingElseStillDoes(change: String, text: String?) async {
        let world = FakeWorld(), log = Log()
        world.set {
            $0.focus = Self.board
            $0.focus.submits = "Send"
            $0.after = { step, world in
                world.repaint()
                if case .type(let text) = step { world.set { $0.focus.text = text } }
            }
        }
        let mind = FakeMind([.text("type OPEN\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("fill in the form")
        #expect(await eventually { log.question != nil })
        world.set {
            if let text { $0.focus.text = text }
            switch change {
            case "the window": $0.focus.window = "Bank - Google Chrome"
            case "the button of the form": $0.focus.submits = "Delete account"
            case "the app in front": $0.focus.pid = 7
            case "the control": $0.focus.names = ["Search"]
            default: break
            }
        }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1)
        #expect(mind.text(1).contains("has changed meanwhile: \(change)."), "\(mind.text(1))")
    }

    /// The late letters turn it into another question, so the first yes does not answer it.
    @Test func aQuestionThatShowsTheTextIsAnsweredForThatTextOnly() async {
        let world = FakeWorld(), log = Log()
        world.set { $0.focus = Target(app: "Messages", bundle: "com.apple.MobileSMS", role: "AXTextField", names: ["iMessage"], text: "On my") }
        let mind = FakeMind([.text("type On my way to the bank\npress return\n")], [.answer("ok")])
        let pilot = pilot(mind, world, log)
        await pilot.request("tell them")
        #expect(await eventually { log.question == "Send “On my” in “iMessage” in Messages?" })
        world.set { $0.focus.text = "On my way to the bank" }
        await pilot.decide(true)
        #expect(await eventually { log.ended })
        #expect(world.state.steps.count == 1 && mind.text(1).contains("the text"))
    }
}
