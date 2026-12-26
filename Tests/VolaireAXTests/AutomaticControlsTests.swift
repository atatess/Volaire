import Foundation
import Testing
@testable import VolaireAX

struct AutomaticControlsTests {
    private func control(_ label: String, app: String = "Canvas", role: String = "AXCheckBox",
                         value: String = "0", navigation: Bool = false, eligible: Bool = true) -> WindowTarget {
        let verb: WindowVerb = switch role {
        case "AXCheckBox": .toggle
        case "AXRadioButton": .select
        case "AXTextField": .replace
        default: .press
        }
        return WindowTarget(id: UUID(), app: app, window: "Local document", label: label, role: role,
                            value: value, verbs: [verb], allowsAutomatic: eligible, navigationRadio: navigation)
    }

    private func read(_ targets: [WindowTarget], partial: Bool = false, extra: [ObservedElement] = []) -> WorkspaceFrame {
        let windows = Dictionary(grouping: targets, by: \.app).map { app, controls in
            let rows = controls.enumerated().map { i, target in
                ObservedElement(id: i, role: target.role, label: target.label, value: target.value,
                                enabled: true, actions: [])
            }
            return WindowReport(appName: app, windowTitle: "Local document", elements: rows + extra, truncated: partial)
        }
        return WorkspaceFrame(windows: windows, targets: targets)
    }

