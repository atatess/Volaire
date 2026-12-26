import Foundation
import Testing
@testable import VolaireAX

private func radio(_ app: String, _ label: String, _ value: String = "0", window: String = "Main",
                   verbs: [WindowVerb] = [.select]) -> WindowTarget {
    WindowTarget(id: UUID(), app: app, window: window, label: label, role: "AXRadioButton",
                 value: value, verbs: verbs)
}

private func box(_ app: String, _ label: String, _ value: String = "0", window: String = "Main",
                 verbs: [WindowVerb] = [.toggle]) -> WindowTarget {
    WindowTarget(id: UUID(), app: app, window: window, label: label, role: "AXCheckBox",
                 value: value, verbs: verbs)
}

private func select(_ target: WindowTarget) -> WindowDecision { .act(target.id, .select, "") }
private func toggle(_ target: WindowTarget) -> WindowDecision { .act(target.id, .toggle, "") }

@Test func directSequenceKeepsTheSpokenOrderAcrossApps() {
    let world = radio("Clock", "World Clock")
    let watch = radio("Clock", "Stopwatch")
    let hidden = box("Font Book", "Show filter bar", "0")
    let shown = box("Font Book", "Show filter bar", "1")

    #expect(DirectSequence.resolve(goal: "Switch to World Clock in Clock, then turn on Show filter bar in Font Book.",
                                   targets: [world, watch, hidden]) == [select(world), toggle(hidden)])
    #expect(DirectSequence.resolve(goal: "Turn off Show filter bar in Font Book, then switch to Stopwatch in Clock.",
                                   targets: [world, watch, shown]) == [toggle(shown), select(watch)])
}

@Test(arguments: [
    "turn on Grid", "Turn On grid.", "  TURN ON GRID  ", "turn on Grid in Atlas", "switch on Grid",
    "enable Grid", "check Grid", "show Grid"
])
func directSequenceTurnsAnUncheckedBoxOn(goal: String) {
    for value in ["0", "false"] {
        let grid = box("Atlas", "Grid", value)
        #expect(DirectSequence.resolve(goal: goal, targets: [grid]) == [toggle(grid)])
    }
    for value in ["1", "true", "2", "", "mixed"] {
        #expect(DirectSequence.resolve(goal: goal, targets: [box("Atlas", "Grid", value)]) == nil)
    }
}

@Test(arguments: ["turn off Grid", "switch off Grid", "disable Grid", "uncheck Grid", "hide Grid"])
func directSequenceTurnsACheckedBoxOff(goal: String) {
    for value in ["1", "true"] {
        let grid = box("Atlas", "Grid", value)
        #expect(DirectSequence.resolve(goal: goal, targets: [grid]) == [toggle(grid)])
    }
    for value in ["0", "false", "2", "", "mixed"] {
        #expect(DirectSequence.resolve(goal: goal, targets: [box("Atlas", "Grid", value)]) == nil)
    }
}

@Test(arguments: ["switch to Map", "select Map", "show Map in Atlas."])
func directSequenceSelectsOnlyAnUnselectedRadioButton(goal: String) {
    for value in ["0", "false"] {
        let map = radio("Atlas", "Map", value)
        #expect(DirectSequence.resolve(goal: goal, targets: [map]) == [select(map)])
    }
    for value in ["1", "true", "2", ""] {
        #expect(DirectSequence.resolve(goal: goal, targets: [radio("Atlas", "Map", value)]) == nil)
    }
}

@Test(arguments: [" then ", ", then ", " and then ", ", and then ", "; then ", ". Then "])
func directSequenceAcceptsExplicitOrdering(separator: String) {
    let map = radio("Atlas", "Map")
    let grid = box("Atlas", "Grid")
    #expect(DirectSequence.resolve(goal: "select Map" + separator + "turn on Grid", targets: [map, grid])
            == [select(map), toggle(grid)])
}

@Test(arguments: [
    "", "   ", ".", "Grid", "turn on", "turn Grid on", "toggle Grid", "press Grid",
    "turn on Gri", "turn on Grids", "turn on the Grid", "turn on Grid please", "please turn on Grid",
    "turn on Grid in Atl", "turn on Grid in Atlas now", "turn on Grid in Harbor", "turn on Grid?",
    "don't turn on Grid", "do not turn on Grid", "never show Grid", "turn on Grid but not Map",
    "if Map is open, turn on Grid", "turn on Grid if possible", "turn on Grid unless it is late",
    "turn on Grid and Ruler", "turn on Grid and turn on Ruler", "turn on Grid, turn on Ruler",
    "turn on Grid or turn on Ruler", "turn on Grid before turn on Ruler", "turn on Grid then",
    "turn on Grid, then Ruler", "turn on Grid then delete everything", "then turn on Grid",
    "turn on Grid. turn on Ruler", "turn on Grid then turn on Grid",
    "turn on Grid then turn off Grid", "switch to Grid", "select Grid", "turn on Map", "hide Map"
])
func directSequenceRefusesAnythingItCannotReadWhole(goal: String) {
    let targets = [box("Atlas", "Grid"), box("Atlas", "Ruler"), radio("Atlas", "Map")]
    #expect(DirectSequence.resolve(goal: goal, targets: targets) == nil)
}

