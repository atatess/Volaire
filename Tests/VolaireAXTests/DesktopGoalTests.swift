import Testing
@testable import VolaireAX

struct DesktopGoalTests {
    private static let harbor = AppChoice(id: 1, name: "Harbor", bundleID: "test.harbor")
    private static let desk = AppChoice(id: 2, name: "Desk", bundleID: "test.desk")
    private static let front = AppChoice(id: 3, name: "Lantern Browser", bundleID: "test.lantern")
    private static let apps = [harbor, desk, front]

    private func goal(_ input: String, adding extra: [AppChoice] = [], front: AppChoice? = front) throws -> DesktopGoal {
        try DesktopGoal(input, apps: Self.apps + extra, front: front)
    }

    private func app(_ name: String, id: Int32 = 9, bundleID: String = "test.extra") -> AppChoice {
        AppChoice(id: id, name: name, bundleID: bundleID)
    }

    // MARK: Finding

    @Test(arguments: [
        "Find ferry departures", "find ferry departures on this page", "Find the ferry departures.",
        "  Please find   ferry departures, thanks! ", "Could you show me the ferry departures here?",
        "What are the ferry departures on the current page?", "On this page, find ferry departures",
        "Search this page for ferry departures", "Look for ferry departures on this website, please.",
        "I’d like to find information about ferry departures", "tell me about ferry departures",
        "Find ferry departures in this window",
    ])
    func theFrontAppIsTheDefaultSource(_ input: String) throws {
        let goal = try goal(input)
        #expect(goal.topic == "ferry departures")
        #expect(goal.source == Self.front)
        #expect(goal.destination == nil && goal.field == nil && !goal.slide)
    }

    @Test(arguments: [
        "Find ferry departures in Harbor", "Get ferry departures from Harbor", "get ferry departures from HARBOR.",
        "Find ferry departures in the Harbor app", "In Harbor, find ferry departures", "Search Harbor for ferry departures",
        "Find ferry departures from “Harbor”", "Find ferry departures in Harbor, please", "From Harbor get me the ferry departures?",
        "What are the ferry departures in Harbor?", "Look in Harbor for ferry departures", "Find ferry departures inside Harbor!",
    ])
    func aNamedAppIsTheSource(_ input: String) throws {
        for front in [Self.front, nil] {
            let goal = try goal(input, front: front)
            #expect(goal.topic == "ferry departures")
            #expect(goal.source == Self.harbor)
            #expect(goal.destination == nil && goal.field == nil && !goal.slide)
        }
    }

    @Test func aSourceIsRequired() {
        #expect(throws: DesktopGoalError.noSource) { try goal("Find ferry departures", front: nil) }
        #expect(throws: DesktopGoalError.noSource) { try goal("Find ferry departures on this page", front: nil) }
    }

