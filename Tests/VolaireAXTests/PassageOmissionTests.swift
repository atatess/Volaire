import CoreGraphics
import Foundation
import Testing

@testable import VolaireAX

/// Synthetic web pages, 1000 by 700 points below a 100-point strip. Every name and value is made up.
private struct Page {
    var elements: [ObservedElement]
    var truncated = false
    static let id = 1

    init(incomplete: Bool = false) {
        elements = []
        add("AXWindow", CGRect(x: 0, y: 0, width: 1000, height: 800), in: nil)
        add("AXWebArea", CGRect(x: 0, y: 100, width: 1000, height: 700), in: 0, label: "Synthetic page",
            incomplete: incomplete)
    }

    @discardableResult
    mutating func add(_ role: String, _ frame: CGRect?, in parent: Int? = id, label: String = "", value: String = "",
                      subrole: String = "", redacted: Bool = false, incomplete: Bool = false) -> Int {
        elements.append(ObservedElement(
            id: elements.count, role: role, label: label, value: value, enabled: true, actions: [], subrole: subrole,
            parentID: parent, frame: frame, valueRedacted: redacted, incompleteChildren: incomplete))
        return elements.count - 1
    }

    @discardableResult
    mutating func text(_ value: String, y: CGFloat, x: CGFloat = 100, width: CGFloat = 600, height: CGFloat = 18,
                       in parent: Int = id) -> Int {
        add("AXStaticText", CGRect(x: x, y: y, width: width, height: height), in: parent, value: value)
    }

    @discardableResult
    mutating func group(y: CGFloat, x: CGFloat = 100, width: CGFloat = 600, height: CGFloat = 18, in parent: Int = id,
                        incomplete: Bool = false) -> Int {
        add("AXGroup", CGRect(x: x, y: y, width: width, height: height), in: parent, incomplete: incomplete)
    }

    mutating func heading(_ value: String, y: CGFloat, in parent: Int = id, incomplete: Bool = false) {
        let id = add("AXHeading", CGRect(x: 100, y: y, width: 600, height: 24), in: parent, label: value, value: "2",
                     incomplete: incomplete)
        text(value, y: y, height: 24, in: id)
    }

    mutating func table(y: CGFloat, rows: Int = 3, label: String = "", in parent: Int = id,
                        incomplete: Bool = false) -> Int {
        add("AXTable", CGRect(x: 100, y: y, width: 600, height: CGFloat(rows) * 30), in: parent, label: label,
            incomplete: incomplete)
    }

    /// Cells are 200 points wide. `nil` leaves one blank.
    @discardableResult
    mutating func row(_ values: [String?], y: CGFloat, from column: Int = 0, in table: Int,
                      incomplete: Bool = false, incompleteCell: Int? = nil) -> Int {
        let row = add("AXRow", CGRect(x: 100, y: y, width: 600, height: 30), in: table, incomplete: incomplete)
        for (index, value) in values.enumerated() {
            let x = 100 + CGFloat(index + column) * 200
            let cell = add("AXCell", CGRect(x: x, y: y, width: 200, height: 30), in: row, incomplete: incompleteCell == index)
            if let value { text(value, y: y + 5, x: x, width: 180, in: cell) }
        }
        return row
    }

    func passage(_ goal: String = "") throws -> VisiblePassage {
        try .extract(from: WindowReport(appName: "Synthetic", windowTitle: "Synthetic window", elements: elements,
                                        truncated: truncated), goal: goal)
    }
}

private let story = "The harbor library opened a second reading room in May."

private func only(_ text: String, partial: Bool = true) -> VisiblePassage {
    VisiblePassage(text: text, isWeb: true, partial: partial)
}

