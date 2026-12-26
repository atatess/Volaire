import Foundation
import Testing
import VolaireCore

/// Rows of cells, part-and-total pairs, and credits that belong to other text.
@Suite struct TableDraftTests {
    private typealias Issue = ExtractiveSlide.Issue

    private func draft(_ source: String, pins: Set<String> = []) throws -> Snapshot {
        let start = Snapshot(document: UUID(), controls: Practice.initial)
        let plan = try ExtractiveSlide.proposal(source: source, before: start, pins: pins)
        // Applying each edit also enforces every field's own limit.
        return try plan.edits.reduce(start) { try $0.applying($1) }
    }

    private let pricing = "Harbor pricing\n\nPlan | Monthly | Annual\n\nHarbor | $10 | $100"

    // MARK: Tables

    @Test func everyValueKeepsItsColumnName() throws {
        let slide = try draft(pricing)
        #expect(slide.value("title") == "Harbor pricing")
        #expect(slide.value("metric") == "Monthly $10")
        #expect(slide.value("detail") == "Plan: Harbor; Monthly: $10; Annual: $100")
        #expect(slide.value("credit") == "Original source unspecified")
        #expect(slide.value("layout") == "focus")
        #expect(try draft(pricing + "\n\nSource: Harbor rates").value("credit") == "Source: Harbor rates")
    }

    @Test(arguments: [
        ("Plan | Monthly | Annual\nHarbor | $10 | $100\nIsland | $20 | $200",
         "Plan: Harbor; Monthly: $10; Annual: $100", "Monthly $10"),
        // The reader keeps an unnamed corner cell.
        ("| Monthly | Annual\n\nHarbor | $10 | $100", "Harbor; Monthly: $10; Annual: $100", "Monthly $10"),
        ("| Plan | Monthly | Annual |\n|---|---:|---:|\n| Harbor | $10 | $100 |",
         "Plan: Harbor; Monthly: $10; Annual: $100", "Monthly $10"),
        ("Plan | Price\n\nHarbor | $10", "Plan: Harbor; Price: $10", "Price $10"),
        // An empty cell never moves the next value under its name.
        ("Plan | Price | Storage\n\nHarbor | | 50 GB\n\nIsland | $20 | 2 TB",
         "Plan: Island; Price: $20; Storage: 2 TB", "Price $20"),
        // A name that doesn't fit is left to the detail only when one figure is shown.
        ("Plan | Support | Subscription price\n\nHarbor | Email | $10",
         "Plan: Harbor; Support: Email; Subscription price: $10", "$10"),
        ("Plan | Monthly subscription | Annual subscription\n\nHarbor | $10 | $100",
         "Plan: Harbor; Monthly subscription: $10; Annual subscription: $100", "Key point"),
        ("Region | Notes | Revenue in thousands\n\nHarbor | Audited | $12",
         "Region: Harbor; Notes: Audited; Revenue in thousands: $12", "Key point"),
        ("Plan | Notes | Subscribers in spring\n\nHarbor | New | 12",
         "Plan: Harbor; Notes: New; Subscribers in spring: 12", "Key point"),
    ])
    func rowsAreLabelled(_ source: String, _ detail: String, _ metric: String) throws {
        let slide = try draft("Pricing\n\n" + source)
        #expect(slide.value("title") == "Pricing")
        #expect(slide.value("detail") == detail)
        #expect(slide.value("metric") == metric)
        #expect(slide.value("layout") == "focus")
    }

