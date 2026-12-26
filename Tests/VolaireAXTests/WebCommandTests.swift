import CoreGraphics
import Foundation
import Testing
@testable import VolaireAX

struct WebCommandTests {
    private static let onScreen = CGRect(x: 40, y: 200, width: 120, height: 24)

    /// Ids 0 to 3 are the window, a browser toolbar, a scroll area and the web area.
    private func row(_ id: Int, _ role: String, _ label: String, value: String = "", parent: Int = 3,
                     enabled: Bool = true, subrole: String = "", selected: Bool = false, actions: [String] = ["AXPress"],
                     frame: CGRect? = onScreen, labelRedacted: Bool = false) -> ObservedElement {
        ObservedElement(id: id, role: role, label: label, value: value, enabled: enabled, actions: actions,
                        subrole: subrole, parentID: parent, selected: selected, frame: frame,
                        labelRedacted: labelRedacted)
    }

    private func page(_ rows: [ObservedElement], targets: [WindowTarget]? = nil, truncated: Bool = false,
                      missing: Bool = false, subrole: String = "AXStandardWindow", areaLabel: String = "Lab",
                      viewport: CGRect? = CGRect(x: 0, y: 100, width: 800, height: 500)) -> WorkspaceFrame {
        let base = [
            ObservedElement(id: 0, role: "AXWindow", label: "Lab", value: "", enabled: true, actions: [],
                            subrole: subrole, frame: CGRect(x: 0, y: 0, width: 800, height: 600)),
            row(1, "AXToolbar", "", parent: 0, actions: []),
            row(2, "AXScrollArea", "", parent: 0, actions: [], frame: viewport),
            row(3, "AXWebArea", areaLabel, parent: 2, actions: [], frame: CGRect(x: 0, y: -900, width: 800, height: 4000))
        ]
        let report = WindowReport(appName: "Safari", windowTitle: "Lab", elements: base + rows,
                                  truncated: truncated, webContentMissing: missing)
        return WorkspaceFrame(windows: [report], targets: targets ?? rows.compactMap(target))
    }

    /// What the driver offers: web controls are excluded from both automatic paths.
    private func target(_ row: ObservedElement) -> WindowTarget? {
        let verb: WindowVerb? = switch row.role {
        case "AXCheckBox": .toggle
        case "AXRadioButton": row.value == "0" ? .select : nil
        case "AXButton", "AXLink", "AXDisclosureTriangle", "AXPopUpButton": .press
        default: nil
        }
        guard let verb, row.enabled else { return nil }
        return WindowTarget(id: UUID(), app: "Safari", window: "Lab", label: row.label, role: row.role,
                            value: row.value, verbs: [verb], allowsSequence: false, allowsAutomatic: false)
    }

    private func refuses(_ goal: String, _ frame: WorkspaceFrame, _ problem: WebCommand.Problem,
                         _ location: SourceLocation = #_sourceLocation) {
        #expect(throws: problem, sourceLocation: location) { try WebCommand.resolve(goal: goal, in: frame) }
    }

    @Test(arguments: [
        ("Turn on Captions", "AXCheckBox", "Captions", "0", WindowVerb.toggle),
        ("turn off captions.", "AXCheckBox", "Captions", "1", .toggle),
        ("  Uncheck   Captions in Safari ", "AXCheckBox", "Captions", "true", .toggle),
        ("Select Compact", "AXRadioButton", "Compact", "0", .select),
        ("Press Next page", "AXButton", "Next page", "", .press),
        ("Press Details", "AXDisclosureTriangle", "Details", "0", .press),
        ("Open Terms and Conditions", "AXLink", "Terms and Conditions", "", .press),
        ("Click Release notes", "AXLink", "Release notes", "", .press)
    ])
    func matchesOneExactControl(goal: String, role: String, label: String, value: String, verb: WindowVerb) throws {
        let frame = page([row(10, role, label, value: value), row(11, "AXButton", "Other")])
        let decision = try WebCommand.resolve(goal: goal, in: frame)
        #expect(decision == .act(frame.targets[0].id, verb, ""))
        #expect(try WindowStep(decision, in: frame).target == frame.targets[0])
    }