@Test func directSequenceNeedsAnAppOnlyWhenTheLabelRepeats() {
    let atlas = box("Atlas", "Grid")
    let harbor = box("Harbor", "Grid")
    let targets = [atlas, harbor]
    #expect(DirectSequence.resolve(goal: "turn on Grid", targets: targets) == nil)
    #expect(DirectSequence.resolve(goal: "turn on Grid in harbor", targets: targets) == [toggle(harbor)])
    #expect(DirectSequence.resolve(goal: "turn on Grid in Atlas then turn on Grid in Harbor", targets: targets)
            == [toggle(atlas), toggle(harbor)])
    #expect(DirectSequence.resolve(goal: "turn on Grid in Atlas",
                                   targets: [atlas, box("Atlas", "Grid", window: "Other")]) == nil)
    // A same-named control the command cannot act on still makes the name ambiguous.
    #expect(DirectSequence.resolve(goal: "turn on Grid in Atlas",
                                   targets: [atlas, radio("Atlas", "Grid")]) == nil)
}

@Test func directSequenceReadsLabelsContainingGrammarWords() {
    let long = box("Atlas", "Save, then close")
    let inside = box("Atlas", "Zoom in Atlas")
    let negative = box("Atlas", "Do not disturb")
    #expect(DirectSequence.resolve(goal: "turn on Save, then close", targets: [long]) == [toggle(long)])
    #expect(DirectSequence.resolve(goal: "turn on Zoom in Atlas", targets: [inside]) == [toggle(inside)])
    #expect(DirectSequence.resolve(goal: "turn on Do not disturb", targets: [negative]) == [toggle(negative)])
}

@Test func directSequenceRefusesTwoReadingsOfTheSameWords() {
    let zoom = box("Atlas", "Zoom")
    let inside = box("Atlas", "Zoom in Atlas")
    #expect(DirectSequence.resolve(goal: "turn on Zoom in Atlas", targets: [zoom, inside]) == nil)

    let first = box("Atlas", "Grid")
    let second = box("Atlas", "Ruler")
    let joined = box("Atlas", "Grid then turn on Ruler", "1")
    // The second reading counts even though its control is already on.
    #expect(DirectSequence.resolve(goal: "turn on Grid then turn on Ruler", targets: [first, second, joined]) == nil)
}

@Test func directSequenceAllowsOneSelectionPerWindow() {
    let map = radio("Atlas", "Map")
    let list = radio("Atlas", "List")
    #expect(DirectSequence.resolve(goal: "select Map then select List", targets: [map, list]) == nil)

    let other = radio("Atlas", "List", window: "Other")
    #expect(DirectSequence.resolve(goal: "select Map then select List", targets: [map, other])
            == [select(map), select(other)])
}

@Test func directSequenceStopsAtEightSteps() {
    let boxes = (1...9).map { box("Atlas", "Layer \($0)") }
    func goal(_ count: Int) -> String {
        (1...count).map { "turn on Layer \($0)" }.joined(separator: " then ")
    }
    #expect(DirectSequence.resolve(goal: goal(8), targets: boxes) == boxes.prefix(8).map(toggle))
    #expect(DirectSequence.resolve(goal: goal(9), targets: boxes) == nil)
}

@Test func directSequenceIsAllOrNothing() {
    let grid = box("Atlas", "Grid")
    let done = box("Atlas", "Ruler", "1")
    #expect(DirectSequence.resolve(goal: "turn on Grid then turn on Ruler", targets: [grid, done]) == nil)
    #expect(DirectSequence.resolve(goal: "turn on Grid then turn on Compass", targets: [grid, done]) == nil)
}

