import Carbon.HIToolbox
import Testing
import VolaireAX
import VolaireVoice
@testable import Volaire

@MainActor final class FakeKeys: HotKeyRegistering {
    var pressed: ((HotKey) -> Void)?
    /// Refused combinations by label, such as "⌥⇧.".
    var refused: [String: OSStatus] = [:]
    var codes: [HotKey: UInt32] = [.summon: 49, .stop: 47, .allow: 36]
    private(set) var calls: [String] = []

    func take(_ labels: String...) {
        refused = Dictionary(uniqueKeysWithValues: labels.map { ($0, OSStatus(eventHotKeyExistsErr)) })
    }

    func code(for key: HotKey) -> UInt32 { codes[key]! }
    func register(_ key: HotKey, code: UInt32, modifiers: HotKeyModifiers) -> OSStatus {
        calls.append("+\(key.label(modifiers)) \(code)")
        return refused[key.label(modifiers)] ?? noErr
    }
    func unregister(_ key: HotKey) { calls.append("-\(key)") }
}

@Suite @MainActor struct DesktopTests {
    @Test func panelKeysRespectCompositionAndHoldingAKey() {
        for key in [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape] {
            let action = QuickPanel.action
            #expect(action(key, true, false, false, true) == (key == kVK_Escape ? .escape : .submit))
            #expect(action(key, true, true, false, true) == .consume)
            #expect(action(key, true, false, true, true) == .forward)
            #expect(action(key, false, false, false, true) == .forward)
            #expect(action(key, true, false, false, false) == (key == kVK_Escape ? .escape : .forward))
        }
    }

    @Test func stopFallsBackWhenItsUsualCombinationIsTaken() {
        let system = FakeKeys()
        system.take("⌥⇧.")
        let keys = HotKeys(system: system)
        keys.register()
        #expect(keys.label(.stop) == "⌃⌥⇧.")
        #expect(keys.name(.stop) == "Control-Option-Shift-Period")
        #expect(keys.fallback(.stop)?.contains("Control-Option-Shift-Period") == true)
        #expect(keys.fallback(.summon) == nil)
        #expect(keys.problem(.stop) == nil)
        #expect(keys.failures.isEmpty)
        #expect(system.calls == ["+⌥⇧Space 49", "+⌥⇧. 47", "+⌃⌥⇧. 47"])

        // Registering again keeps the granted combination.
        keys.register()
        #expect(system.calls.count == 3)
    }

    @Test func conflictsOnEveryStopCombinationAreReportedAndCanBeRetried() {
        let system = FakeKeys()
        system.take("⌥⇧.", "⌃⌥⇧.")
        let keys = HotKeys(system: system)
        keys.register()
        #expect(keys.ready(.summon))
        #expect(!keys.ready(.stop))
        #expect(keys.label(.stop) == nil)
        #expect(keys.problem(.stop)?.contains("Option-Shift-Period and Control-Option-Shift-Period") == true)

        system.take()
        keys.register()
        #expect(keys.label(.stop) == "⌥⇧.")
        #expect(keys.fallback(.stop) == nil)
        #expect(keys.problem(.stop) == nil)
        #expect(system.calls == ["+⌥⇧Space 49", "+⌥⇧. 47", "+⌃⌥⇧. 47", "+⌥⇧. 47"])
    }

    @Test func theUsualCombinationReturnsWhenAnotherCopyCloses() {
        let system = FakeKeys()
        system.take("⌥⇧.", "⌥⇧Space")
        let keys = HotKeys(system: system)
        keys.register()
        #expect(keys.label(.stop) == "⌃⌥⇧.")
        system.take()
        keys.registerAgain()
        #expect(keys.label(.stop) == "⌥⇧.")
        #expect(keys.label(.summon) == "⌥⇧Space")
        #expect(keys.fallback(.stop) == nil)
    }

    /// After an update two copies run for a moment.
    @Test func theOldCopyLetsGoOfEveryShortcut() {
        let system = FakeKeys(), keys = HotKeys(system: system)
        keys.pressed = { _ in Issue.record("It still listens") }
        keys.register()
        keys.enableAllow(true)
        keys.letGo()
        system.pressed?(.summon)
        #expect(Set(system.calls.suffix(3)) == ["-summon", "-stop", "-allow"] && HotKey.allCases.allSatisfy { !keys.ready($0) })
    }

