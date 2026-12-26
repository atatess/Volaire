import CoreGraphics
import Testing

@testable import VolaireAX

// Every string here is synthetic.
private let screen = CGRect(x: 100, y: 100, width: 800, height: 600)

/// A named, enabled, pressable element well inside the window, before `configure` runs.
private func element(_ role: String, configure: (inout RawElement) -> Void = { _ in }) -> RawElement {
    var raw = RawElement(role: role)
    raw.title = "Sample control"
    raw.actions = ["AXPress"]
    raw.frame = CGRect(x: 120, y: 120, width: 80, height: 24)
    configure(&raw)
    return raw
}

private func observe(_ raw: RawElement) -> ObservedElement {
    Traversal.observe(raw, id: 0, parentID: nil, depth: 0, limits: ReadLimits())
}

private func verbs(_ role: String, configure: (inout RawElement) -> Void = { _ in }) -> [WindowVerb] {
    let raw = element(role, configure: configure)
    return Affordance.verbs(for: raw, observed: observe(raw), in: screen)
}

/// An editable field holding `value`.
private func field(
    _ value: String, role: String = "AXTextField", configure: (inout RawElement) -> Void = { _ in }
) -> [WindowVerb] {
    verbs(role) {
        $0.value = value
        $0.editable = true
        $0.actions = []
        configure(&$0)
    }
}

/// A numeric control holding `value`.
private func numeric(
    _ value: String, role: String = "AXSlider", actions: [String] = ["AXIncrement", "AXDecrement"]
) -> [WindowVerb] {
    verbs(role) {
        $0.value = value
        $0.actions = actions
    }
}

@Suite struct AffordancePressTests {
    @Test(arguments: [
        "AXButton", "AXLink", "AXMenuButton", "AXMenuItem", "AXPopUpButton", "AXDisclosureTriangle",
    ])
    func namedControlsCanBePressed(_ role: String) {
        #expect(verbs(role) == [.press])
        #expect(verbs(role) { $0.actions = [] }.isEmpty)
        #expect(verbs(role) { $0.actions = ["AXShowMenu", "Name:AXPress"] }.isEmpty)
    }

    @Test(arguments: ["Eliminar", "削除", "Ouvrir…", "+", "Delete everything"])
    func wordingDoesNotDecide(_ title: String) {
        #expect(verbs("AXButton") { $0.title = title } == [.press])
    }

    @Test(arguments: ["", "   ", "\u{00a0}\n", "\u{200b}", "…"])
    func unnamedControlsAreNotOffered(_ title: String) {
        #expect(verbs("AXButton") { $0.title = title }.isEmpty)
    }

    @Test func anyDescriptiveAttributeCanNameAControl() {
        #expect(verbs("AXButton") {
            $0.title = ""
            $0.description = "Add item"
        } == [.press])
        #expect(verbs("AXButton") {
            $0.title = ""
            $0.help = "Show the sidebar"
        } == [.press])
    }

    @Test(arguments: [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton",
        "AXIncrementArrow", "AXDecrementPage", "AXSomethingNew",
    ])
    func chromeAndUnknownSubrolesAreRejected(_ subrole: String) {
        #expect(verbs("AXButton") { $0.subrole = subrole }.isEmpty)
    }

    @Test(arguments: [
        "AXWindow", "AXGroup", "AXStaticText", "AXImage", "AXRow", "AXCell", "AXComboBox", "AXScrollBar",
        "AXColorWell", "AXUnknown", "",
    ])
    func otherRolesAreRejected(_ role: String) {
        #expect(verbs(role) {
            $0.actions = ["AXPress", "AXIncrement", "AXDecrement"]
            $0.value = "1"
            $0.editable = true
        }.isEmpty)
    }
}

