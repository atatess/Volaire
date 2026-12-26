import Testing
@testable import VolaireAX

struct PageTopicTests {
    private static let mars = """
        Orbit and Rotation

        As Mars orbits the Sun, it completes one rotation every 24.6 hours, which is very similar to one day on Earth (23.9 hours).
        """

    private func matches(_ goal: String, _ text: String) throws -> Bool {
        try PageTopic(goal).matches(VisiblePassage(text: text, isWeb: true, partial: false))
    }

    // MARK: Requests

    @Test(arguments: ["", "  \n ", "?!", "“”"])
    func emptyRequestsAreRefused(_ goal: String) {
        #expect(throws: PageTopicError.empty) { try PageTopic(goal) }
    }

    @Test(arguments: [
        "find anything but the ferry", "Don’t show the ferry", "ferry prices without tax", "not the obelisks",
        "the plan that isn't refundable", "Cancel the ferry search", "no ferry",
    ])
    func negatedRequestsAreRefused(_ goal: String) {
        #expect(throws: PageTopicError.negated) { try PageTopic(goal) }
    }

    @Test(arguments: [
        "ferry or tram times", "find the ferry then the tram", "find the ferry and compare the trams",
        "Find ferries; trams", "Find the ferry prices. Compare the trams.", "find \"The Obelisks",
    ])
    func ambiguousRequestsAreRefused(_ goal: String) {
        #expect(throws: PageTopicError.ambiguous) { try PageTopic(goal) }
    }

    @Test(arguments: [
        "find it", "this page", "Show me the key details", "the", "compare", "compare prices", "Find the price in dollars",
        "Compare hours", "table 3", "2026", "\"the\"", "'page'", "the latest information on this website", "in hours",
    ])
    func genericRequestsAreRefused(_ goal: String) {
        #expect(throws: PageTopicError.generic) { try PageTopic(goal) }
    }

    @Test func unreadableOrVeryLongRequestsAreRefused() {
        #expect(throws: (any Error).self) { try PageTopic("ferry \u{202E}prices") }
        #expect(throws: (any Error).self) { try PageTopic(String(repeating: "ferry ", count: 100)) }
    }

    // MARK: Topics

    @Test(arguments: [
        "find the shipping deadline", "Shipping deadline", "Please show me when the shipping deadline is",
        "What is the shipping deadline on this page?", "Find Shipping Deadlines".lowercased(), "SHIPPING DEADLINE",
        "find the paragraph about the shipping deadline",
    ])
    func naturalWordingsFindTheSameSentence(_ goal: String) throws {
        #expect(try matches(goal, "Holiday orders\n\nThe shipping deadline is noon on 12 December."))
        #expect(try matches(goal, "Shipping deadline\n\nOrders placed before noon on Friday arrive in time."))
        #expect(try matches(goal, "Shipping deadline\n\n12 December"))
        #expect(try matches(goal, "Shipping deadline: 12 December"))
        #expect(try !matches(goal, "Shipping is free on every order over the limit."))
        #expect(try !matches(goal, "The deadline for applications is noon on Friday."))
    }