@Suite struct PassageOmissionTests {
    @Test func inArticleExampleTableIsReadableButSidebarsRemainExcluded() throws {
        var page = Page()
        page.truncated = true
        let main = page.add("AXGroup", CGRect(x: 50, y: 100, width: 900, height: 690), subrole: "AXLandmarkMain")
        let example = page.add("AXGroup", CGRect(x: 60, y: 140, width: 880, height: 125), in: main,
                               subrole: "AXLandmarkComplementary")
        let table = page.table(y: 160, rows: 2, in: example)
        page.row(["Date", "Artist", "Room"], y: 160, in: table)
        page.row(["5 May", "Low Tide", "Cellar"], y: 190, in: table)
        let aside = page.add("AXGroup", CGRect(x: 710, y: 320, width: 230, height: 180), in: main,
                             subrole: "AXLandmarkComplementary")
        page.text("Low Tide subscriber offers.", y: 340, x: 720, width: 210, in: aside)
        #expect(try page.passage("Low Tide") == only("Date | Artist | Room\n\n5 May | Low Tide | Cellar"))
    }

    // MARK: Sensitive names that scrolled away

    /// The first row is above the page and the rest are on it.
    private func scrolled(_ head: [String?], _ rows: [[String?]] = [["ada", "maple otter"]]) -> Page {
        var page = Page()
        page.text(story, y: 500)
        let table = page.table(y: 40, rows: rows.count + 1)
        page.row(head, y: 40, in: table)
        for (index, cells) in rows.enumerated() { page.row(cells, y: 120 + CGFloat(index) * 30, in: table) }
        return page
    }

    @Test(arguments: ["Password", "Recovery code", "API key", "PIN", "Security code", "Parola"])
    func aScrolledColumnNameStillCoversItsColumn(_ name: String) throws {
        #expect(try scrolled(["User", name], [["ada", "maple otter"], ["bo", "lantern"]]).passage() == only(story))
    }

    @Test func anOrdinaryColumnNameDoesNot() throws {
        #expect(try scrolled(["Plan", "Price"], [["Harbor", "$10"]]).passage("harbor plan").text.contains("Harbor | $10"))
    }

    @Test func aColumnNameCountsHoweverItIsMade() throws {
        // Split across runs.
        var split = scrolled(["User", "Recovery"])
        let name = try #require(split.elements.first { $0.value == "Recovery" })
        split = Page()
        split.text(story, y: 500)
        let table = split.table(y: 40)
        let head = split.row(["User", nil], y: 40, in: table)
        let cell = try #require(split.elements.last { $0.role == "AXCell" && $0.parentID == head })
        split.text(name.value, y: 45, x: 300, width: 70, in: cell.id)
        split.text("code", y: 45, x: 374, width: 40, in: cell.id)
        split.row(["ada", "maple otter"], y: 120, in: table)
        #expect(try split.passage() == only(story))

        // A sort button, an icon, and a name squeezed to a strip at the edge.
        for (role, height) in [("AXButton", 18), ("AXImage", 18), ("AXStaticText", 1)] as [(String, CGFloat)] {
            var page = Page()
            page.text(story, y: 500)
            let table = page.table(y: 40)
            let head = page.row(["User", nil], y: 40, in: table)
            let cell = try #require(page.elements.last { $0.role == "AXCell" && $0.parentID == head })
            page.add(role, CGRect(x: 300, y: 99, width: 100, height: height), in: cell.id, label: "Password")
            page.row(["ada", "maple otter"], y: 120, in: table)
            #expect(try page.passage() == only(story), "\(role)")
        }
    }

    @Test func aRedactedColumnNameIsNotTrusted() throws {
        var page = Page()
        page.text(story, y: 500)
        let table = page.table(y: 40)
        let head = page.row(["User", nil], y: 40, in: table)
        page.add("AXStaticText", CGRect(x: 300, y: 45, width: 180, height: 18), in: head + 3, value: "[withheld]", redacted: true)
        page.row(["ada", "maple otter"], y: 120, in: table)
        #expect(try page.passage() == only(story))
    }

