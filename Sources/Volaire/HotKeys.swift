import AppKit
@preconcurrency import Carbon.HIToolbox
import Observation

/// The shortcuts that work from any app. Carbon delivers only these key
/// presses, so Volaire needs no permission to monitor input and sees no other keys.
enum HotKey: UInt32, CaseIterable {
    case summon = 1, stop
    /// Says yes to the step that waits for the user. Registered only while one waits.
    case allow

    /// Registered as long as Volaire runs.
    static let standing: [HotKey] = [.summon, .stop]

    /// A second copy or another app may already own the usual combination.
    var choices: [HotKeyModifiers] {
        [.optionShift, .controlOptionShift]
    }

    func label(_ modifiers: HotKeyModifiers) -> String {
        (modifiers == .optionShift ? "⌥⇧" : "⌃⌥⇧") + (self == .summon ? "Space" : self == .stop ? "." : "↩")
    }

    /// For sentences, where a symbol period would read as punctuation.
    func name(_ modifiers: HotKeyModifiers) -> String {
        (modifiers == .optionShift ? "Option-Shift-" : "Control-Option-Shift-") + (self == .summon ? "Space" : self == .stop ? "Period" : "Return")
    }
}

enum HotKeyModifiers: Equatable {
    case optionShift, controlOptionShift

    var carbon: UInt32 {
        UInt32(self == .optionShift ? optionKey | shiftKey : controlKey | optionKey | shiftKey)
    }
}

@MainActor protocol HotKeyRegistering: AnyObject {
    var pressed: ((HotKey) -> Void)? { get set }
    func code(for key: HotKey) -> UInt32
    func register(_ key: HotKey, code: UInt32, modifiers: HotKeyModifiers) -> OSStatus
    func unregister(_ key: HotKey)
}

/// Tracks which shortcuts macOS granted. Work in other apps requires `stop`.
@MainActor @Observable
final class HotKeys {
    /// The last combination macOS refused for a shortcut that has none.
    struct Refusal: Equatable {
        let modifiers: HotKeyModifiers
        let status: OSStatus
    }

    private struct Grant {
        let code: UInt32
        let modifiers: HotKeyModifiers
    }

    private(set) var failures: [HotKey: Refusal] = [:]
    private var grants: [HotKey: Grant] = [:]
    @ObservationIgnored private let system: any HotKeyRegistering

    init(system: any HotKeyRegistering = CarbonHotKeys()) { self.system = system }

    var pressed: ((HotKey) -> Void)? {
        get { system.pressed }
        set { system.pressed = newValue }
    }

    func ready(_ key: HotKey) -> Bool { grants[key] != nil }

    /// The registered combination in symbols, or nil without one.
    func label(_ key: HotKey) -> String? { grants[key].map { key.label($0.modifiers) } }
    func name(_ key: HotKey) -> String? { grants[key].map { key.name($0.modifiers) } }

    /// Safe to repeat after a conflict or a keyboard layout change.
    func register() { register(HotKey.standing) }

    func enableAllow(_ on: Bool) {
        if on { register([.allow]) } else if grants.removeValue(forKey: .allow) != nil { system.unregister(.allow) }
    }

    /// Tries the usual combinations again after another copy let go of them.
    func registerAgain() { register(HotKey.standing, again: true) }

    /// For the copy that takes over.
    func letGo() {
        pressed = nil
        for key in grants.keys { system.unregister(key) }
        grants = [:]
    }

    private func register(_ keys: [HotKey], again: Bool = false) {
        for key in keys {
            let code = system.code(for: key)
            if let grant = grants[key], grant.code == code, grant.modifiers == key.choices.first || !again { continue }
            if grants.removeValue(forKey: key) != nil { system.unregister(key) }
            for modifiers in key.choices {
                let status = system.register(key, code: code, modifiers: modifiers)
                if status == noErr {
                    grants[key] = Grant(code: code, modifiers: modifiers)
                    failures[key] = nil
                    break
                }
                failures[key] = Refusal(modifiers: modifiers, status: status)
                // Only a conflict is worth trying another combination.
                guard status == OSStatus(eventHotKeyExistsErr) else { break }
            }
        }
    }

    /// Says when a shortcut is registered under other than its usual combination.
    func fallback(_ key: HotKey) -> String? {
        guard let grant = grants[key], let usual = key.choices.first, grant.modifiers != usual else { return nil }
        let action = key == .summon ? "Open Volaire" : "Stop"
        return "\(key.name(usual)) is taken. \(action) from any app with \(key.name(grant.modifiers))."
    }

    func problem(_ key: HotKey) -> String? {
        guard let refusal = failures[key] else { return nil }
        let cause: String
        if refusal.status != OSStatus(eventHotKeyExistsErr) {
            cause = "macOS did not allow \(key.name(refusal.modifiers)) (error \(refusal.status))."
        } else if key.choices.count > 1 {
            // Ending on a conflict means every earlier choice had one too.
            cause = "Other apps are using \(key.choices.map(key.name).joined(separator: " and "))."
        } else {
            cause = "Another app is using \(key.name(refusal.modifiers))."
        }
        return key == .stop
            ? "\(cause) Volaire won’t work in other apps without a global Stop."
            : "\(cause) Open Volaire from the menu bar or Dock."
    }
}

@MainActor
final class CarbonHotKeys: HotKeyRegistering {
    nonisolated static let signature: OSType = 0x564F_4C52 // VOLR
    var pressed: ((HotKey) -> Void)?
    private var references: [HotKey: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    /// Exclusive registration makes a conflict an error. A shared one can
    /// succeed and then never fire because another app holds the key.
    func register(_ key: HotKey, code: UInt32, modifiers: HotKeyModifiers) -> OSStatus {
        let installed = install()
        guard installed == noErr else { return installed }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(code, modifiers.carbon,
                                         EventHotKeyID(signature: Self.signature, id: key.rawValue),
                                         GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard status == noErr else { return status }
        guard let reference else { return OSStatus(eventInternalErr) }
        references[key] = reference
        return noErr
    }

    func unregister(_ key: HotKey) {
        if let reference = references.removeValue(forKey: key) { UnregisterEventHotKey(reference) }
    }

    private func install() -> OSStatus {
        guard handler == nil else { return noErr }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Retained for the life of the process because Carbon keeps the pointer.
        let owner = Unmanaged.passRetained(self)
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == CarbonHotKeys.signature, let key = HotKey(rawValue: id.id)
            else { return OSStatus(eventNotHandledErr) }
            let address = UInt(bitPattern: context)
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated {
                guard let context = UnsafeRawPointer(bitPattern: address) else { return }
                Unmanaged<CarbonHotKeys>.fromOpaque(context).takeUnretainedValue().pressed?(key)
            }
            return noErr
        }, 1, &event, owner.toOpaque(), &handler)
        if status != noErr { owner.release() }
        return status
    }

    /// Hot keys use physical positions, so find the key that types a period in
    /// the current layout. The number pad does not count.
    func code(for key: HotKey) -> UInt32 {
        guard key == .stop else { return UInt32(key == .summon ? kVK_Space : kVK_Return) }
        let fallback = UInt32(kVK_ANSI_Period)
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return fallback }
            for modifiers in [0, UInt32(shiftKey >> 8)] {
                for code in UInt16(0)..<UInt16(kVK_ANSI_Grave + 1) {
                    var dead: UInt32 = 0, length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers,
                                                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                                &dead, characters.count, &length, &characters)
                    if status == noErr, String(utf16CodeUnits: characters, count: length) == "." { return UInt32(code) }
                }
            }
            return fallback
        }
    }
}