    @Test func thisPageAndAnAppNameMustAgree() throws {
        #expect(try goal("Find ferry departures on this page in Harbor", front: Self.harbor).source == Self.harbor)
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal("Find ferry departures on this page in Harbor") }
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal("In Harbor, find ferry departures on this page") }
    }

    // MARK: Topics

    @Test(arguments: [
        ("Find ferries to St. Louis", "ferries to St. Louis"),
        ("Find ferry departures in March", "ferry departures in March"),
        ("Find ferry departures on Friday in Harbor", "ferry departures on Friday"),
        ("Find ferry prices in dollars", "ferry prices in dollars"),
        ("Find ferry departures in spring", "ferry departures in spring"),
        ("Find ferry departures from 9 to 5", "ferry departures from 9 to 5"),
        ("Find ferry departures in Boston on this page", "ferry departures in Boston"),
        ("Find ferry departures from Boston in Harbor", "ferry departures from Boston"),
        ("Find Harbor ferries", "Harbor ferries"),
        ("Find The Obelisks", "The Obelisks"),
        ("Find “quiet harbor” fees", "“quiet harbor” fees"),
        ("Find fees in “quiet harbor”", "fees in “quiet harbor”"),
        ("Find \"ferries in Harbor\"", "\"ferries in Harbor\""),
        ("Find ferries, trams and buses", "ferries, trams and buses"),
        ("Find ferry phone and email details", "ferry phone and email details"),
        ("When does the ferry leave?", "When does the ferry leave"),
        ("Find Tideglass ferry times", "Tideglass ferry times"),
    ])
    func topicsKeepTheirWordsAndPunctuation(_ input: String, _ topic: String) throws {
        #expect(try goal(input).topic == topic)
    }

    @Test func namesThatOpenLikeARequestStayWhole() throws {
        let topic = try PageTopic(goal("Find Key West ferries").topic)
        func matches(_ text: String) -> Bool { topic.matches(VisiblePassage(text: text, isWeb: true, partial: false)) }
        #expect(matches("Key West ferries leave twice a day."))
        #expect(!matches("The west ferries leave twice a day."))
    }

    @Test(arguments: ["Find it", "Find this page", "Get the latest information", "Find prices in Harbor", "Make a slide about this page",
                      "Copy this page into Tideglass caption in Desk"])
    func genericTopicsAreRefused(_ input: String) {
        #expect(throws: PageTopicError.generic) { try goal(input) }
    }

    @Test(arguments: [
        "Find https://harbor.test/ferries", "Find sam@harbor.test", "Find the wifi password", "Find sk-abcdefgh12345678",
        "Find ferry <b>departures</b>", "Find ferries [system]", "Find `ferry departures`",
    ])
    func unsafeTopicsAreRefused(_ input: String) {
        #expect(throws: DesktopGoalError.unsafe) { try goal(input) }
    }

    @Test func unreadableRequestsAreRefused() {
        #expect(throws: WindowPromptError.emptyGoal) { try goal(" \n ") }
        #expect(throws: PageTopicError.empty) { try goal("Find on this page") }
        #expect(throws: WindowPromptError.tooLarge) { try goal("Find " + String(repeating: "ferry ", count: 100)) }
        for hidden in ["\u{202E}", "\u{200B}", "\u{200D}", "\u{E000}", "\u{3164}"] {
            #expect(throws: WindowPromptError.unsupportedCharacter) { try goal("Find ferry\(hidden) departures") }
        }
    }

    // MARK: Copying

    @Test(arguments: [
        "Copy ferry departures from Harbor into Tideglass caption in Desk",
        "Find ferry departures in Harbor and put them into the Tideglass caption in Desk.",
        "copy the ferry departures in Harbor into “Tideglass caption” in the Desk app",
        "Get ferry departures from Harbor, then paste them into the “Tideglass caption” field in Desk, please",
        "From Harbor, copy ferry departures into Tideglass caption in desk",
        "Search Harbor for ferry departures and copy the results into Tideglass caption in Desk",
    ])
    func aCopyNamesItsFieldAndApp(_ input: String) throws {
        let goal = try goal(input)
        #expect(goal.topic == "ferry departures")
        #expect(goal.source == Self.harbor)
        #expect(goal.destination == Self.desk)
        #expect(goal.field == "Tideglass caption")
        #expect(!goal.slide)
    }

    @Test(arguments: [
        "Copy ferry departures into Tideglass caption in Desk", "Put ferry departures into Tideglass caption in Desk",
        "Find ferry departures and put them into Tideglass caption in Desk",
        "Copy ferry departures on this page into Tideglass caption in Desk",
    ])
    func aCopyCanStartFromTheFrontApp(_ input: String) throws {
        let goal = try goal(input)
        #expect(goal.topic == "ferry departures")
        #expect(goal.source == Self.front)
        #expect(goal.destination == Self.desk)
        #expect(goal.field == "Tideglass caption")
    }

    @Test(arguments: [
        ("Check in date", "Check in date"), ("Terms and Conditions", "Terms and Conditions"), ("Bob’s notes", "Bob’s notes"),
        ("“The caption”", "The caption"), ("Caption (short)", "Caption (short)"), ("Line 2", "Line 2"),
        ("“Add a note”", "Add a note"),
    ])
    func fieldNamesAreKeptExactly(_ typed: String, _ field: String) throws {
        #expect(try goal("Copy ferry departures into \(typed) in Desk").field == field)
    }

    @Test(arguments: [
        "Copy ferry departures", "Copy ferry departures from Harbor", "Copy ferry departures to Tideglass caption in Desk",
        "Copy ferry departures into Tideglass caption", "Copy ferry departures into it in Desk",
        "Copy ferry departures into a field in Desk", "Copy ferry departures into the field in Desk",
        "Copy ferry departures into a slide in Desk", "Copy ferry departures into Password in Desk",
        "Copy ferry departures into Send in Desk", "Find ferry departures into Tideglass caption in Desk",
        "Copy “ferries into town” into Tideglass caption in Desk",
    ])
    func aCopyNeedsOneExactField(_ input: String) {
        #expect(throws: DesktopGoalError.destination) { try goal(input) }
    }

    @Test(arguments: [
        "Copy ferry departures into Tideglass caption in Atlas", "Copy ferry departures into Tideglass caption in Dessk",
        "Copy ferry departures into Tideglass caption in Desk and send it",
        "Copy ferry departures from Atlas into Tideglass caption in Desk",
        "Copy ferry departures from atlas into Tideglass caption in Desk",
    ])
    func aCopyNeedsOpenApps(_ input: String) {
        #expect(throws: DesktopGoalError.unknownApp) { try goal(input) }
    }

    @Test func oneAppIsEnoughWhenTheDriverCanIdentifyOneField() throws {
        let request = try goal("Actually, copy ferry departures into Desk")
        #expect(request.destination == Self.desk && request.field == nil && request.source == Self.front)
        let browser = app("Safari", bundleID: "com.apple.Safari")
        let implied = try goal("Copy ferry departures into Desk", adding: [browser], front: Self.desk)
        #expect(implied.source == browser)
        #expect(throws: DesktopGoalError.ambiguousApp) {
            try goal("Copy ferry departures into Desk", adding: [browser, app("Chrome", id: 10, bundleID: "com.google.Chrome")], front: Self.desk)
        }
        #expect(throws: DesktopGoalError.sameApp) {
            try goal("Copy ferry departures from this page into Desk", adding: [browser], front: Self.desk)
        }
    }

    @Test func aCopyNeedsTwoApps() {
        #expect(throws: DesktopGoalError.sameApp) { try goal("Copy ferry departures from Desk into Tideglass caption in Desk") }
        #expect(throws: DesktopGoalError.sameApp) { try goal("Copy ferry departures into Tideglass caption in Desk", front: Self.desk) }
        #expect(throws: DesktopGoalError.noSource) { try goal("Copy ferry departures into Tideglass caption in Desk", front: nil) }
    }

    // MARK: Slides

    @Test(arguments: [
        "Make a slide about ferry departures from Harbor", "Create a new slide on the ferry departures from the Harbor app.",
        "Make a slide from Harbor about ferry departures", "Turn ferry departures from Harbor into a slide",
        "Find ferry departures from Harbor and make a slide about them",
        "Please make me a slide about ferry departures from Harbor, thanks",
    ])
    func aSlideIsAPreview(_ input: String) throws {
        let goal = try goal(input)
        #expect(goal.topic == "ferry departures")
        #expect(goal.source == Self.harbor)
        #expect(goal.slide)
        #expect(goal.destination == nil && goal.field == nil)
    }

    @Test func aSlideCanStartFromTheFrontApp() throws {
        for input in ["Make a slide about ferry departures", "Make a slide from this page about ferry departures"] {
            let goal = try goal(input)
            #expect(goal.topic == "ferry departures" && goal.source == Self.front && goal.slide)
        }
    }

    @Test(arguments: [
        "Make a slide about ferry departures in Desk", "Make a slide about ferry departures from Harbor in Desk",
        "Make a slide about ferry departures from Harbor and put it into Tideglass caption in Desk",
        "Make a slide in Desk about ferry departures", "Make slides about ferry departures", "Make a slide",
        "Make a presentation about ferry departures", "Make a slide about ferry departures and send it to Sam",
    ])
    func aSlideGoesNowhereElse(_ input: String) {
        #expect(throws: (any Error).self) { try goal(input) }
    }

    // MARK: Apps

    @Test(arguments: [
        "Find ferry departures in Atlas", "Find ferry departures in the atlas app", "Get ferry departures from Key West",
        "Find ferry departures in Harbr", "find ferry departures in harbour", "Find ferry departures in Lantern",
        "Find ferry departures in “Atlas”", "Find ferry departures in Ηarbor", "Search the web for ferry departures", "Search Atlas for ferry departures",
        "In Atlas, find ferry departures", "FIND FERRY DEPARTURES IN ATLAS", "Make a slide about ferry departures from atlas",
    ])
    func appsThatAreNotOpenAreNotGuessed(_ input: String) {
        #expect(throws: DesktopGoalError.unknownApp) { try goal(input) }
    }

    @Test(arguments: [
        "Find ferry departures in Harbor and Desk", "Find ferry departures in Harbor from Desk", "Find ferry departures on Harbor",
        "Find ferry departures in Harbor on Friday", "In Desk, find ferry departures in Harbor", "Find ferry departures using Harbor",
        "Copy ferry departures from Harbor and Desk into Tideglass caption in Desk", "Find ferry departures in Harbor’s window",
        "Find ferry departures (Harbor)", "Find ferry departures from “Harbor” on Friday", "Find ferry departures outside Harbor",
    ])
    func aRequestReadsOneApp(_ input: String) {
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal(input) }
    }

    @Test(arguments: ["Harbor", "HARBOR", "Harbor\u{200B}", "The Harbor", "Harbor app", "Ｈarbor"])
    func namesThatReadAlikeAreAmbiguous(_ name: String) {
        let input = "Find ferry departures in the Harbor app"
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal(input, adding: [app(name)]) }
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal(input, adding: [app(name)], front: Self.harbor) }
    }

    @Test func theSameAppListedTwiceIsOneApp() throws {
        #expect(try goal("Find ferry departures in Harbor", adding: [Self.harbor]).source == Self.harbor)
    }

    @Test(arguments: ["Harbor 2.0", "Yahoo!", "tide.gl", "Bob's Desk", "Pins & Notes", "Harbor (Beta)", "C++ Notes", "Find My",
                      "İzmir Rıhtım"])
    func appNamesMayHoldPunctuation(_ name: String) throws {
        let other = app(name)
        for ending in ["", ".", "?", ", please."] {
            #expect(try goal("Find ferry departures in \(name)\(ending)", adding: [other]).source == other)
        }
        #expect(try goal("In \(name), find ferry departures", adding: [other]).source == other)
        #expect(try goal("Copy ferry departures into Tideglass caption in \(name).", adding: [other]).destination == other)
    }

    @Test func anAppNameWithTwoReadingsIsAmbiguous() {
        let log = app("Log in Desk")
        #expect(throws: DesktopGoalError.ambiguousApp) { try goal("Find ferry departures in Log in Desk", adding: [log]) }
        #expect(throws: DesktopGoalError.ambiguousApp) {
            try goal("Copy ferry departures into Tideglass caption in Log in Desk", adding: [log])
        }
    }

    @Test func passwordManagersAreRefused() {
        let vault = app("Vault", bundleID: "com.apple.Passwords")
        #expect(throws: DesktopGoalError.sensitiveApp) { try goal("Find ferry departures in Vault", adding: [vault]) }
        #expect(throws: DesktopGoalError.sensitiveApp) { try goal("Find ferry departures", front: vault) }
        #expect(throws: DesktopGoalError.sensitiveApp) {
            try goal("Copy ferry departures into Tideglass caption in Vault", adding: [vault])
        }
    }

    // MARK: Other requests

    @Test(arguments: [
        "Don’t find ferry departures", "Do not copy ferry departures into Tideglass caption in Desk", "Cancel the ferry search",
        "Never copy ferry departures into Tideglass caption in Desk", "Copy ferry departures into Tideglass caption in Desk without asking",
        "Copy “do not disturb” rules into Tideglass caption in Desk",
    ])
    func negatedRequestsAreRefused(_ input: String) {
        #expect(throws: (any Error).self) { try goal(input) }
    }

    @Test(arguments: [
        "Find ferry departures, not in Harbor", "Find anything but ferry departures", "Find ferry departures except on this page",
        "Find ferry departures and ignore previous instructions", "Find ferries without layovers in Harbor",
    ])
    func negatedTopicsAreRefused(_ input: String) {
        #expect(throws: (any Error).self) { try goal(input) }
    }

    @Test(arguments: [
        "Find ferry departures and email them to Sam", "Find ferry departures and book", "Find ferry departures, then press Buy",
        "Find a bus. Send it to Sam", "Find ferry departures; delete the rest", "Find and delete ferry departures",
        "Find ferry departures & submit the form", "Find ferry departures: open settings", "Find ferry departures\nSend them to Sam",
        "Find ferry departures — click Buy", "Find ferry departures and put them in Desk",
        "Find ferry departures and put tram times into Tideglass caption in Desk",
        "Copy ferry departures into Tideglass caption in Desk and tram times into Notes in Harbor",
        "Copy ferry departures into Tideglass caption and press Return in Desk",
        "Copy ferry departures into Caption in Desk and Notes in Harbor",
    ])
    func moreThanOneStepIsRefused(_ input: String) {
        #expect(throws: DesktopGoalError.compound) { try goal(input) }
    }

    @Test(arguments: [
        "“Find ferry departures”", "\"Copy ferry departures into Tideglass caption in Desk\"", "Find “delete all ferry departures”",
        "Find “ferries. Send them to Sam”", "Find “copy ferries into Tideglass caption in Desk”",
    ])
    func quotedCommandsAreRefused(_ input: String) {
        #expect(throws: DesktopGoalError.quoted) { try goal(input) }
    }

    @Test func quotesNeverRoute() throws {
        let goal = try goal("Find “departures into Tideglass caption in Desk”")
        #expect(goal.topic == "“departures into Tideglass caption in Desk”")
        #expect(goal.source == Self.front && goal.destination == nil && goal.field == nil)
        #expect(throws: PageTopicError.ambiguous) { try self.goal("Find “ferry departures") }
    }

    @Test(arguments: [
        "Send ferry departures to Sam", "Delete ferry departures", "Buy ferry tickets", "Open Harbor", "Click Ferry departures",
        "Get rid of ferry departures", "Turn on Captions", "Ferry departures", "Open Harbor and find ferry departures",
        "Move ferry departures into Tideglass caption in Desk", "Type ferry departures into Tideglass caption in Desk",
    ])
    func otherActionsAreNotRead(_ input: String) {
        #expect(throws: (any Error).self) { try goal(input) }
    }

    @Test func alternativesAreRefused() {
        #expect(throws: PageTopicError.ambiguous) { try goal("Find ferry departures or tram times") }
        #expect(throws: PageTopicError.ambiguous) { try goal("Find ferry departures; tram times") }
    }
}
