import Foundation
import Testing
import VolaireCore

/// Long sentences that state two values with the same unit.
@Suite struct ComparisonDraftTests {
    private func draft(_ source: String, pins: Set<String> = []) throws -> Snapshot {
        let start = Snapshot(document: UUID(), controls: Practice.initial)
        let plan = try ExtractiveSlide.proposal(source: source, before: start, pins: pins)
        // Applying each edit also enforces every field's own limit.
        return try plan.edits.reduce(start) { try $0.applying($1) }
    }

    private let title = "Windward racks out-yield leeward racks at Quillan Strand"
    private let longComparison = "After 11 months, bean seed kept in sealed jars in the cellar reached 90 percent germination, compared with 49 percent for seed from paper envelopes in the garden shed."

    @Test func bothGroupsSurviveTheSlideLimit() throws {
        let slide = try draft("Storage comparison\n\n" + longComparison)
        #expect(slide.value("title") == "Germination after 11 months")
        #expect(slide.value("metric") == "90% vs 49%")
        #expect(slide.value("detail") == "Bean seed kept in sealed jars in the cellar reached 90% vs. 49% for seed from paper envelopes in the garden shed.")
        #expect(throws: Failure.pinned("Title")) { try draft(longComparison, pins: ["title"]) }
        #expect(throws: ExtractiveSlide.Issue.qualifiedClaim) {
            try draft(longComparison + " However, the results are provisional.")
        }
        let tooLong = longComparison.replacingOccurrences(of: "garden shed", with: "unheated building on the other side of the garden")
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) { try draft(tooLong) }
    }

    @Test func keepsOtherSubjectsAndTheirQualifiers() throws {
        let slide = try draft("Over 24 weeks, drivers who took the early class reported 75% satisfaction, compared to 50% for those enrolled in the evening course.")
        #expect(slide.value("title") == "Satisfaction over 24 weeks")
        #expect(slide.value("detail").hasSuffix("50% for those enrolled in the evening course."))
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft(longComparison.replacingOccurrences(of: "germination", with: "higher"))
        }
    }
    private let yields = "On 6 September 2026, the fictional Quillan Strand kelp cooperative recorded 58 kilograms of dried kelp per rack on its windward side and 29 kilograms of dried kelp per rack on its leeward side."

    @Test(arguments: ["", "\n\nWindward racks also finished drying 6 hours sooner than leeward racks."])
    func statesTheUnitOnceAndCreditsTheRecorder(_ extra: String) throws {
        let slide = try draft(title + "\n\n" + yields + extra)
        #expect(slide.value("title") == title)
        #expect(slide.value("metric") == "58 vs 29")
        #expect(slide.value("detail") == "Recorded on 6 September 2026: 58 kilograms of dried kelp per rack on its windward side and 29 on its leeward side.")
        #expect(slide.value("credit") == "Recorded by the fictional Quillan Strand kelp cooperative")
        #expect(slide.value("layout") == "split")
    }

    @Test(arguments: [
        // The unit alone makes room, so the sentence keeps its own subject and order.
        ("In 2025 the night clinic treated about 140 patients with minor injuries per week at its harbour site and nearly 95 patients with minor injuries per week at its hill site.",
         "In 2025 the night clinic treated about 140 patients with minor injuries per week at its harbour site and nearly 95 with minor injuries per week at its hill site.", nil as String?),
        ("The northern greenhouse used about 140 litres of rainwater per tray in June and the southern greenhouse used 95 litres of rainwater per tray in June.",
         "The northern greenhouse used about 140 litres of rainwater per tray in June and the southern greenhouse used 95 in June.", "about 140"),
        ("The old press printed 310 double-sided pages per minute, while the refurbished press in the annex printed 450 double-sided pages per minute.",
         "The old press printed 310 double-sided pages per minute, while the refurbished press in the annex printed 450.", "310 vs 450"),
        ("Borrowing rose from 41 illustrated books per household in the spring of 2024 to 58 illustrated books per household in the spring of 2025.",
         "Borrowing rose from 41 illustrated books per household in the spring of 2024 to 58 in the spring of 2025.", "41 → 58"),
        ("The ferry carried 62% of commuters between the islands on weekdays in winter and 47% of commuters between the islands on weekdays in summer.",
         "The ferry carried 62% of commuters between the islands on weekdays in winter and 47% between the islands on weekdays in summer.", nil),
        ("The library lent 3 million printed books to members during the first year, compared with 2 million printed books to members in the second.",
         "The library lent 3 million printed books to members during the first year, compared with 2 million to members in the second.", "3 million"),
        ("Engineers saw 12 ms of added network delay per request over the northern route and 31 ms of added network delay per request over the southern one.",
         "Engineers saw 12 ms of added network delay per request over the northern route and 31 over the southern one.", "12 ms"),
    ])
    func dropsOnlyTheRepeatedUnit(_ source: String, _ detail: String, _ metric: String?) throws {
        guard detail.count <= 126, let metric else {
            #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) { try draft(source) }
            return
        }
        let slide = try draft(source)
        #expect(slide.value("detail") == detail)
        #expect(slide.value("metric") == metric)
        #expect(slide.value("credit") == "Original source unspecified")
        #expect(slide.value("layout") == "split")
    }

    @Test(arguments: [
        ("In September 2026 Harbor Transit reported an average of 14 late departures per route during the morning peak and only 6 late departures per route during the evening peak.",
         "Reported in September 2026: an average of 14 late departures per route during the morning peak and only 6 during the evening peak.", nil as String?),
        ("On Monday, 3 March 2025, the regional bird survey group counted about 340 nesting pairs per island along the eastern coast and at least 120 nesting pairs per island along the western coast.",
         "Counted on Monday, 3 March 2025: about 340 nesting pairs per island along the eastern coast and at least 120 along the western coast.", nil),
        ("On 3 March 2025, the regional bird survey group counted about 340 nesting pairs per island along the east coast and at least 120 nesting pairs per island along the west coast.",
         "Counted on 3 March 2025: about 340 nesting pairs per island along the east coast and at least 120 along the west coast.",
         "Counted by the regional bird survey group"),
        ("During the 2024 trial, the Ostby Institute of Acoustics measured 71 decibels of road noise per lane beside the old surface and 64 decibels of road noise per lane beside the new surface.",
         "", nil),
        ("In May 2024, Ostby Institute of Acoustics measured 71 decibels of steady road noise near the old surface and 64 decibels of steady road noise near the new surface.",
         "Measured in May 2024: 71 decibels of steady road noise near the old surface and 64 near the new surface.",
         "Measured by Ostby Institute of Acoustics"),
    ])
    func movesOnlyAStatedRecorder(_ source: String, _ detail: String, _ credit: String?) throws {
        guard let credit else {
            #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) { try draft(source) }
            return
        }
        let slide = try draft(source)
        #expect(slide.value("detail") == detail)
        #expect(slide.value("credit") == credit)
    }

    @Test func keepsTheSuppliedCreditBesideTheRecorder() throws {
        let sentence = "On 3 March 2025, the bird survey group counted 340 nesting pairs per island along the sheltered eastern coast and 120 nesting pairs per island along the western coast."
        #expect(try draft(sentence + "\nSource: Tern Weekly").value("credit") == "Source: Tern Weekly; counted by the bird survey group")
        // Neither name may be shortened or lost.
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft(sentence + "\nSource: Tern Weekly annual supplement on coastal habitats")
        }
    }

    @Test(arguments: [
        // Different units, or a different thing measured.
        ("58 kilograms of dried kelp per rack on its windward side", "29 kilograms of fresh kelp per rack on its leeward side"),
        ("58 kilograms of dried kelp per rack on its windward side", "29 kilograms of dried kelp per line on its leeward side"),
        ("58 kg of dried kelp per rack on its sunny windward side", "29 tonnes of dried kelp per rack on its shaded leeward side"),
        // The unit continues past the shared words.
        ("58 kilograms of dried kelp per rack on its windward side", "29 kilograms of dried kelp per rack or less on its leeward side"),
        // Three values, a part of a total, a negated value and a repeated label.
        ("58 kilograms of dried kelp per rack on its windward side, 41 kilograms of dried kelp per rack inland", "29 kilograms of dried kelp per rack on its leeward side"),
        ("58 kilograms of dried kelp per rack in total across both sides", "29 kilograms of dried kelp per rack on its leeward side"),
        ("58 kilograms of dried kelp per rack on its windward side", "not 29 kilograms of dried kelp per rack on its leeward side"),
        ("58 kilograms of dried kelp per rack on its windward side", "29 kilograms of dried kelp per rack on its windward side"),
        // A bare amount could be read as a total, and a year is not a value.
        ("$58 per rack of dried kelp from its many windward side customers", "$29 per rack of dried kelp from its many leeward side customers"),
        ("58 kilograms of dried kelp per rack on its windward side", "in 2025 kilograms of dried kelp per rack on its leeward side"),
    ])
    func refusesPairsThatDoNotAlign(_ first: String, _ second: String) {
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft("On 6 September 2026, the fictional Quillan Strand kelp cooperative recorded \(first) and \(second).")
        }
    }

    @Test func relatedValuesAreNotPresentedAsAlternatives() throws {
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft("The busy harbour clinic treated 58 patients with minor sporting injuries per week and later in the same period discharged 29 patients with minor sporting injuries per week, but not without delay.")
        }
    }

    @Test func aPairIsNeverCutInsideItsSecondLabel() {
        // The unit is shared, but a currency amount keeps its full wording.
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft("The covered market charged $58 per stall for each trading day on the busy waterfront and $29 per stall for each trading day on the quieter northern terraces.")
        }
    }

    @Test(arguments: [
        "the fictional Quillan Strand kelp cooperative produced",
        "the fictional Quillan Strand cooperative never recorded",
        "the fictional Quillan Strand cooperative may have recorded",
        "the fictional Quillan Strand cooperative wrongly recorded",
        "the fictional Quillan Strand council believes the cooperative recorded",
        "the harvest that the Quillan Strand cooperative recorded",
        "the harvest at the cooperative recorded last year was",
        "they and the rest of the kelp cooperative recorded",
        "according to rivals, the kelp cooperative recorded",
    ])
    func neverCreditsAnyoneTheSourceDoesNot(_ lead: String) {
        #expect(throws: ExtractiveSlide.Issue.sentenceTooLong) {
            try draft("On 6 September 2026, \(lead) 58 kilograms of dried kelp per rack on its windward side and 29 kilograms of dried kelp per rack on its leeward side.")
        }
    }

    @Test(arguments: [
        "However, the leeward scale was faulty and under-read by a third.",
        "Both values are provisional.",
        "Windward racks also finished drying 6 hours sooner. However, the leeward scale was faulty.",
        "The figures exclude spoiled kelp.",
    ])
    func neverOmitsACaveat(_ caveat: String) {
        #expect(throws: ExtractiveSlide.Issue.qualifiedClaim) { try draft(yields + " " + caveat) }
    }

    @Test func neverOmitsAnEarlierCaveat() {
        #expect(throws: ExtractiveSlide.Issue.qualifiedClaim) {
            try draft("All of these values are provisional. The ferry carried 62% of island commuters on weekdays in winter and 47% of island commuters on weekdays in the long summer holidays.")
        }
    }

    @Test func keepsACaveatThatFits() throws {
        let slide = try draft("The old press printed 310 double-sided pages per minute, while the refurbished annex press printed 450 double-sided pages per minute. Both are estimates.")
        #expect(slide.value("detail") == "The old press printed 310 double-sided pages per minute, while the refurbished annex press printed 450. Both are estimates.")
    }

    @Test func aSentenceThatAlreadyFitsIsUntouched() throws {
        let source = "The co-op recorded 58 kilograms per rack on one side and 29 kilograms per rack on the other."
        let slide = try draft(source)
        #expect(slide.value("detail") == source)
        #expect(slide.value("metric") == "58")
        #expect(slide.value("credit") == "Original source unspecified")
    }

    @Test(.timeLimit(.minutes(1))) func hostileTextStaysFast() {
        let word = String(repeating: "a", count: 1500)
        let dates = String(repeating: ",1a1a1a1a1a", count: 200)
        for source in ["The group counted 58 \(word)_ on one side and 29 \(word)_ on the other.",
                       "On x\(dates) the group; counted 58 terns on one side and 29 terns on the other."] {
            #expect(throws: ExtractiveSlide.Issue.self) { try draft(source) }
        }
    }

    @Test func pinnedFactsStillRejectTheDraft() {
        for (id, label) in [("metric", "Metric"), ("detail", "Detail"), ("credit", "Credit")] {
            #expect(throws: Failure.pinned(label)) { try draft(yields, pins: [id]) }
        }
    }
}