    @Test func groupedNamesTitlesAndCaptionsCount() throws {
        // The second row of names, below a spanning one.
        var grouped = Page()
        grouped.text(story, y: 500)
        var table = grouped.table(y: 10, rows: 5)
        grouped.row(["Account"], y: 10, in: table)
        grouped.row(["Password", "User"], y: 40, in: table)
        grouped.row(["maple otter", "ada"], y: 120, in: table)
        #expect(try grouped.passage() == only(story))

        // New names halfway down.
        var later = Page()
        later.text(story, y: 500)
        table = later.table(y: 10, rows: 5)
        later.row(["User", "Region"], y: 10, in: table)
        later.row(["User", "Password"], y: 40, in: table)
        later.row(["ada", "maple otter"], y: 120, in: table)
        #expect(try later.passage() == only(story))

        var captioned = Page()
        captioned.text(story, y: 500)
        table = captioned.table(y: 10, rows: 5)
        captioned.text("Recovery codes", y: 10, in: table)
        captioned.row(["First", "Second"], y: 120, in: table)
        captioned.row(["maple", "otter"], y: 150, in: table)
        #expect(try captioned.passage() == only(story))

        var labelled = Page()
        labelled.text(story, y: 500)
        table = labelled.table(y: 120, label: "Recovery codes")
        labelled.row(["maple", "otter"], y: 120, in: table)
        #expect(try labelled.passage() == only(story))
    }

    @Test func namesInATableOfTheirOwnCoverTheNextTable() throws {
        var page = Page()
        page.text(story, y: 500)
        let names = page.table(y: 40, rows: 1)
        page.row(["User", "Password"], y: 40, in: names)
        let values = page.table(y: 120)
        page.row(["ada", "maple otter"], y: 120, in: values)
        page.row(["bo", "lantern"], y: 150, in: values)
        #expect(try page.passage() == only(story))
    }

