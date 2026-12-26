import Foundation
import Testing
@testable import VolaireAX

struct VisualRequestTests {
    private static let canvas = AppChoice(id: 1, name: "Canvas", bundleID: "test.canvas")
    private static let harbor = AppChoice(id: 2, name: "Harbor", bundleID: "test.harbor")
    private static let front = AppChoice(id: 3, name: "Lantern Browser", bundleID: "test.lantern")
    private static let apps = [canvas, harbor, front]

    private func parse(_ input: String, adding extra: [AppChoice] = [], front: AppChoice? = front) throws -> VisualRequest? {
        try VisualRequest.parse(input, apps: Self.apps + extra, front: front)
    }

    private func app(_ name: String, id: Int32 = 9, bundleID: String = "test.extra") -> AppChoice {
        AppChoice(id: id, name: name, bundleID: bundleID)
    }

    // MARK: Accepted

    @Test(arguments: [
        "Click Show details in Canvas", "Press Show details in Canvas", "click on Show details in CANVAS.",
        "Click “Show details” in Canvas", "Click \"Show details\" in “Canvas”", "Click ‘Show details’ in the Canvas app",
        "  Please click   Show details in Canvas, thanks! ", "Could you press Show details in Canvas for me?",
        "I’d like you to click the Show details button in Canvas, please.", "Hey, can you click Show details in Canvas",
    ])
    func aNamedAppIsTheSource(_ input: String) throws {
        for front in [Self.front, nil] {
            let request = try #require(try parse(input, front: front))
            #expect(request.source == Self.canvas)
            #expect(request.label == "Show details")
            #expect(request.topic == nil)
        }
    }

    @Test(arguments: [
        "Press Show details", "Click Show details.", "Click Show details, please", "Click Show details here",
        "Click “Show details” on this page", "Press Show details in this window",
    ])
    func theFrontAppIsTheDefault(_ input: String) throws {
        let request = try #require(try parse(input))
        #expect(request.source == Self.front && request.label == "Show details" && request.topic == nil)
        #expect(throws: VisualRequest.Problem.noSource) { try parse(input, front: nil) }
        #expect(throws: VisualRequest.Problem.noSource) { try parse(input, front: app("Closed")) }
    }

    @Test(arguments: [
        "Click “Show details” in Canvas then find museum admission",
        "Click Show details in Canvas, then find museum admission",
        "Click Show details in Canvas and then find the museum admission, please.",
        "Click Show details in Canvas then find museum admission in Canvas",
        "Please press Show details in the Canvas app, then find museum admission on this page",
    ])
    func oneTopicMayFollow(_ input: String) throws {
        #expect(try parse(input) == VisualRequest(source: Self.canvas, label: "Show details", topic: "museum admission"))
    }

    @Test func aTopicWorksWithTheFrontApp() throws {
        let request = try #require(try parse("Press Show details then find “quiet harbor” fees in spring"))
        #expect(request.source == Self.front && request.topic == "“quiet harbor” fees in spring")
    }

    @Test(arguments: [
        "Show details", "View schedule", "More information", "Expand overview", "show the full schedule", "See more details",
        "View opening hours", "Visitor information", "Show more", "Read more", "Learn more", "View all", "View event details",
    ])
    func labelsThatOnlyRevealAreKeptAsTyped(_ label: String) throws {
        #expect(try parse("Click \(label) in Canvas")?.label == label)
        #expect(try parse("Press “\(label)”")?.label == label)
    }

    // MARK: Left to DesktopGoal

    @Test(arguments: [
        "Find ferry departures", "Find click rates in Harbor", "In Harbor, find click rates", "What is a press release?",
        "Show me the press schedule", "Find ferry departures and make a slide",
        "Copy ferry departures from Harbor into Notes field in Canvas", "Make a slide about how to press flowers",
        "Find “never press” signs", "", "Open Canvas", "Find hours then click Show details",
    ])
    func otherRequestsAreNotRead(_ input: String) throws {
        #expect(try parse(input) == nil)
    }

    // MARK: Refused

    @Test(arguments: [
        "Delete account", "Buy now", "Show delete account", "View and delete", "Send", "Submit", "Confirm", "Sign out",
        "Show password", "View payment details", "Download schedule", "Show details to everyone", "Expand", "Schedule",
        "Next", "Show Canvas", "OK", "View details & pay", "Show details…", "“Show details” twice", "“Show details",
        "“Show details in Canvas”", "Show details button link", "it", "Shоw details", "Show detailſ", "Ｓhow details",
    ])
    func otherLabelsAreRefused(_ label: String) {
        #expect(throws: VisualRequest.Problem.self) { try parse("Click \(label)") }
        #expect(throws: VisualRequest.Problem.self) { try parse("Click \(label) in Canvas, then find museum admission") }
    }