    @Test func allowIsRegisteredOnlyWhileAStepWaits() {
        let system = FakeKeys()
        let keys = HotKeys(system: system)
        keys.register()
        #expect(!keys.ready(.allow))
        keys.enableAllow(true)
        #expect(keys.label(.allow) == "⌥⇧↩")
        keys.enableAllow(false)
        #expect(!keys.ready(.allow))
        #expect(system.calls.last == "-allow")
        keys.enableAllow(false)
        #expect(system.calls.count == 4)
    }

    @Test func onlyAConflictTriesAnotherCombination() {
        let system = FakeKeys()
        system.refused = ["⌥⇧.": -50]
        let keys = HotKeys(system: system)
        keys.register()
        #expect(!keys.ready(.stop))
        #expect(keys.problem(.stop)?.hasPrefix("macOS did not allow Option-Shift-Period (error -50).") == true)
        #expect(system.calls == ["+⌥⇧Space 49", "+⌥⇧. 47"])
    }

    @Test func summonFallsBackOnAConflict() {
        let system = FakeKeys()
        system.take("⌥⇧Space")
        let keys = HotKeys(system: system)
        keys.register()
        #expect(keys.label(.summon) == "⌃⌥⇧Space")
        #expect(keys.fallback(.summon)?.contains("Open Volaire from any app with Control-Option-Shift-Space") == true)
        #expect(keys.ready(.stop))
        #expect(system.calls == ["+⌥⇧Space 49", "+⌃⌥⇧Space 49", "+⌥⇧. 47"])
    }

    @Test func bothSummonShortcutsTaken() {
        let system = FakeKeys()
        system.take("⌥⇧Space", "⌃⌥⇧Space")
        let keys = HotKeys(system: system)
        keys.register()
        #expect(!keys.ready(.summon))
        #expect(keys.ready(.stop))
        #expect(keys.problem(.summon)?.contains("Option-Shift-Space and Control-Option-Shift-Space") == true)
        #expect(system.calls == ["+⌥⇧Space 49", "+⌃⌥⇧Space 49", "+⌥⇧. 47"])
    }

    @Test func aLayoutChangeMovesStopAndCanLoseIt() {
        let system = FakeKeys()
        system.take("⌥⇧.")
        let keys = HotKeys(system: system)
        keys.register()

        // The new key is tried with the usual combination first.
        system.codes[.stop] = 44
        system.take()
        keys.register()
        #expect(keys.label(.stop) == "⌥⇧.")
        #expect(system.calls.suffix(2) == ["-stop", "+⌥⇧. 44"])

        system.codes[.stop] = 43
        system.take("⌥⇧.", "⌃⌥⇧.")
        keys.register()
        #expect(!keys.ready(.stop))
        #expect(keys.ready(.summon))
        #expect(system.calls.suffix(3) == ["-stop", "+⌥⇧. 43", "+⌃⌥⇧. 43"])
    }

    @Test func noRequestStartsWithoutAGlobalStop() {
        let system = FakeKeys()
        system.take("⌥⇧.", "⌃⌥⇧.")
        let desktop = Desktop(studio: Studio(), keys: HotKeys(system: system))
        desktop.keys.register()
        desktop.goal = "Find the refund window"
        #expect(!desktop.submit())
        #expect(!desktop.session.running)
        #expect(desktop.goal == "Find the refund window")
    }

    @Test func theFallbackStopAllowsARequest() {
        let system = FakeKeys()
        system.take("⌥⇧.")
        let desktop = Desktop(studio: Studio(), keys: HotKeys(system: system))
        desktop.goal = "Find the refund window"
        #expect(!desktop.canSubmit)
        desktop.keys.register()
        #expect(desktop.canSubmit)
    }

    @Test func onlyRegularAppsBecomeTheRecentApp() {
        let safari = AppChoice(id: 10, name: "Safari", bundleID: "com.apple.Safari")
        let notes = AppChoice(id: 11, name: "Notes", bundleID: "com.apple.Notes")
        var recent = RecentApp()
        recent.activated(10, among: [safari, notes])
        // Volaire and background helpers are absent from the running list.
        recent.activated(99, among: [safari, notes])
        #expect(recent.choice == safari)
        #expect(recent.current(among: [safari, notes]) == safari)
        #expect(recent.current(among: [notes]) == nil)
        recent.activated(11, among: [safari, notes])
        #expect(recent.choice == notes)
    }
}