    @Test(arguments: [true, false])
    func rankGoalAbovePosition(hosted: Bool) throws {
        let primary = control("Show Iron options")
        let tab = control("Iron", role: "AXRadioButton", navigation: true)
        let rows = [control("Show Sand options"), control("Iron contrast"),
                    control("Send Iron usage reports"), control("Show Iron diagnostics"),
                    control("Show Iron advanced", eligible: false), primary, tab]
        let offered = try AutomaticControls.propose(.discover, goal: "Find Iron grid", in: read(rows), hosted: hosted)
        #expect(offered == [tab])
        #expect(try AutomaticControls.propose(.discover, goal: "Find Iron grid",
                                               in: read(Array(rows.dropLast())), hosted: hosted) == [primary])
    }

    @Test func noHintUsesOnlyNavigationAndClosedSections() throws {
        let section = control("Details", role: "AXDisclosureTriangle")
        let tab = control("Tools", role: "AXRadioButton", navigation: true)
        let rows = [control("Airplane mode"), control("Graphite", role: "AXRadioButton"), tab, section,
                    control("Show navigator"), control("Publish", role: "AXButton"),
                    control("Already open", role: "AXDisclosureTriangle", value: "1")]
        #expect(try AutomaticControls.propose(.discover, goal: "Find Grid", in: read(rows), hosted: false) == [tab])
        #expect(try AutomaticControls.propose(.discover, goal: "Find Grid", in: read([section])) == [section])
        #expect(throws: (any Error).self) {
            try AutomaticControls.propose(.sequence, goal: "Turn on Grid", in: read(rows))
        }
    }

    @Test func windowScopeAndPartialViews() throws {
        let a = control("Tools", role: "AXDisclosureTriangle")
        let b = control("Tools", app: "Studio", role: "AXDisclosureTriangle")
        let frame = read([a, b])
        #expect(try AutomaticControls.propose(.discover, goal: "Find Grid in Studio", in: frame) == [b])
        for goal in ["Find Grid", "Find Grid in Studios", "Find Grid in Canvas and Studio"] {
            #expect(throws: (any Error).self) { try AutomaticControls.propose(.discover, goal: goal, in: frame) }
        }
        #expect(throws: (any Error).self) {
            try AutomaticControls.propose(.discover, goal: "Find Grid", in: read([a], partial: true))
        }
    }

    @Test func aDisabledTwinStillMakesTheChoiceAmbiguous() {
        let twin = ObservedElement(id: 90, role: "AXButton", label: "  GRID ", value: "", enabled: false, actions: [])
        #expect(throws: (any Error).self) {
            try AutomaticControls.propose(.sequence, goal: "Display grid", in: read([control("Grid")], extra: [twin]))
        }
    }

    @Test func fieldsAndButtonsNeedTheFullNameAndKeepValuesLocal() throws {
        let title = control("Page title", role: "AXTextField", value: "Local contents")
        let button = control("Rename page", role: "AXButton")
        let frame = read([button, title, control("Other page", role: "AXTextField")])
        let goal = "Replace Page title with Sunset"
        let offered = try AutomaticControls.propose(.single, goal: goal, in: frame)
        #expect(offered == [title])
        let body = try WindowPrompt(goal: goal, targets: offered, evidence: "", progress: []).text
        for local in ["Local contents", "Local document", "Rename page", "Other page"] { #expect(!body.contains(local)) }
        #expect(throws: (any Error).self) { try AutomaticControls.propose(.single, goal: "Rename", in: frame) }
    }

    @Test func ambiguousAndSensitiveLabelsStayOut() throws {
        let grid = control("Grid")
        let frame = read([control("Grid\u{200B} details"), control("Send Grid"), control("Grid…"),
                          control("Grid owner@example.org"), control("Upload Grid"), control("Grid history", eligible: false), grid])
        #expect(try AutomaticControls.propose(.sequence, goal: "Show grid", in: frame) == [grid])
        #expect(throws: (any Error).self) { try AutomaticControls.propose(.sequence, goal: "Don't show Grid", in: frame) }
    }

    @Test func boundUnhintedNavigationAndRefuseTooManyRelevantHits() throws {
        let sections = (0..<15).map { control("Group \($0)", role: "AXDisclosureTriangle") }
        let frame = read(sections)
        for hosted in [true, false] {
            let result = try AutomaticControls.propose(.discover, goal: "Find Grid", in: frame, hosted: hosted)
            #expect(result == Array(sections.prefix(hosted ? 12 : 7)))
            #expect(throws: (any Error).self) {
                try AutomaticControls.propose(.discover, goal: "Find Group grid", in: frame, hosted: hosted)
            }
        }
    }
    @Test(arguments: ["Find Grid", "Turn off Grid", "Turn on Grid"])
    func aDisplaySwitchCannotRevealItself(goal: String) throws {
        #expect(throws: (any Error).self) {
            try AutomaticControls.propose(.discover, goal: goal, in: read([control("Show Grid")]))
        }
        let options = control("Show Grid options")
        #expect(try AutomaticControls.propose(.discover, goal: goal, in: read([options])) == [options])
    }

    @Test func qualifiedAppNamesAndFillerCannotLeakUnrelatedControls() throws {
        let exact = control("Grid")
        let rows = [control("Canvas size"), control("I like sand"), control("Use smart quotes"),
                    control("Grid opacity"), control("Grid opacity"), exact]
        let result = try AutomaticControls.propose(.sequence, goal: "I want to use the grid in Canvas", in: read(rows))
        #expect(result == [exact])
        let tab = control("Canvas size", role: "AXRadioButton", navigation: true)
        let other = control("Tools", role: "AXRadioButton", navigation: true)
        #expect(try AutomaticControls.propose(.discover, goal: "Find Start in Canvas", in: read([tab, other])) == [tab, other])
    }

    @Test func localFindCannotNavigateThroughItsDestination() throws {
        for goal in ["Find the Grid", "Find Grid?", "Where is Grid in Canvas?", "Could you find the Grid?"] {
            #expect(try DiscoveryGoal.parse(goal, app: "Canvas").label == "Grid")
        }
        for goal in ["Find Grid under Advanced", "Find and turn on Grid"] {
            #expect(throws: (any Error).self) { try DiscoveryGoal.parse(goal) }
        }
    }
    @Test func appNameInsideFullControlLabel() throws {
        let grid = control("Canvas grid")
        let add = control("Add Canvas", role: "AXButton")
        let frame = read([control("Grid"), grid, add])
        #expect(try AutomaticControls.propose(.sequence, goal: "Please turn on the Canvas grid", in: frame) == [grid])
        #expect(try AutomaticControls.propose(.single, goal: "Press Add Canvas", in: frame) == [add])
        #expect(DiscoveryGoal.asksToFind("Find Enable guides"))
        #expect(DiscoveryGoal.asksToFind("Find Check spelling"))
        #expect(!DiscoveryGoal.asksToFind("Find Grid and turn it on"))
    }
    @Test func passiveGroupCanRepeatItsOnlyChildLabel() throws {
        let target = control("Show guides")
        func report(_ parent: Int?, actions: [String] = [], extra: Bool = false) -> WorkspaceFrame {
            var rows = [
                ObservedElement(id: 0, role: "AXGroup", label: target.label, value: "", enabled: false, actions: actions),
                ObservedElement(id: 1, role: target.role, label: target.label, value: "0", enabled: true,
                                actions: ["AXPress"], parentID: parent)
            ]
            if extra {
                rows.append(ObservedElement(id: 2, role: "AXStaticText", label: "Else", value: "", enabled: false,
                                            actions: [], parentID: 0))
            }
            return WorkspaceFrame(windows: [WindowReport(appName: target.app, windowTitle: target.window,
                                                         elements: rows, truncated: false)], targets: [target])
        }
        #expect(try AutomaticControls.propose(.sequence, goal: "Display guides", in: report(0)) == [target])
        for bad in [report(nil), report(0, actions: ["AXPress"]), report(0, extra: true)] {
            #expect(throws: (any Error).self) {
                try AutomaticControls.propose(.sequence, goal: "Display guides", in: bad)
            }
        }
    }
}