@Suite struct AffordanceStateTests {
    @Test(arguments: ["0", "1", "2", "true", "false"])
    func checkboxTogglesWhenItsStateIsReadable(_ value: String) {
        #expect(verbs("AXCheckBox") { $0.value = value } == [.toggle])
        #expect(verbs("AXCheckBox") {
            $0.value = value
            $0.subrole = "AXSwitch"
        } == [.toggle])
    }

    @Test(arguments: ["", "yes", "3", " 1", "0.5"])
    func unknownStateIsRejected(_ value: String) {
        #expect(verbs("AXCheckBox") { $0.value = value }.isEmpty)
        #expect(verbs("AXRadioButton") { $0.value = value }.isEmpty)
    }

    @Test func radioIsSelectedOnlyWhileOff() {
        #expect(verbs("AXRadioButton") { $0.value = "0" } == [.select])
        #expect(verbs("AXRadioButton") { $0.value = "1" }.isEmpty)
        #expect(verbs("AXRadioButton") { $0.value = "2" }.isEmpty)
        #expect(verbs("AXRadioButton") {
            $0.value = "0"
            $0.actions = []
        }.isEmpty)
    }

    @Test func tabsSelectOrPress() {
        let tab: (String) -> [WindowVerb] = { value in
            verbs("AXRadioButton") {
                $0.subrole = "AXTabButton"
                $0.value = value
            }
        }
        #expect(tab("0") == [.select])
        #expect(tab("") == [.press])
        #expect(tab("1").isEmpty)
        #expect(tab("maybe").isEmpty)
    }
}

@Suite struct AffordanceNumericTests {
    @Test(arguments: ["AXSlider", "AXIncrementor", "AXLevelIndicator"])
    func measurableControlsStepByTheirOwnActions(_ role: String) {
        #expect(numeric("5", role: role) == [.increment, .decrement])
        #expect(numeric("-0.25", role: role, actions: ["AXIncrement"]) == [.increment])
        #expect(numeric("0", role: role, actions: ["AXDecrement"]) == [.decrement])
        #expect(numeric("5", role: role, actions: ["AXPress"]).isEmpty)
    }

    @Test(arguments: ["", "95 pt", "fifty", "nan", "inf", "1,5"])
    func unmeasurableValuesAreRejected(_ value: String) {
        #expect(numeric(value).isEmpty)
    }

    @Test func unnamedOrCutControlsAreRejected() {
        let configure: [(inout RawElement) -> Void] = [{ $0.title = "" }, { $0.valueWasCut = true }]
        for change in configure {
            #expect(verbs("AXSlider") {
                $0.value = "5"
                $0.actions = ["AXIncrement"]
                change(&$0)
            }.isEmpty)
        }
    }
}

@Suite struct AffordanceReplaceTests {
    @Test(arguments: ["", "Quarterly notes", "Two\nlines", "café 東京", "…"])
    func exactShortValuesCanBeReplaced(_ value: String) {
        #expect(field(value) == [.replace])
        #expect(field(value, role: "AXTextArea") == [.replace])
        #expect(field(value) { $0.subrole = "AXSearchField" } == [.replace])
    }

    @Test func onlyATextAreaMayBeUnlabeled() {
        #expect(field("Draft", role: "AXTextArea") { $0.title = "" } == [.replace])
        #expect(field("Draft") { $0.title = "" }.isEmpty)
    }

    @Test(arguments: [" padded", "padded ", "trailing\n", "\n", "someone@example.test", "see www.example.test"])
    func normalizedOrRedactedValuesAreRejected(_ value: String) {
        #expect(field(value).isEmpty)
        #expect(field(value, role: "AXTextArea").isEmpty)
    }

    @Test func clippedValuesAreRejected() {
        let limit = ReadLimits().maxValue
        #expect(field(String(repeating: "a", count: limit)) == [.replace])
        #expect(field(String(repeating: "a", count: limit + 1)).isEmpty)
        // Few characters, too many scalars.
        #expect(field("a" + String(repeating: "\u{0301}", count: limit)).isEmpty)
        #expect(field("Start of a long document") { $0.valueWasCut = true }.isEmpty)
    }

    @Test func readOnlyComboAndSecureFieldsAreRejected() {
        #expect(field("Draft") { $0.editable = false }.isEmpty)
        #expect(field("Draft", role: "AXComboBox").isEmpty)
        #expect(field("Draft", role: "AXSecureTextField").isEmpty)
        #expect(field("Draft") { $0.subrole = "AXSecureTextField" }.isEmpty)
        #expect(field("Draft") { $0.protected = true }.isEmpty)
        #expect(field("Draft", role: "AXTextArea") { $0.subrole = "AXSomethingNew" }.isEmpty)
    }