    @Test func anOuterTablesColumnCoversATableInside() throws {
        var page = Page()
        page.text(story, y: 500)
        let outer = page.table(y: 40)
        page.row(["User", "Password"], y: 40, in: outer)
        let row = page.row(["ada", nil], y: 120, in: outer)
        let inner = page.table(y: 120, in: try #require(page.elements.last { $0.parentID == row }).id)
        page.row(["maple", "otter"], y: 120, in: inner)
        #expect(try page.passage() == only(story))
    }

    @Test(arguments: [["Rack", nil], [nil]] as [[String?]])
    func aTableUsedForLayoutDoesNotHideTheOneInside(_ cells: [String?]) throws {
        var page = Page()
        let outer = page.table(y: 120)
        let row = page.row(cells, y: 120, in: outer)
        let inner = page.table(y: 120, in: try #require(page.elements.last { $0.parentID == row }).id)
        page.row(["Plan", "Price"], y: 120, in: inner)
        page.row(["Harbor", "$10"], y: 150, in: inner)
        #expect(try page.passage() == only("Plan | Price\n\nHarbor | $10", partial: cells.count > 1))
    }

    @Test func aSensitiveRowNameLosesOnlyItsRow() throws {
        var page = Page()
        let table = page.table(y: 120, rows: 4)
        page.row(["Setting", "Value"], y: 120, in: table)
        page.row(["Region", "North"], y: 150, in: table)
        page.row(["Password", "maple otter"], y: 180, in: table)
        page.row(["Language", "Turkish"], y: 210, in: table)
        #expect(try page.passage() == only("Setting | Value\n\nRegion | North\n\nLanguage | Turkish"))
    }

    @Test(arguments: [CGFloat(18), 1])
    func aScrolledLabelStillCoversItsValues(_ height: CGFloat) throws {
        var page = Page()
        page.text("Recovery codes", y: 60, width: 120, height: height)
        page.text("maple otter lantern", y: 120, width: 200)
        page.text("birch heron candle", y: 150, width: 200)
        page.text(story, y: 400)
        #expect(try page.passage() == only(story))
    }

    @Test func aScrolledLabelInPiecesOrAsAHeadingCounts() throws {
        var pieces = Page()
        pieces.text("Recovery", y: 60, width: 70)
        pieces.text("code", y: 60, x: 174, width: 40)
        pieces.text("maple otter lantern", y: 120, width: 200)
        pieces.text(story, y: 400)
        #expect(try pieces.passage() == only(story))

        var heading = Page()
        heading.heading("Recovery codes", y: 40)
        heading.text("Keep these somewhere safe.", y: 70)
        heading.text("maple otter lantern", y: 120, width: 200)
        heading.text("birch heron candle", y: 150, width: 200)
        heading.heading("Opening hours", y: 300)
        heading.text(story, y: 340)
        #expect(try heading.passage() == only("Opening hours\n\n\(story)"))
    }

    @Test func aScrolledLabelCoversATableOfValues() throws {
        var page = Page()
        page.text("Recovery codes", y: 80, width: 120)
        let table = page.table(y: 120)
        page.row(["maple", "otter"], y: 120, in: table)
        page.row(["birch", "heron"], y: 150, in: table)
        page.text(story, y: 400)
        #expect(try page.passage() == only(story))
    }

    @Test func aSentenceAboutACodeCoversTheCode() throws {
        var page = Page()
        page.text("Use this verification code to finish signing in.", y: 60)
        page.text("482 913", y: 120, width: 80)
        page.text(story, y: 200)
        #expect(try page.passage() == only(story))
    }

    @Test func aNameOnTheTextItselfCounts() throws {
        var page = Page()
        page.add("AXStaticText", CGRect(x: 100, y: 200, width: 200, height: 18), label: "Password", value: "maple otter")
        page.text(story, y: 300)
        #expect(try page.passage() == only(story))
    }

    @Test func labelsStopAtTheNextHeadingOrBreak() throws {
        var page = Page()
        page.text("Password", y: 40, width: 80)
        page.heading("Harbor plan", y: 120)
        page.text("$10 a month", y: 160)
        page.text("Recovery code", y: 300, width: 120)
        page.text("maple otter lantern", y: 330, width: 200)
        page.text("Island plan", y: 500)
        #expect(try page.passage() == only("Harbor plan\n\n$10 a month\n\nIsland plan"))
    }

    // MARK: Columns

    @Test func spannedAndMismatchedRowsAreLeftOut() throws {
        var page = Page()
        let table = page.table(y: 120, rows: 7)
        page.row(["City", "Day", "Price"], y: 120, in: table)
        page.row(["Lisbon", "Monday", "$14"], y: 150, in: table)
        page.row(["Tuesday", "$9"], y: 180, from: 1, in: table)  // “Lisbon” spans two rows.
        page.row(["$7"], y: 210, from: 2, in: table)
        page.row(["Porto", "Friday", "$8", "New"], y: 240, in: table)
        page.row(["Faro", "Sunday", "$6"], y: 270, in: table)
        #expect(try page.passage() == only("City | Day | Price\n\nLisbon | Monday | $14\n\nFaro | Sunday | $6"))
    }

    @Test func cellsUnderTheWrongNamesAreLeftOut() throws {
        var page = Page()
        let table = page.table(y: 120)
        page.row(["City", "Day"], y: 120, in: table)
        page.row(["Monday", "$14"], y: 150, from: 1, in: table)
        page.row(["Faro", "Sunday"], y: 180, in: table)
        #expect(try page.passage() == only("City | Day\n\nFaro | Sunday"))
    }

    @Test func spannedRowsAreFoundWhenTheNamesAreOffScreen() throws {
        var page = scrolled(["City", "Day", "Price"], [["Lisbon", "Monday", "$14"], ["Tuesday", "$9"]])
        page.elements.removeAll { $0.value == story }
        #expect(try page.passage() == only("Lisbon | Monday | $14"))
    }

    /// A partial read elsewhere says nothing about a cell that was read and is blank.
    @Test(arguments: [false, true]) func blankCellsKeepTheirPlace(_ truncated: Bool) throws {
        var page = Page()
        page.truncated = truncated
        let table = page.table(y: 120, rows: 4)
        page.row([nil, "Harbor", "Island"], y: 120, in: table)
        page.row(["Price", nil, "$20"], y: 150, in: table)
        page.row(["Storage", "50 GB", nil], y: 180, in: table)
        let text = "| Harbor | Island\n\nPrice | | $20\n\nStorage | 50 GB |"
        #expect(try page.passage() == only(text, partial: truncated))
    }

    @Test func aFullWidthTitleRowStays() throws {
        var page = Page()
        let table = page.table(y: 120)
        let title = page.add("AXRow", CGRect(x: 100, y: 120, width: 600, height: 30), in: table)
        let cell = page.add("AXCell", CGRect(x: 100, y: 120, width: 600, height: 30), in: title)
        page.text("Ferry prices for the first spring season in June", y: 125, in: cell)
        page.row(["City", "Price"], y: 150, in: table)
        page.row(["Faro", "$6"], y: 180, in: table)
        #expect(try page.passage() == only("Ferry prices for the first spring season in June\n\nCity | Price\n\nFaro | $6", partial: false))
    }

    // MARK: Unread cells

    @Test func aRowMissingACellOrItsTextIsLeftOut() throws {
        var page = Page()
        let table = page.table(y: 120, rows: 5)
        page.row(["Plan", "Offline"], y: 120, in: table)
        page.row(["Harbor", nil], y: 150, in: table, incompleteCell: 1)
        page.row(["Island", "included"], y: 180, in: table, incompleteCell: 1)  // “not” is missing.
        page.row(["Lagoon", "Included"], y: 210, in: table, incomplete: true)
        page.row(["Marina", "Included"], y: 240, in: table)
        #expect(try page.passage() == only("Plan | Offline\n\nMarina | Included"))
    }

    @Test func anEmptiedWrapperInACellLosesTheRow() throws {
        var page = Page()
        let table = page.table(y: 120)
        page.row(["Plan", "Offline"], y: 120, in: table)
        let row = page.row(["Harbor", nil], y: 150, in: table)
        let cell = try #require(page.elements.last { $0.parentID == row }).id
        page.group(y: 155, x: 300, width: 24, in: cell, incomplete: true)
        page.text("included", y: 155, x: 330, width: 60, in: cell)
        page.row(["Marina", "Included"], y: 180, in: table)
        #expect(try page.passage() == only("Plan | Offline\n\nMarina | Included"))
    }

    @Test(arguments: ["table", "head", "head cell", "sort button"])
    func aTableWithUnreadNamesOrRowsIsLeftOut(_ missing: String) throws {
        var page = Page()
        page.text(story, y: 500)
        let table = page.table(y: 40, incomplete: missing == "table")
        let head = page.row(["User", missing == "sort button" ? nil : "Region"], y: 40, in: table,
                            incomplete: missing == "head", incompleteCell: missing == "head cell" ? 1 : nil)
        if missing == "sort button" {
            page.add("AXButton", CGRect(x: 300, y: 45, width: 90, height: 18),
                     in: try #require(page.elements.last { $0.parentID == head }).id, incomplete: true)
        }
        page.row(["ada", "maple otter"], y: 120, in: table)
        #expect(try page.passage() == only(story))
    }

    @Test func aTableIsKeptWhenOnlyItsSurroundingsAreUnread() throws {
        var page = Page(incomplete: true)
        page.truncated = true
        page.group(y: 100, x: 800, width: 200, height: 700, incomplete: true)
        let table = page.table(y: 120)
        page.row(["Date", "Event"], y: 120, in: table)
        page.row(["24 March", nil], y: 150, in: table)
        #expect(try page.passage() == only("Date | Event\n\n24 March |"))
    }

    /// A browser inside an app: the host was cut short, the page in it was not.
    @Test func aCompletePageInsideAnUnfinishedHostIsCopiedWhole() throws {
        let body = "On 4 October 2026, the kelp cooperative recorded 51 kilograms of dried kelp per rack on its "
            + "windward side and 27 kilograms of dried kelp per rack on its leeward side."
        var host = Page(incomplete: true)
        host.truncated = true
        host.group(y: 100, width: 80, height: 700, incomplete: true)
        host.text("Password", y: 120, width: 60)
        let inner = host.add("AXWebArea", CGRect(x: 90, y: 110, width: 900, height: 680), label: "Lamplight Gazette")
        host.heading("Windward racks lead", y: 120, in: inner)
        host.text(body, y: 160, height: 60, in: inner)
        let table = host.table(y: 260, in: inner)
        host.row(["Rack", "Side"], y: 260, in: table)
        host.row(["Seven", nil], y: 290, in: table)
        host.text("Warden passcode", y: 400, width: 120, in: inner)
        let report = WindowReport(appName: "Synthetic", windowTitle: "Host", elements: host.elements, truncated: true)
        let page = try #require(report.readingPages.first { $0.title == "Lamplight Gazette" })
        let passage = try VisiblePassage.extract(from: try report.readingPage(page), goal: "")
        #expect(passage == only("Windward racks lead\n\n\(body)\n\nRack | Side\n\nSeven |"))
    }

    // MARK: Unread words

    /// “Visits did [not] rise this year.” with the word unread, in each place the gap can be reported.
    @Test(arguments: ["paragraph", "wrapper", "unplaced wrapper", "empty wrapper", "clipped wrapper", "text", "partly read span"])
    func anUnreadWordLosesItsSentence(_ gap: String) throws {
        var page = Page()
        page.truncated = true
        page.text(story, y: 120)
        let paragraph = page.group(y: 200, width: 220, incomplete: gap == "paragraph")
        page.text("Visits did", y: 200, width: 80, in: paragraph)
        switch gap {
        case "wrapper": page.group(y: 200, x: 184, width: 24, in: paragraph, incomplete: true)
        case "unplaced wrapper": page.add("AXGroup", nil, in: paragraph, incomplete: true)
        case "empty wrapper": page.add("AXGroup", CGRect(x: 184, y: 200, width: 0, height: 0), in: paragraph, incomplete: true)
        case "clipped wrapper": page.group(y: 200, x: 184, width: 1, in: paragraph, incomplete: true)
        case "text": page.text("", y: 200, x: 184, width: 24, in: paragraph)
        case "partly read span":
            let span = page.group(y: 200, x: 184, width: 24, in: paragraph, incomplete: true)
            page.text("in", y: 200, x: 184, width: 12, in: span)
        default: break
        }
        page.text("rise this year.", y: 200, x: 212, width: 108, in: paragraph)
        page.text("The building opens at nine.", y: 300)
        #expect(try page.passage() == only("\(story)\n\nThe building opens at nine."))
    }

    @Test func aGapAtEitherEndOfASentenceCounts() throws {
        var page = Page()
        page.text(story, y: 120)
        page.group(y: 200, width: 24, incomplete: true)
        page.text("Everyone agreed to the plan.", y: 200, x: 128, width: 200)
        page.text("The plan was approved", y: 300, width: 160)
        page.group(y: 300, x: 264, width: 60, incomplete: true)
        // The paragraph says that something is missing but not where.
        let paragraph = page.group(y: 400, incomplete: true)
        page.text("Ferries run every day.", y: 400, in: paragraph)
        #expect(try page.passage() == only(story))
    }

    @Test func aGapBetweenColumnsLosesTheLine() throws {
        var page = Page()
        page.text(story, y: 120)
        page.text("Battery life", y: 200, width: 90)
        page.group(y: 200, x: 300, width: 60, incomplete: true)
        page.text("18 hours", y: 200, x: 500, width: 80)
        #expect(try page.passage() == only(story))
    }

    @Test func anUnreadHeadingIsLeftOut() throws {
        var page = Page()
        page.heading("Ferries are cancelled", y: 120, incomplete: true)
        page.add("AXHeading", CGRect(x: 100, y: 200, width: 600, height: 24), label: "Ferries are", value: "2",
                 incomplete: true)
        page.text(story, y: 300)
        #expect(try page.passage() == only(story))
    }

    @Test func aPageMissingSomeSectionsKeepsItsWholeBlocks() throws {
        var page = Page(incomplete: true)
        page.truncated = true
        page.heading("Opening hours", y: 120)
        page.text(story, y: 160)
        page.text("The building does", y: 220, width: 140)  // Its other half may be unread.
        let paragraph = page.group(y: 280)
        page.text("Visits to the", y: 280, width: 90, in: paragraph)
        page.text("island rose.", y: 280, x: 194, width: 90, in: paragraph)
        page.group(y: 340, height: 300, incomplete: true)
        page.text("Winds will ease by Thursday.", y: 660)
        #expect(try page.passage() == only(
            "Opening hours\n\n\(story)\n\nVisits to the island rose.\n\nWinds will ease by Thursday."))
    }

    @Test func wordsAroundAnUnreadSpotInAContainerAreNotJoined() throws {
        var page = Page(incomplete: true)
        page.text(story, y: 120)
        page.text("Visits did", y: 200, width: 80)
        page.text("rise this year.", y: 200, x: 184, width: 108)
        page.text("The building opens at nine.", y: 300)
        #expect(try page.passage() == only("\(story)\n\nThe building opens at nine."))
    }

    @Test func gapsThatAreScrolledAwayAreIgnored() throws {
        var page = Page()
        page.group(y: 1200, incomplete: true)
        page.add("AXGroup", CGRect(x: 100, y: 800, width: 600, height: 1), incomplete: true)
        page.text(story, y: 120)
        #expect(try page.passage() == only(story, partial: false))
    }

    @Test func nothingUsableNextToAGapIsAnIncompleteRead() {
        var page = Page()
        let paragraph = page.group(y: 200, incomplete: true)
        page.text("Visits did rise.", y: 200, in: paragraph)
        #expect(throws: VisiblePassageError.incomplete) { try page.passage() }
    }

    // MARK: Through the reader

    private struct Tree: TreeSource {
        var nodes: [Int: NodeReading<Int>]
        func read(_ node: Int) -> NodeReading<Int> { nodes[node] ?? .unreadable }
    }

    private func node(_ role: String, _ frame: CGRect, _ value: String = "", _ children: [Int] = []) -> NodeReading<Int> {
        var raw = RawElement(role: role)
        raw.value = value
        raw.frame = frame
        return .element(raw, children: children, selectedChildren: [], omittedChildren: false)
    }

    /// “Visits did not rise.” above a second paragraph, with `lost` never answering.
    private func read(losing lost: Int?, limits: ReadLimits = ReadLimits()) throws -> VisiblePassage {
        let full = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func line(_ x: CGFloat, _ width: CGFloat, _ y: CGFloat = 100) -> CGRect { CGRect(x: x, y: y, width: width, height: 18) }
        var tree = Tree(nodes: [
            0: node("AXWindow", full, "", [1]),
            1: node("AXWebArea", full, "", [2, 7]),
            2: node("AXGroup", line(100, 200), "", [3, 4, 6]),
            3: node("AXStaticText", line(100, 80), "Visits did"),
            4: node("AXGroup", line(184, 24), "", [5]),
            5: node("AXStaticText", line(184, 24), "not"),
            6: node("AXStaticText", line(212, 60), "rise."),
            7: node("AXGroup", line(100, 600, 200), "", [8]),
            8: node("AXStaticText", line(100, 600, 200), story),
        ])
        if let lost { tree.nodes[lost] = .timedOut }
        let result = Traversal.run(root: 0, source: tree, limits: limits, shouldStop: { false })
        return try .extract(from: WindowReport(appName: "Synthetic", windowTitle: "Harbor", elements: result.elements,
                                               truncated: result.truncated), goal: "")
    }

    @Test func theReaderMarksWhatItCouldNotRead() throws {
        #expect(try read(losing: nil) == only("Visits did not rise.\n\n\(story)", partial: false))
        for lost in 3...6 { #expect(try read(losing: lost) == only(story), "\(lost)") }
        // The word is the last to be read, and the limit stops just before it.
        #expect(try read(losing: nil, limits: ReadLimits(maxVisited: 8)) == only(story))
    }
}