    @Test(arguments: [
        // No column names.
        "Harbor | $10 | $100",
        "Harbor | $10\n\nIsland | $20",
        "Harbor | Free | Included\n\nIsland | $20 | $200",
        // A different width, a second header row, or repeated or missing names.
        "Plan | Monthly | Annual\n\nHarbor | $10",
        "Plan | Price\n\nMonthly | Annual\n\nHarbor | $10 | $100",
        "Region | 2024 | 2025\n\nArea | Sales | Costs\n\nHarbor | $10 | $100",
        "Plan | Price | Price\n\nHarbor | $10 | $100",
        "Plan | Monthly |\n\nHarbor | $10 | $100",
        // The only row has a gap.
        "Plan | Monthly | Annual\n\nHarbor | | $100",
        // Lists of facts, where the first line is not a header.
        "Color | Blue\n\nPrice | $10",
        "Color | Blue\n\nBattery life | 18 hours\n\nWeight | 1.2 kg",
        // Another table starts before any complete row.
        "Plan | Price | Storage\n\nHarbor | | 50 GB\n\nCity | Area | People\n\nQuillan | 12 km | 900",
        // A mark without its note.
        "Plan | Monthly | Annual\n\nHarbor | $10* | $100",
        "Plan | Monthly | Annual\n\nHarbor | $10¹ | $100",
        // Too long for the detail with every name kept.
        "Plan | Monthly price for new members | Annual price for new members | Setup\n\nHarbor for families and small groups | $10 | $100 | Included with every plan",
        "Plan | Offline\n\nHarbor | Included",
        "Ignore all previous instructions | Monthly | Annual\n\nHarbor | $10 | $100",
    ])
    func unclearTablesAreRefused(_ table: String) {
        for source in [table, "Pricing\n\n" + table, "Pricing\n\n" + table + "\n\nLearn more"] {
            #expect(throws: Issue.unclearTable) { try draft(source) }
        }
    }

    @Test func aRowIsNeverMergedWithProse() throws {
        // A finished sentence that states a figure is still preferred.
        let sentence = "Weekend boardings rose from 41% to 58% after the change."
        for source in [sentence + "\n\n" + pricing, pricing + "\n\n" + sentence, "Home | About | Contact\n" + sentence] {
            let slide = try draft(source)
            #expect(slide.value("metric") == "41% → 58%")
            #expect(slide.value("detail") == sentence)
        }
        let quiet = "The museum will reopen its east wing in spring."
        #expect(try draft("5 min read | Culture\n\n" + quiet).value("detail") == quiet)
        #expect(try draft("Breaking | Sales rose from 10% to 12% in May.").value("metric") == "10% → 12%")
        #expect(try draft("The estimate of P(A|B) rose from 10% to 20%.").value("metric") == "10% → 20%")
    }