    @Test func refusesNegatedCompoundAndUnreadGoals() {
        let frame = page([row(10, "AXButton", "Next"), row(11, "AXCheckBox", "Captions", value: "0"),
                          row(12, "AXButton", "Next and press Captions")])
        for goal in ["Don’t press Next", "Never press Next", "Press Next without Captions"] {
            refuses(goal, frame, .negated)
        }
        for goal in ["Press Next then turn on Captions", "Press Next, turn on Captions", "Press Next. Check Captions",
                     "Press Next and press Captions"] {
            refuses(goal, frame, .compound)
        }
        for goal in ["Next", "Maybe press Next", "Captions on", "Show Next", "press"] { refuses(goal, frame, .unread) }
        for goal in ["Press Nex", "Press Next now", "Press the Next", "Press Next in Chrome"] {
            refuses(goal, frame, .missing)
        }
        #expect(throws: (any Error).self) { try WebCommand.resolve(goal: "Press Ne\u{202E}xt", in: frame) }
        #expect(throws: (any Error).self) { try WebCommand.resolve(goal: "", in: frame) }
    }

    @Test(arguments: ["Delete", "Buy now", "Sign in", "Download", "Ｄｅｌｅｔｅ", "Show password"])
    func refusesRestrictedNames(label: String) {
        refuses("Press \(label)", page([row(10, "AXButton", label)]), .restricted)
    }

    @Test func refusesTwinsIncludingDisabledOnes() {
        let next = row(10, "AXButton", "Next")
        for twin in [row(11, "AXButton", " NEXT ", enabled: false), row(11, "AXLink", "Next"),
                     row(11, "AXHeading", "Next", actions: [])] {
            refuses("Press Next", page([next, twin]), .ambiguous)
        }
        refuses("Press Next in Safari", page([next, row(11, "AXButton", "Next in Safari")]), .ambiguous)
        refuses("Press Next.", page([next, row(11, "AXButton", "Next.")]), .ambiguous)
        let twice = target(next)!
        refuses("Press Next", page([next], targets: [twice, target(next)!]), .ambiguous)
        refuses("Press Next", page([next], targets: [twice, twice]), .ambiguous)
    }

    @Test func passiveTextAroundTheControlIsNotATwin() throws {
        let frame = page([row(10, "AXHeading", "Guide", actions: ["AXShowMenu"]), row(11, "AXLink", "Guide", parent: 10),
                          row(12, "AXImage", "Guide", parent: 11, actions: [])])
        #expect(try WebCommand.resolve(goal: "Open Guide", in: frame) == .act(frame.targets[0].id, .press, ""))
        let pressable = page([row(10, "AXGroup", "Guide"), row(11, "AXLink", "Guide", parent: 10)])
        refuses("Open Guide", pressable, .ambiguous)
    }

    @Test func browserControlsAreNeverChosen() throws {
        let reload = row(10, "AXButton", "Reload", parent: 1)
        refuses("Press Reload", page([reload]), .browserControl)
        refuses("Press Reload", page([reload, row(11, "AXButton", "Reload")]), .ambiguous)
        // A browser tab named like a link can't be what "open" refers to.
        let frame = page([row(10, "AXRadioButton", "Guide", value: "1", parent: 1), row(11, "AXLink", "Guide")])
        #expect(try WebCommand.resolve(goal: "Open Guide", in: frame) == .act(frame.targets[0].id, .press, ""))
    }

    @Test func refusesWrongVerbsAndRoles() {
        refuses("Turn on Next", page([row(10, "AXButton", "Next")]), .wrongVerb)
        refuses("Press Guide", page([row(10, "AXLink", "Guide")]), .wrongVerb)
        refuses("Press Captions", page([row(10, "AXCheckBox", "Captions", value: "0")]), .wrongVerb)
        refuses("Press Country", page([row(10, "AXPopUpButton", "Country")]), .wrongVerb)
        refuses("Press Welcome", page([row(10, "AXHeading", "Welcome", actions: [])]), .missing)
    }