    @Test func redactedSelectionRejectsTheField() {
        #expect(field("Draft", role: "AXTextArea") { $0.selectedText = "someone@example.test" }.isEmpty)
    }
}

/// One otherwise eligible element for each kind of verb.
private let eligible = ["AXButton", "AXCheckBox", "AXRadioButton", "AXSlider", "AXTextField"]

@Suite struct AffordanceRejectionTests {
    private func offered(_ role: String, _ change: (inout RawElement) -> Void) -> [WindowVerb] {
        verbs(role) {
            $0.value = "0"
            $0.editable = role == "AXTextField"
            $0.actions = ["AXPress", "AXIncrement", "AXDecrement"]
            change(&$0)
        }
    }

    @Test(arguments: eligible)
    func disabledFailedAndProtectedElementsGetNothing(_ role: String) {
        #expect(!offered(role) { _ in }.isEmpty)
        #expect(offered(role) { $0.enabled = false }.isEmpty)
        #expect(offered(role) { $0.readFailed = true }.isEmpty)
        #expect(offered(role) { $0.protected = true }.isEmpty)
    }

    @Test(arguments: eligible)
    func sensitiveOrRedactedMetadataGetsNothing(_ role: String) {
        #expect(offered(role) { $0.title = "Show password" }.isEmpty)
        #expect(offered(role) { $0.description = "Card number" }.isEmpty)
        #expect(offered(role) { $0.titleElementText = "Verification code" }.isEmpty)
        #expect(offered(role) { $0.placeholder = "Address and search bar" }.isEmpty)
        #expect(offered(role) { $0.help = "Copies the secret" }.isEmpty)
        #expect(offered(role) { $0.identifier = "api_key" }.isEmpty)
        #expect(offered(role) { $0.title = "Mail someone@example.test" }.isEmpty)
    }

    @Test(arguments: eligible)
    func onlyVisibleElementsAreOffered(_ role: String) {
        let hidden: [CGRect?] = [
            nil, .zero, .null, .infinite,
            CGRect(x: 120, y: 120, width: 80, height: 0),
            CGRect(x: 120, y: 120, width: 1, height: 1),
            CGRect(x: 2000, y: 120, width: 80, height: 24),
            CGRect(x: 21, y: 120, width: 80, height: 24),
            CGRect(x: CGFloat.nan, y: 120, width: 80, height: 24),
            CGRect(x: 120, y: 120, width: CGFloat.infinity, height: 24),
        ]
        for frame in hidden {
            #expect(offered(role) { $0.frame = frame }.isEmpty)
        }
        // Partly inside still counts.
        #expect(!offered(role) { $0.frame = CGRect(x: 60, y: 120, width: 80, height: 24) }.isEmpty)
    }

    @Test func unknownWindowFrameGetsNothing() {
        let raw = element("AXButton")
        for window in [nil, CGRect.zero, CGRect.null] {
            #expect(Affordance.verbs(for: raw, observed: observe(raw), in: window).isEmpty)
        }
    }

    @Test func mismatchedObservationGetsNothing() {
        let button = element("AXButton")
        let link = observe(element("AXLink"))
        let disabled = observe(element("AXButton") { $0.enabled = false })
        #expect(Affordance.verbs(for: button, observed: link, in: screen).isEmpty)
        #expect(Affordance.verbs(for: button, observed: disabled, in: screen).isEmpty)

        let draft = element("AXTextField") {
            $0.value = "Draft"
            $0.editable = true
        }
        var stale = draft
        stale.value = "Draft two"
        #expect(Affordance.verbs(for: draft, observed: observe(stale), in: screen).isEmpty)
    }

    @Test func verbNamesAreStable() {
        #expect(WindowVerb.allCases.map(\.rawValue) == [
            "press", "replace", "increment", "decrement", "select", "toggle",
        ])
    }
}