@Test func directSequenceIgnoresUnnamedAndUnsupportedControls() {
    #expect(DirectSequence.resolve(goal: "turn on ", targets: [box("Atlas", "")]) == nil)
    #expect(DirectSequence.resolve(goal: "turn on AXCheckBox", targets: [box("Atlas", "")]) == nil)
    #expect(DirectSequence.resolve(goal: "turn on Grid", targets: []) == nil)
    #expect(DirectSequence.resolve(goal: "turn on Grid", targets: [box("Atlas", "Grid", verbs: [.press])]) == nil)
    #expect(DirectSequence.resolve(goal: "select Map", targets: [radio("Atlas", "Map", verbs: [.press])]) == nil)
    let button = WindowTarget(id: UUID(), app: "Atlas", window: "Main", label: "Grid", role: "AXButton",
                              value: "0", verbs: [.press, .toggle, .select])
    #expect(DirectSequence.resolve(goal: "turn on Grid", targets: [button]) == nil)
}

private func matched(_ changes: [WindowDecision], _ satisfied: [WindowTarget]) -> DirectSequence.Match {
    .matched(changes: changes, satisfied: satisfied)
}

@Test(arguments: ["switch to Map", "select Map", "show Map in Atlas."])
func directMatchCountsASelectedRadioButtonAsMet(goal: String) {
    for value in ["1", "true"] {
        for verbs: [WindowVerb] in [[], [.select]] {
            let map = radio("Atlas", "Map", value, verbs: verbs)
            #expect(DirectSequence.match(goal: goal, targets: [map]) == matched([], [map]))
            #expect(DirectSequence.resolve(goal: goal, targets: [map]) == nil)
        }
    }
}

@Test(arguments: [("turn on Grid", "1"), ("show Grid", "true"), ("enable Grid", "1"), ("turn off Grid", "0"),
                  ("hide Grid", "false"), ("uncheck Grid", "0")])
func directMatchCountsAnAbsoluteCheckboxStateAsMet(goal: String, value: String) {
    for verbs: [WindowVerb] in [[], [.toggle]] {
        let grid = box("Atlas", "Grid", value, verbs: verbs)
        #expect(DirectSequence.match(goal: goal, targets: [grid]) == matched([], [grid]))
        #expect(DirectSequence.resolve(goal: goal, targets: [grid]) == nil)
    }
}

@Test func directMatchResumesAPartlyFinishedSequence() {
    let map = radio("Atlas", "Map", "1", verbs: [])
    let grid = box("Atlas", "Grid", "1")
    let ruler = box("Atlas", "Ruler")
    let goal = "select Map, then turn on Grid, then turn on Ruler"
    #expect(DirectSequence.match(goal: goal, targets: [map, grid, ruler]) == matched([toggle(ruler)], [map, grid]))
    #expect(DirectSequence.resolve(goal: goal, targets: [map, grid, ruler]) == nil)

    let done = box("Atlas", "Ruler", "1")
    #expect(DirectSequence.match(goal: goal, targets: [map, grid, done]) == matched([], [map, grid, done]))
}

@Test(arguments: [
    "hide Map", "turn on Map", "turn off Grid then hide Map", "select Grid", "switch to Grid",
    "turn on Mixed", "turn off Mixed", "select Blank", "turn off Locked", "select Idle", "turn on Button",
    "turn on Grid then turn on Grid", "turn on Grid then turn off Grid",
    "select Map then select List", "select List then select Map"
])
func directMatchRefusesAControlItCannotUse(goal: String) {
    let targets = [
        radio("Atlas", "Map", "1", verbs: []), radio("Atlas", "List"), box("Atlas", "Grid", "1"),
        box("Atlas", "Mixed", "2"), radio("Atlas", "Blank", "", verbs: []), box("Atlas", "Locked", "1", verbs: []),
        radio("Atlas", "Idle", window: "Other", verbs: []),
        WindowTarget(id: UUID(), app: "Atlas", window: "Main", label: "Button", role: "AXButton",
                     value: "1", verbs: [.press])
    ]
    #expect(DirectSequence.match(goal: goal, targets: targets) == .refused)
}

@Test func directMatchRefusesTwoCandidatesEvenWhenOneIsMet() {
    let grid = box("Atlas", "Grid", "1")
    #expect(DirectSequence.match(goal: "turn on Grid", targets: [grid, box("Harbor", "Grid")]) == .refused)
    #expect(DirectSequence.match(goal: "turn on Grid in Atlas",
                                 targets: [grid, box("Atlas", "Grid", window: "Other")]) == .refused)
    // Names that review shows as the same are one name, though only one is spelled as typed.
    #expect(DirectSequence.match(goal: "turn on Grid", targets: [grid, box("Atlas", "Grid ")]) == .refused)

    let joined = box("Atlas", "Grid then turn on Ruler", "1")
    #expect(DirectSequence.match(goal: "turn on Grid then turn on Ruler",
                                 targets: [grid, box("Atlas", "Ruler"), joined]) == .refused)
}