    @Test func refusesMetUnknownAndStaleStates() {
        refuses("Turn on Captions", page([row(10, "AXCheckBox", "Captions", value: "1")]), .alreadySet)
        refuses("Turn off Captions", page([row(10, "AXCheckBox", "Captions", value: "0")]), .alreadySet)
        refuses("Select Compact", page([row(10, "AXRadioButton", "Compact", value: "1")]), .alreadySet)
        for value in ["2", "", "mixed"] {
            refuses("Turn on Captions", page([row(10, "AXCheckBox", "Captions", value: value)]), .unknownState)
        }
        refuses("Select Compact", page([row(10, "AXRadioButton", "Compact", value: "0", selected: true)]), .unknownState)
        refuses("Press Details", page([row(10, "AXDisclosureTriangle", "Details", value: "2")]), .unknownState)
        let old = target(row(10, "AXCheckBox", "Captions", value: "1"))!
        refuses("Turn on Captions", page([row(10, "AXCheckBox", "Captions", value: "0")], targets: [old]), .unknownState)
    }

    @Test func refusesUnavailableControls() {
        for next in [row(10, "AXButton", "Next", enabled: false), row(10, "AXButton", "Next", labelRedacted: true),
                     row(10, "AXButton", "Next", frame: nil), row(10, "AXButton", "Next", frame: .infinite),
                     row(10, "AXButton", "Next", frame: CGRect(x: 40, y: 200, width: 1, height: 1)),
                     // Inside the window and the page, but scrolled out of the viewport.
                     row(10, "AXButton", "Next", frame: CGRect(x: 40, y: 20, width: 80, height: 20))] {
            refuses("Press Next", page([next]), .unavailable)
        }
        let next = row(10, "AXButton", "Next")
        refuses("Press Next", page([next], targets: []), .unavailable)
        refuses("Press Next", page([next], viewport: nil), .unavailable)
        refuses("Press Next", page([next], areaLabel: "Change password"), .unavailable)
        refuses("Press Next", page([row(9, "AXGroup", "Credit card", actions: []),
                                    row(10, "AXButton", "Next", parent: 9)]), .unavailable)
    }

    @Test func dialogsHideOnlyWhatTheyCover() throws {
        func dialog(_ frame: CGRect?) -> ObservedElement {
            row(9, "AXGroup", "Notice", subrole: "AXApplicationDialog", actions: [], frame: frame)
        }
        let cover = CGRect(x: 0, y: 150, width: 400, height: 200)
        for frame in [cover, nil] {
            refuses("Press Next", page([dialog(frame), row(10, "AXButton", "Next")]), .unavailable)
        }
        for frame in [page([dialog(cover), row(10, "AXButton", "Next", parent: 9)]),
                      page([dialog(CGRect(x: 0, y: 500, width: 800, height: 90)), row(10, "AXButton", "Next")])] {
            #expect(try WebCommand.resolve(goal: "Press Next", in: frame) == .act(frame.targets[0].id, .press, ""))
        }
    }

    @Test func needsOneCompleteStandardPage() {
        let next = row(10, "AXButton", "Next")
        refuses("Press Next", page([next], truncated: true), .incomplete)
        refuses("Press Next", page([next], missing: true), .incomplete)
        refuses("Press Next", page([row(10, "AXButton", "Next", parent: 77)]), .incomplete)
        refuses("Press Next", page([next, next]), .incomplete)
        refuses("Press Next", page([next], subrole: "AXDialog"), .page)
        refuses("Press Next", page([next, row(11, "AXWebArea", "Embedded")]), .page)
        refuses("Press Next", page([next, row(11, "AXSheet", "", parent: 0)]), .page)
        let one = page([next])
        refuses("Press Next", WorkspaceFrame(windows: one.windows + one.windows, targets: one.targets), .page)
        refuses("Press Next", WorkspaceFrame(windows: [], targets: one.targets), .page)
    }
}