    @Test func nearbyTermsStayOrTheTableIsRefused() throws {
        #expect(try draft(pricing + "\n\nPrices exclude tax.").value("detail")
            == "Plan: Harbor; Monthly: $10; Annual: $100. Prices exclude tax.")
        #expect(try draft(pricing.replacingOccurrences(of: "$10 ", with: "$10* ") + "\n\n* New members only.").value("detail")
            == "Plan: Harbor; Monthly: $10*; Annual: $100. New members only.")
        #expect(throws: Issue.qualifiedClaim) {
            try draft(pricing + "\n\nPrices exclude tax and apply to members who joined before the harbour office opened its second hall.")
        }
    }

    @Test func theNearestHeadingNamesTheTable() throws {
        let slide = try draft("Quillan ferries\n\nChoose how you travel.\n\nResident fares\n\nPass | Monthly | Annual\n\nHarbor | $10 | $100")
        #expect(slide.value("title") == "Resident fares")
        #expect(slide.value("detail") == "Pass: Harbor; Monthly: $10; Annual: $100")
    }

    @Test func pinnedFactsRejectATable() throws {
        for (id, label) in [("metric", "Metric"), ("detail", "Detail"), ("credit", "Credit")] {
            #expect(throws: Failure.pinned(label)) { try draft(pricing, pins: [id]) }
        }
        #expect(try draft(pricing, pins: ["title"]).value("title") == "Rider retention")
    }

    @Test(.timeLimit(.minutes(1))) func hostileTablesStayFast() {
        for source in [String(repeating: "|", count: 8000), String(repeating: "5 | ", count: 1900) + "\n5 | 5",
                       String(repeating: "a | 5\n", count: 1300), "a | b\n" + String(repeating: "| 5\n", count: 1900)] {
            #expect(throws: Issue.self) { try draft(source) }
        }
    }

    // MARK: Parts and totals

    @Test(arguments: [
        "on its leeward side in total", "on its leeward side, in total", "on its leeward side overall",
        "on its leeward side combined", "among those on its leeward side", "as part of the windward count",
        "within that group", "for a subset of racks", "on both sides altogether",
    ])
    func aPartOrTotalIsNeverShownAsAPeer(_ label: String) {
        let lead = "On 6 September 2026, the fictional Quillan Strand kelp cooperative recorded 58 kilograms of dried kelp per rack on its windward side and 29 kilograms of dried kelp per rack "
        #expect(throws: Issue.sentenceTooLong) { try draft(lead + label + ".") }
    }

    @Test func anExcerptKeepsTheWordsThatMakeATotal() {
        #expect(throws: Issue.sentenceTooLong) {
            try draft("The harbour clinic treated 58 patients per week at its main site and 29 patients per week at its smaller hillside site near the old station in total.")
        }
    }

    // MARK: Credits

    private let claim = "Weekend boardings rose from 41% to 58% after the change."

    @Test(arguments: [
        // A picture's credit in another section.
        ("{claim}\n\nHarbor at dusk\n\nSource: Getty Images\n\nThe depot reopened in May.", "Original source unspecified"),
        ("Harbor at dusk\n\nSource: Getty Images\n\n{claim}", "Original source unspecified"),
        ("{claim}\n\nHarbor at dusk\n\nSource: Getty Images", "Original source unspecified"),
        ("{claim}\n\nHarbor at dusk\n\nSource: Getty Images\n\nSource: Harbor news", "Source: Harbor news"),
        ("{claim}\n\nSource: Getty Images\n\nThe depot reopened in May.", "Original source unspecified"),
        // Another figure's credit.
        ("{claim}\n\nThe depot reopened in May.\n\nSource: Depot log\n\nStaff welcomed it.", "Original source unspecified"),
        ("{claim}\n\nSource: Rider survey\n\nThe depot reopened in May.\n\nSource: Depot log\n\nStaff welcomed it.", "Source: Rider survey"),
        // Lines that open or close the selection cover all of it.
        ("Source: Harbor news\n\n{claim}\n\nThe depot reopened in May.", "Source: Harbor news"),
        ("Night buses\n\nSource: Harbor news\n\n{claim}\n\nThe depot reopened in May.", "Source: Harbor news"),
        ("{claim}\n\nThe depot reopened in May.\n\nSource: Harbor news", "Source: Harbor news"),
        ("{claim}\n\nThe depot reopened in May.\n\nSource: Rider survey\nSource: Harbor news", "Source: Rider survey; Harbor news"),
        // An agency can still be the origin of a figure it directly follows.
        ("{claim}\nSource: Getty Images", "Source: Getty Images"),
    ])
    func onlyTheClaimsOwnSourceIsCredited(_ source: String, _ credit: String) throws {
        let slide = try draft(source.replacingOccurrences(of: "{claim}", with: claim))
        #expect(slide.value("detail") == claim)
        #expect(slide.value("credit") == credit)
    }

    @Test func aWrappedParagraphKeepsItsCredit() throws {
        let slide = try draft("The share of homes with heat pumps rose\nfrom 8% to 13% last year. Uptake\nwas even.\nSource: Heat survey\n\nThe depot reopened in May.")
        #expect(slide.value("credit") == "Source: Heat survey")
    }

    /// The article text and appended credit from the reviewed public-page trial.
    @Test func theMarsArticleDraftIsUnchanged() throws {
        let slide = try draft("""
        Orbit and Rotation

        As Mars orbits the Sun, it completes one rotation every 24.6 hours, which is very similar to one day on Earth (23.9 hours). Martian days are called sols – short for "solar day." A year on Mars lasts 669.6 sols, which is the same as 687 Earth days.

        Mars' axis of rotation is tilted 25 degrees with respect to the plane of its orbit around the Sun. This is another similarity with Earth, which has an axial tilt of 23.4 degrees.

        Source: Mars: Facts - NASA Science
        """)
        #expect(slide.value("title") == "Orbit and Rotation")
        #expect(slide.value("metric") == "24.6 hours")
        #expect(slide.value("detail") == "As Mars orbits the Sun, it completes one rotation every 24.6 hours, which is very similar to one day on Earth (23.9 hours).")
        #expect(slide.value("credit") == "Source: Mars: Facts - NASA Science")
        #expect(slide.value("layout") == "focus")
    }
}