@Test(arguments: [
    "turn on Grid then", "turn on Grid, then", "turn on Grid and then.", "turn on Grid,", "turn on Grid;",
    "turn on Grid, then Ruler", "turn on Grid then delete everything", "turn on Grid in Atlas then",
    "turn on Grid  then turn on Ruler", "turn on Grid\nthen turn on Ruler", "turn on Grid,then turn on Ruler",
    "turn on Grid then, turn on Ruler", "turn on Grid then turn on Compass",
    "turn on Grid then turn on Ruler please", "turn on Grid then turn on Ruler then"
])
func directMatchRefusesABrokenSequence(goal: String) {
    let targets = [box("Atlas", "Grid"), box("Atlas", "Ruler")]
    #expect(DirectSequence.match(goal: goal, targets: targets) == .refused)
}

@Test(arguments: [
    "", "   ", "Grid", "turn on", "toggle Grid", "turn on Compass", "turn on the Grid", "turn on Grids",
    "please turn on Grid", "turn on Grid please", "turn on Grid thence", "turn on Grid in Harbor",
    "don't turn on Grid", "if it is late, turn on Grid", "turn on Grid and turn on Ruler",
    "Make the window easier to read"
])
func directMatchLeavesOtherPhrasingUnread(goal: String) {
    let targets = [box("Atlas", "Grid"), box("Atlas", "Ruler")]
    #expect(DirectSequence.match(goal: goal, targets: targets) == .unread)
}

@Test func directMatchRefusesAnythingOverItsLimits() {
    let boxes = (1...9).map { box("Atlas", "Layer \($0)", "1") }
    func goal(_ count: Int) -> String {
        (1...count).map { "turn on Layer \($0)" }.joined(separator: " then ")
    }
    #expect(DirectSequence.match(goal: goal(8), targets: boxes) == matched([], Array(boxes.prefix(8))))
    #expect(DirectSequence.match(goal: goal(9), targets: boxes) == .refused)
    let long = "turn on Layer 1" + String(repeating: " ", count: 2000)
    #expect(DirectSequence.match(goal: long, targets: boxes) == .refused)
}

@Test func directMatchCountsStepsAlongEachReading() {
    let layers = (1...9).map { box("Atlas", "Layer \($0)") }
    let joined = box("Atlas", "Layer 1 then turn on Layer 2")
    let goal = (1...9).map { "turn on Layer \($0)" }.joined(separator: " then ")
    // Only the reading that takes the long label fits within eight steps.
    #expect(DirectSequence.match(goal: goal, targets: layers + [joined])
            == matched([toggle(joined)] + layers.dropFirst(2).map(toggle), []))
}

@Test func directMatchRefusesADeadEndBehindManyReadings() {
    let targets = [box("Atlas", "Grid"), box("Atlas", "Grid in Atlas")]
    let goal = Array(repeating: "turn on Grid in Atlas", count: 8).joined(separator: " then ")
    #expect(DirectSequence.match(goal: goal, targets: targets) == .refused)
    #expect(DirectSequence.match(goal: goal + " then stop", targets: targets) == .refused)
}

@Test(arguments: ["0", "1"])
func directMatchRefusesAControlClosedToSequences(value: String) {
    let grid = WindowTarget(id: UUID(), app: "Atlas", window: "Main", label: "Grid", role: "AXCheckBox",
                            value: value, verbs: [.toggle], allowsSequence: false)
    #expect(DirectSequence.match(goal: "turn on Grid", targets: [grid]) == .refused)
}

@Test func directionVetoDisambiguatesNamesAndSharedVerbs() {
    let grid = box("Paper", "Grid", "1")
    let ruler = box("Paper", "Ruler", "0")
    let other = box("Atlas", "Grid", "0")
    let lines = box("Paper", "Grid lines", "0")
    let shared = "Turn off Grid and Ruler"
    #expect(DirectSequence.contradicts(ruler, goal: shared, choices: [grid, ruler]))
    #expect(!DirectSequence.contradicts(grid, goal: shared, choices: [grid, ruler]))
    let both = "Please hide Grid in Paper and show Grid in Atlas"
    #expect(!DirectSequence.contradicts(grid, goal: both, choices: [grid, other]))
    #expect(!DirectSequence.contradicts(other, goal: both, choices: [grid, other]))
    let prefix = "Please turn on Grid lines and turn off Grid"
    #expect(!DirectSequence.contradicts(grid, goal: prefix, choices: [grid, lines]))
    #expect(!DirectSequence.contradicts(lines, goal: prefix, choices: [grid, lines]))
    #expect(!DirectSequence.contradicts(grid, goal: "Hide the Grid on the map", choices: [grid]))
}