    @Test(arguments: [
        ("Click Delete account", VisualRequest.Problem.consequential),
        ("Click Show delete account in Canvas", .consequential),
        ("Click Banana", .unsupportedLabel),
        ("Click https://harbor.test/details", .unsafe),
        ("Click Show details in https://harbor.test/x", .unsafe),
        ("Click Show <b>details</b>", .unsafe),
        ("Click `Show details`", .unsafe),
        ("Click", .unread), ("Double-click Show details", .unread), ("Right click Show details", .unread),
        ("Tap Show details", .unread), ("In Canvas, click Show details", .unread),
    ])
    func refusalsSayWhy(_ input: String, _ problem: VisualRequest.Problem) {
        #expect(throws: problem) { try parse(input) }
        #expect(problem.errorDescription?.isEmpty == false)
    }

    @Test(arguments: [
        "Don’t click Show details", "Do not press Show details in Canvas", "Please don't click Show details",
        "Never press Show details", "I don't want to click Show details", "Click Show details but not in Canvas",
        "Click Show details in Canvas, cancel", "Stop, don't click Show details",
    ])
    func negationsAreRefused(_ input: String) {
        #expect(throws: VisualRequest.Problem.negated) { try parse(input) }
    }

    @Test(arguments: [
        "Click Show details and View schedule", "Click Show details, then click View schedule",
        "Click Show details in Canvas and press Buy", "Click Show details in Canvas; press Buy",
        "Click Show details in Canvas then open Harbor", "Press and hold Show details", "Click Show details\nPress Buy",
        "Click Show details then find museum admission then find ferry hours",
        "Click Show details then find museum admission and press Buy",
        "Click Show details then find museum admission. Send it",
        "Click Show details then find museum admission and copy it into Notes field in Harbor",
        "Click Show details then find museum admission and make a slide",
    ])
    func moreThanOneStepIsRefused(_ input: String) {
        #expect(throws: VisualRequest.Problem.compound) { try parse(input) }
    }

    @Test func topicsFollowTheUsualRules() {
        let lead = "Click Show details in Canvas then find"
        #expect(throws: PageTopicError.empty) { try parse(lead) }
        #expect(throws: PageTopicError.generic) { try parse(lead + " it") }
        #expect(throws: PageTopicError.negated) { try parse(lead + " museum admission without tours") }
        #expect(throws: DesktopGoalError.unsafe) { try parse(lead + " https://harbor.test/fees") }
        #expect(throws: DesktopGoalError.unsafe) { try parse(lead + " the wifi password") }
        #expect(throws: DesktopGoalError.quoted) { try parse(lead + " “press Buy”") }
        #expect(throws: VisualRequest.Problem.otherApp) { try parse(lead + " museum admission in Harbor") }
    }

    @Test func hiddenAndOversizedTextIsRefused() {
        #expect(throws: WindowPromptError.unsupportedCharacter) { try parse("Click Show\u{200B} details") }
        #expect(throws: WindowPromptError.unsupportedCharacter) { try parse("Click Show details in Can\u{200D}vas") }
        #expect(throws: WindowPromptError.tooLarge) {
            try parse("Click Show details then find " + String(repeating: "ferry ", count: 100))
        }
    }

    // MARK: Apps

    @Test func onlyOneExactAppNameWorks() throws {
        for name in ["Canva", "Canvas Pro", "Canvas in Harbor", "Kiosk"] {
            #expect(throws: VisualRequest.Problem.unknownApp) { try parse("Click Show details in \(name)") }
        }
        let input = "Click Show details in Canvas"
        for twin in ["Canvas", "canvas", "Can\u{200B}vas", "Canvas!"] {
            #expect(throws: VisualRequest.Problem.ambiguousApp) { try parse(input, adding: [app(twin)]) }
        }
        #expect(throws: VisualRequest.Problem.ambiguousApp) { try parse(input + " app", adding: [app("Canvas App")]) }
        #expect(try parse(input, adding: [app("Canvas Pro"), Self.canvas])?.source == Self.canvas)
        #expect(try parse(input + " Pro", adding: [app("Canvas Pro")])?.source.name == "Canvas Pro")
        #expect(try parse("Click Show details in Work in Progress", adding: [app("Work in Progress")])?.source.id == 9)
        #expect(try parse("Click Show details in Draw.io", adding: [app("draw.io")])?.source.id == 9)
    }

    @Test func namesThatReadLikeTheRequestAreAmbiguous() {
        let input = "Click Show details in Canvas"
        #expect(throws: VisualRequest.Problem.ambiguousApp) { try parse(input + " for me", adding: [app("Canvas for Me")]) }
        #expect(throws: VisualRequest.Problem.ambiguousApp) {
            try parse(input + " then find museum admission", adding: [app("Canvas Then Find")])
        }
        #expect(throws: VisualRequest.Problem.ambiguousApp) {
            try parse("Click Show details in this window", adding: [app("This Window")])
        }
    }

    @Test func passwordManagersAreRefused() {
        let vault = app("Vault", bundleID: "com.1password.vault")
        #expect(throws: VisualRequest.Problem.sensitiveApp) { try parse("Click Show details in Vault", adding: [vault]) }
        #expect(throws: VisualRequest.Problem.sensitiveApp) { try parse("Click Show details", adding: [vault], front: vault) }
    }
}
