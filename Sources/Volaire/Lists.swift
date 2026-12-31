import Foundation

/// What System Settings calls the lists Volaire has to be on. The names change with macOS and are in the language of the Mac,
/// so they are read from there. A wrong name leaves people looking for a list that does not exist.
struct Lists: Equatable {
    var hands = "Accessibility", eyes = "Screen Recording", ears = "Microphone"
    /// The button that lets an app into all others. macOS has it since 27.3, and there the user puts the app on the list by hand.
    var everything: String?

    static let here: Lists = {
        let file = URL(filePath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable")
        return Lists(ProcessInfo.processInfo.operatingSystemVersion, words: NSDictionary(contentsOf: file) as? [String: Any] ?? [:], languages: Locale.preferredLanguages)
    }()

    init() {}

    init(_ system: OperatingSystemVersion, words: [String: Any], languages: [String]) {
        let isSplit = (system.majorVersion, system.minorVersion) >= (27, 3)
        let tables = words.compactMapValues { $0 as? [String: Any] }
        let mine = Bundle.preferredLocalizations(from: tables.keys.sorted(), forPreferences: languages).first.flatMap { tables[$0] }
        func name(_ keys: String..., or known: String) -> String {
            for table in [mine, tables["en"]] {
                for key in keys { if let word = table?[key] as? String, !word.isEmpty, !word.contains("%") { return word } }
            }
            return known
        }
        hands = name("ACCESSIBILITY", or: isSplit ? "System & App Protection Override" : system.majorVersion >= 27 ? "Device Control and Data Access" : "Accessibility")
        eyes = name("SCREENANDAUDIOCAPTURE", "SCREEN_CAPTURE", or: "Screen Recording")
        ears = name("MICROPHONE", or: "Microphone")
        everything = isSplit ? name("ACCESSIBILITY_ADD_BYPASS", or: "Override System Protections") : nil
    }
}
