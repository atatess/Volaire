import Foundation
import Testing
@testable import VolaireAX

struct DiscoveryTests {
    private func control(_ label: String, value: String = "0", role: String = "AXCheckBox",
                         verbs: [WindowVerb] = [.toggle], eligible: Bool = true) -> WindowTarget {
        WindowTarget(id: UUID(), app: "Atlas", window: "Study", label: label, role: role,
                     value: value, verbs: verbs, allowsSequence: eligible)
    }

    private func frame(_ targets: [WindowTarget], partial: Bool = false,
                       disabled: String? = nil, selected: [WindowTarget] = []) -> WorkspaceFrame {
        var rows = (targets + selected).enumerated().map { i, t in
            ObservedElement(id: i, role: t.role, label: t.label, value: t.value, enabled: true, actions: ["AXPress"])
        }
        if let disabled {
            rows.append(ObservedElement(id: rows.count, role: "AXCheckBox", label: disabled,
                                        value: "0", enabled: false, actions: []))
        }
        let window = WindowReport(appName: "Atlas", windowTitle: "Study", elements: rows, truncated: partial)
        return WorkspaceFrame(windows: [window], targets: targets, selectedRadios: selected)
    }

    @Test func commandNames() throws {
        let wanted = try DiscoveryGoal(label: "Grid", intent: .turnOn)
        for input in ["Turn on Grid.", "turn ON “Grid” in Atlas", "  Turn on \"Grid\". "] {
            #expect(try DiscoveryGoal.parse(input, app: "Atlas") == wanted)
        }
        for input in ["Find ", "Find Grid in Mail", "Turn on Grid, then select Tab", "Don't select Map",
                      "Select Ma\u{200B}p", "Turn on Truncated…", "Turn off Map and Grid", "Find a\nb"] {
            #expect(throws: (any Error).self) { try DiscoveryGoal.parse(input, app: "Atlas") }
        }
    }

    @Test func neverAuthorizeAmbiguousOrIneligibleControls() throws {
        let goal = try DiscoveryGoal.parse("Find Grid")
        let pane = control("Layout")
        for bad in [control("Publish", role: "AXButton", verbs: [.press]), control("Active", value: "1"),
                    control("Unknown", value: "2"), control("Private", eligible: false), control("Grid")] {
            #expect(throws: (any Error).self) { try DiscoveryPlan(goal: goal, candidates: [bad], in: frame([bad])) }
        }
        for bad in [frame([pane], partial: true), frame([pane], disabled: "LAYOUT"), frame([pane, control("Grid")])] {
            #expect(throws: (any Error).self) { try DiscoveryPlan(goal: goal, candidates: [pane], in: bad) }
        }
        let many = (0...7).map { control("Pane \($0)") }
        #expect(throws: (any Error).self) { try DiscoveryPlan(goal: goal, candidates: many, in: frame(many)) }
    }

    @Test func currentViewChoosesTheAction() throws {
        let options = [control("Layout"), control("Style", role: "AXDisclosureTriangle", verbs: [.press])]
        let plan = try DiscoveryPlan(goal: .parse("Turn off Grid"), candidates: options, in: frame(options))
        let on = control("Grid", value: "1")
        let off = control("Grid")
        let panel = control("Layout", value: "1")
        let middle = frame([panel, options[1], control("Grid color")])
        guard case let .advance(next) = try plan.next(in: middle, tried: 1),
              case let .change(change) = try plan.next(in: frame([panel, on]), tried: 1),
              case let .complete(satisfied) = try plan.next(in: frame([panel, off]), tried: 1),
              case .exhausted = try plan.next(in: middle, tried: 2)
        else { Issue.record("Expected a new decision from each read"); return }
        #expect(next.target == options[1] && next.verb == .press)
        #expect(change.target == on && change.verb == .toggle)
        #expect(satisfied == off)
        for bad in [frame([on], disabled: "grid"), frame([control("Grid", role: "AXButton", verbs: [.press])]),
                    frame([control("Grid", value: "2")]), frame([on], partial: true),
                    frame([control("Grid", eligible: false)]), frame([on, control("Ｇｒｉｄ")])] {
            #expect(throws: (any Error).self) { try plan.next(in: bad, tried: 1) }
        }
    }

    @Test func selectedRadioIsAlreadySatisfied() throws {
        let panel = control("Layout")
        let selected = control("Dark", value: "1", role: "AXRadioButton", verbs: [])
        let plan = try DiscoveryPlan(goal: .parse("Select Dark"), candidates: [panel], in: frame([panel]))
        guard case .complete(selected) = try plan.next(in: frame([], selected: [selected]), tried: 1)
        else { Issue.record("Refused to recognize an existing selection"); return }
    }
}
