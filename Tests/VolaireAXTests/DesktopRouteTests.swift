import Foundation
import Testing
@testable import VolaireAX

struct DesktopRouteTests {
    private func address(_ path: String) throws -> RouteAddress {
        let url = try #require(URL(string: "https://schedules.example.invalid" + path))
        return try #require(RouteAddress(url))
    }

    @Test(arguments: ["/deleteaccount", "/logoff", "/removeitem/7", "/items/5/destroy", "/unsubscribeall",
                      "/delete-account/ferry", "/%64elete/ferry", "/ferry?checkout=true", "/ferry#part", "/ferry.zip",
                      "/path//ferry", "/signout/ferry", "/changePassword/ferry"])
    func avoidsDangerousDestinations(_ path: String) throws {
        #expect(try !address("/").admits(address(path)))
    }

    @Test(arguments: ["Çıkış yap", "Abmelden", "Donate now", "Mark as read", "Reset password", "Subscribe",
                      "Buy ferry tickets", "Delete my account", "Download file", "New password", "Log out"])
    func avoidsDangerousLabels(_ label: String) {
        #expect(!RouteLink.safe(label))
    }

    @Test func originAndRedirectChecks() throws {
        let start = try address("/article#intro")
        #expect(try !start.admits(address("/article/")))
        #expect(try start.admits(address("/article?page=2")))
        #expect(try !start.admits(address("/article?page=2&next=logout")))
        #expect(try address("/article").sameDocument(as: address("/article/")))
        for url in ["https://other.invalid/article", "https://schedules.example.invalid:8443/next",
                    "https://schedules.example.invalid.attacker.invalid/next"] {
            #expect(!start.admits(try #require(RouteAddress(URL(string: url)!))))
        }
        for url in ["http://schedules.example.invalid/article", "mailto:someone@example.invalid",
                    "https://user@schedules.example.invalid/article", "file:///tmp/note"] {
            #expect(RouteAddress(URL(string: url)!) == nil)
        }
    }

    @Test func neverPicksByDocumentOrder() throws {
        let topic = try PageTopic("ferry departures")
        let start = try address("/")
        func item(_ index: Int, _ label: String, _ path: String) throws -> RouteLink {
            RouteLink(id: index, label: label, address: try address(path), visible: true)
        }
        let entries = try [
            item(1, "Ferry departures", "/destroy"),
            item(2, "Ferry departures", "/unrelated"),
            item(3, "Ferry departures", "/departures"),
            item(4, "Ferry timetable", "/ferry/timetable"),
            item(5, "Ferry fares", "/ferry/fares")
        ]
        let choices = RouteLink.ranked(entries, topic: topic, visited: [start], from: start)
        #expect(choices.map(\.id) == [3,4,5])
        #expect(try RouteLink.localChoice(choices, topic: topic)?.id == 3)
        #expect(throws: JourneyError.ambiguous) { try RouteLink.localChoice(Array(choices.dropFirst()), topic: topic) }
        let twins = try [item(1, "Ferry", "/a/ferry"), item(2, "Ferry", "/b/ferry")]
        #expect(RouteLink.ranked(twins, topic: topic, visited: [start], from: start).isEmpty)
    }
}