    @Test func wordsScatteredThroughAParagraphAreNotATopic() throws {
        #expect(try !matches("shipping deadline", """
            Shipping is free on all orders. Returns take a week. Gift cards never expire. The visa deadline is on Friday.
            """))
        #expect(try !matches("shipping deadline", "Shipping is free on all orders.\n\nThe visa deadline is on Friday."))
    }

    @Test(arguments: [
        "Shipping deadline", "Overview\n\nShipping deadline\n\nReturns", "What is the shipping deadline?",
        "Home | Shipping deadline | Returns", "3. Shipping deadline", "Shipping deadline for orders....12", "Overview\nShipping deadline\nReturns",
        "In this article: ordering, shipping deadline and returns.",
        // The last entry of a list doesn't head the paragraph after it.
        "Ordering\n\nReturns\n\nShipping deadline\n\nOur shop opened on the harbor in the spring of 1987.",
        "Contents\n\nShipping deadline\n\nOur shop opened on the harbor in the spring of 1987.",
        "Contents\n\nOrdering\n\nShipping deadline\n\nOur shop opened on the harbor in the spring of 1987.",
        "Shipping deadline extended\n\n12 December",
    ])
    func namingATopicIsNotEvidence(_ text: String) throws {
        #expect(try !matches("find the shipping deadline", text))
    }

    @Test func aFootnotedSentenceIsStillASentence() throws {
        #expect(try matches("shipping deadline", "The shipping deadline is noon on Friday.[2]"))
    }

    @Test func onlyWebPassagesMatch() throws {
        let text = "The shipping deadline is noon on Friday."
        #expect(try !PageTopic("shipping deadline").matches(VisiblePassage(text: text, isWeb: false, partial: false)))
        #expect(try PageTopic("shipping deadline").matches(VisiblePassage(text: text, isWeb: true, partial: true)))
    }

    @Test func onlyPluralsAreInterchangeable() throws {
        #expect(try matches("library branches", "Every library branch opens at nine."))
        #expect(try matches("ferry", "Two ferries leave from the harbor each hour."))
        #expect(try !matches("parking permits", "The park permits dogs on weekday mornings."))
        #expect(try !matches("glider planes", "The glider plans are kept in the archive."))
        #expect(try !matches("news archive", "The new archive opens to visitors in spring."))
    }

    // MARK: Names and quotes

    @Test(arguments: ["The Obelisks", "Find The Obelisks", "“The Obelisks”", "show me 'The Obelisks'"])
    func aShortNameIsMatchedExactly(_ goal: String) throws {
        #expect(try matches(goal, "Date | Event | Venue\n\n24 March | The Obelisks | West Wing"))
        #expect(try matches(goal, "On Friday The Obelisks play their only show of the year."))
        #expect(try !matches(goal, "Date | Event | Venue\n\n24 March | Obelisks of Aswan | West Wing"))
        #expect(try !matches(goal, "The tall obelisks were carved from a single stone."))
        #expect(try !matches(goal, "The Obelisks"))
        #expect(try !matches(goal, "Home | The Obelisks | Tickets"))
        #expect(try !matches(goal, "The Obelisks\n\n5 min read"))
    }

    @Test func namesKeepWordsThatAreGenericElsewhere() throws {
        #expect(try matches("ferries to New York", "Ferries to New York leave twice a day."))
        #expect(try !matches("ferries to New York", "The new ferries to York leave twice a day."))
        #expect(try matches("find St. Louis ferries", "Ferries to St. Louis leave daily at noon."))
        #expect(try matches("Find Key West ferries", "Key West ferries leave twice a day."))
        #expect(try !matches("Find Key West ferries", "The west ferries leave twice a day."))
    }

    @Test func capitalsSeparateNamesFromFunctionWords() throws {
        #expect(try matches("US tariffs", "The US raised its tariffs in spring."))
        #expect(try !matches("US tariffs", "They told us the tariffs rose in spring."))
        #expect(try matches("find \"The Who\"", "In 1969 The Who played the whole album."))
        #expect(try !matches("find \"The Who\"", "He is the who and the why of it."))
    }

    @Test func quotedPhrasesStayTogetherAndMayHoldNegations() throws {
        #expect(try matches("find \"do not disturb\"", "Hang the do not disturb sign on the door."))
        #expect(try !matches("find \"quiet harbor\"", "The harbor is quiet in winter."))
        #expect(try matches("find \"quiet harbor\" fees", "Fees at the quiet harbor rose in spring."))
        #expect(try !matches("find \"quiet harbor\" fees", "Boats like the quiet harbor in winter."))
    }

    // MARK: Numbers and units

    @Test func amountsNeedTheirWholeValueAndUnit() throws {
        #expect(try matches("the 24.6 hour rotation", "One rotation takes 24.6 hours on average."))
        #expect(try !matches("the 24 hour rotation", "One rotation takes 24.6 hours on average."))
        #expect(try !matches("the 24.6 minute rotation", "One rotation takes 24.6 hours on average."))
        #expect(try matches("10km race", "The race covers 10 kilometers of coast."))
        #expect(try matches("$1,500 grant", "Each grant is worth 1500 dollars."))
        #expect(try !matches("$3 lamp", "The lamp was rebuilt for $3 million."))
        #expect(try !matches("-5 degrees frost", "Frost forms at 5 degrees on the hill."))
        #expect(try !matches("5G coverage", "Coverage needs 5 g of paint."))
        #expect(try matches("5G coverage", "The island has 5G coverage in summer."))
    }

    @Test func aPlainNumberStaysBesideItsWord() throws {
        #expect(try matches("Chapter 3 tides", "Chapter 3 explains how tides form."))
        #expect(try !matches("Chapter 3 tides", "Chapter 4 explains how the 3 tides form."))
        #expect(try matches("harbor budget 2026", "The harbor budget for 2026 was approved."))
    }

    @Test func aRequestedUnitMustMeasureSomething() throws {
        #expect(try matches("find rotation in hours", "One rotation takes 24.6 hours on average."))
        #expect(try matches("find rotation in hours", "One rotation takes 24.6h on average."))
        #expect(try !matches("find rotation in hours", "The rotation takes hours to observe."))
        #expect(try !matches("find rotation in hours", "Rotation\n\nThe axis tilts by 25 degrees."))
        #expect(try matches("ferry fares in pounds", "Ferry fares start at £4 each way."))
    }

    // MARK: Comparisons

    @Test(arguments: ["Compare rotation in hours", "Show a comparison of rotation in hours", "compare the rotation"])
    func aComparisonNeedsTwoFigures(_ goal: String) throws {
        #expect(try matches(goal, Self.mars))
        #expect(try !matches(goal, "Orbit and Rotation"))
        #expect(try !matches(goal, "Size and Distance\n\nOrbit and Rotation\n\nMoons\n\nSurface"))
        #expect(try !matches(goal, "One rotation takes 24.6 hours."))
        #expect(try !matches(goal, "One rotation takes 24.6 hours. That is 24.6 hours of rotation."))
        #expect(try !matches(goal, "Rotation was measured in 1659 and again in 1666."))
        #expect(try !matches(goal, "The tour takes 24.6 hours or 23.9 hours by boat."))
    }

    @Test func aComparisonInAnotherUnitIsNotTheOneAskedFor() throws {
        let text = "The axis of rotation is tilted 25 degrees, close to the 23.4 degrees of Earth."
        #expect(try !matches("Compare rotation in hours", text))
        #expect(try matches("Compare rotation in degrees", text))
    }

    @Test func aHeadingNamesTheFiguresBelowIt() throws {
        let text = "Ferry prices\n\nA return ticket costs $14.\n\nHowever, residents pay $6."
        #expect(try matches("Compare the ferry prices", text))
        #expect(try !matches("Compare the ferry prices", "Ferry prices\n\nA return ticket costs $14.\n\nTram prices\n\nA ride costs $6."))
    }

    @Test func namedSidesMustBothBeDiscussed() throws {
        #expect(try matches("Compare kelp and coral growth", "Kelp growth is fast, while coral adds little each year."))
        #expect(try !matches("Compare kelp and coral growth", "Kelp and coral growth\n\nKelp adds 40 cm a day and 10 cm at night."))
        #expect(try !matches("kelp vs coral", "Kelp vs coral"))
    }

    @Test func tablesAreReadByRowAndColumn() throws {
        let table = "Planet | Rotation (hours) | Tilt (degrees)\n\nMars | 24.6 | 25\n\nEarth | 23.9 | 23.4"
        #expect(try matches("Compare rotation in hours", table))
        #expect(try matches("Compare Mars and Earth rotation", table))
        #expect(try matches("Mars rotation", table))
        #expect(try !matches("Compare rotation in degrees", table))
        #expect(try !matches("Compare Mars and Venus rotation", table))
        #expect(try !matches("Compare rotation in hours", "Planet | Rotation (hours)\n\nMars | 24.6"))
        #expect(try matches("Compare rotation in hours", "Measure | Mars | Earth\n\nRotation | 24.6 hours | 23.9 hours"))
    }

    // MARK: Ranking

    @Test(arguments: ["Copy the attendance figures", "Copy attendance numbers", "Summarize attendance",
                      "Rewrite attendance", "Condense attendance", "Shorten attendance briefly",
                      "Paraphrase attendance in 20 words", "Summarize attendance in one sentence"])
    func taskWordingIsNotPartOfTheTopic(_ query: String) throws {
        #expect(try matches(query, "Attendance rose to 4,200 visitors in 2025, up from 3,100 a year earlier."))
        #expect(try !matches(query, "Orders for 20 books were placed in March."))
    }

    @Test func numericTopicStillNeedsEvidence() throws {
        #expect(try !matches("Copy the attendance figures", "Attendance was far better than expected."))
        #expect(try !matches("Copy the “attendance figures”", "Attendance rose to 3,000 visitors."))
    }

    @Test func requestedUnitAndHeadingOutrankAnUnrelatedNumber() throws {
        let topic = try PageTopic("Turbine rotation in hours")
        let time = topic.score("One cycle of the turbine takes 12 hours.", under: "Rotation")
        #expect(time > topic.score("The turbine axis of rotation leans by 28 degrees."))
        #expect(try matches("Copy the orchard harvest results", "The orchard harvest was 80 tonnes."))
        #expect(try !matches("Copy the orchard harvest results", "An orchard grew nearby."))
    }

    @Test func scoresRankEvidenceAboveMentions() throws {
        let topic = try PageTopic("Compare rotation in hours")
        let evidence = topic.score("One rotation takes 24.6 hours, close to 23.9 hours on Earth.")
        let mention = topic.score("Orbit and Rotation")
        #expect(evidence > mention && mention > 0)
        #expect(topic.score("Opening hours") == 0)
        #expect(topic.score("The tour takes 24.6 hours or 23.9 hours.") == 0)
        #expect(topic.score("") == 0)
    }

    @Test func partOfATopicScoresLessAndGenericWordsScoreNothing() throws {
        let topic = try PageTopic("find the shipping deadline date")
        #expect(topic.score("Shipping deadline date") > topic.score("Shipping deadline"))
        #expect(topic.score("Shipping deadline") > topic.score("Shipping"))
        #expect(topic.score("Shipping") > 0)
        #expect(topic.score("Date") == 0)
    }
}
