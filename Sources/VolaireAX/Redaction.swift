import Foundation

/// Best-effort minimization. It lowers exposure but cannot recognize every secret.
enum Redaction {
    static let withheld = "[withheld]"
    static let secureRole = "AXSecureTextField"

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
    /// Roles that can hold an operator-entered value.
    static let fieldRoles = textRoles.union([
        "AXCheckBox", "AXRadioButton", "AXSlider", "AXIncrementor", "AXPopUpButton", "AXColorWell",
        "AXDateField",
    ])

    private struct Rule: Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String) {
            // Patterns are literals covered by tests.
            regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            self.template = template
        }
    }

    // Order matters: emails and scheme URLs go before bare hosts.
    private static let rules: [Rule] = [
        Rule(#"\b[a-z][a-z0-9+.\-]*://\S+"#, "[link]"),
        Rule(#"\b(?:mailto|javascript|magnet|file|tel|sms):\S+"#, "[link]"),
        Rule(#"\bdata:[^\s,;/]*[,;/]\S*"#, "[link]"),
        Rule(#"[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}"#, "[email]"),
        Rule(#"\bwww\.\S+"#, "[link]"),
        Rule(#"\b(?:localhost|\d{1,3}(?:\.\d{1,3}){3})(?::\d{1,5}(?:[/?#]\S*)?|[/?#]\S*)"#, "[link]"),
        Rule(#"\b(?:[a-z0-9\-]+\.)+[a-z]{2,}(?::\d{1,5})?[/?#]\S*"#, "[link]"),
        Rule(#"\b(?:[a-z0-9\-]+\.)+(?:com|org|net|edu|gov|io|ai|app|dev|co|uk|de|fr|tr|me|info|xyz)\b(?::\d{1,5})?"#, "[link]"),
        // The rest of the line goes, because paths may contain spaces.
        Rule(#"(?<![\w/])(?:~|/(?:Users|Volumes|private|var|tmp|etc|home|opt|Library|Applications|System))/[^\n]*"#, "[path]"),
        Rule(#"\b(?:sk-|sk_|pk_live_|rk_|ghp_|gho_|github_pat_|xox[abprs]-|AKIA|AIza|ya29\.|eyJ)[a-z0-9_\-.=]{8,}"#, "[secret]"),
        Rule(#"\b(password|passcode|passphrase|secret|token|api[ _\-]?key|pin|cvv|cvc)\b(?:\s*[:=]\s*|\s+is\s+)\S+"#, "$1: [secret]"),
        Rule(#"(?<![a-z0-9_\-+=])(?=[a-z0-9_\-+=]*[a-z])(?=[a-z0-9_\-+=]*\d)[a-z0-9_\-+=]{32,}"#, "[secret]"),
        Rule(#"(?<!\d)\d{3}-\d{2}-\d{4}(?!\d)"#, "[number]"),
    ]

    private static let cardCandidate = try! NSRegularExpression(pattern: #"(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)"#)

    private static let sensitiveField = try! NSRegularExpression(
        pattern: #"pass[ _\-]?word|passcode|passphrase|\bpin\b|\botp\b|one[ \-]time|verification code|security code|\bcvv\b|\bcvc\b|card[ _\-]?number|credit card|social security|\bssn\b|secret|\btoken\b|api[ _\-]?key|private key|recovery (?:key|phrase|code)|seed phrase|şifre|parola"#,
        options: [.caseInsensitive])

    private static let addressField = try! NSRegularExpression(
        pattern: #"address (?:and search )?bar|address and search|\burl\b|web ?address|website address"#,
        options: [.caseInsensitive])

    private static let privateWindow = try! NSRegularExpression(
        pattern: #"\((?:incognito|inkognito|incógnito|gizli|private)\)|incognito\s*$|private browsing|\binprivate\b|navigation privée"#,
        options: [.caseInsensitive])

    /// Looser words that are only safe to treat as private in a browser's title.
    private static let privateBrowserWindow = try! NSRegularExpression(
        pattern: #"\b(?:incognito|inkognito|incógnito|gizli)\b|özel dolaşma|privat(?:es|er)? (?:surfen|fenster|modus)|navegación privada|navegação (?:privativa|anônima)|navigazione (?:privata|anonima|in incognito)|\(anônima?\)|\[private\]"#,
        options: [.caseInsensitive])

    private static let browserBundlePrefixes = [
        "com.apple.safari", "com.google.chrome", "org.chromium.", "org.mozilla.firefox", "org.mozilla.nightly",
        "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.", "com.operasoftware.",
        "com.vivaldi.", "com.kagi.kagimacos", "app.zen-browser.", "ai.perplexity.comet", "com.openai.atlas",
        "com.duckduckgo.macos.browser", "org.torproject.",
    ]

    private static let sensitiveBundlePrefixes = [
        "com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.",
        "com.bitwarden.", "com.lastpass.", "com.dashlane.", "org.keepassxc.", "in.sinew.enpass",
        "me.proton.pass", "com.nordpass.", "com.nordsec.nordpass", "com.keepersecurity.", "com.callpod.keeper",
        "com.markmcguill.strongbox", "com.hicknhacksoftware.macpass", "com.keepassium.", "org.keepassx.",
        "net.antelle.keeweb", "com.outercorner.secrets", "com.siber.roboform", "io.enpass.", "com.authy.",
    ]

    static func isSecure(role: String, subrole: String, protected: Bool) -> Bool {
        protected || role == secureRole || subrole == secureRole
    }

    static func isSensitiveApp(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return sensitiveBundlePrefixes.contains { id.hasPrefix($0) }
    }

    static func isBrowser(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return browserBundlePrefixes.contains { id.hasPrefix($0) }
    }

    /// Best effort: relies on the browser saying so in the title, in a language listed above.
    static func isPrivateWindow(title: String, browser: Bool = false) -> Bool {
        let title = title.precomposedStringWithCanonicalMapping
        return matches(privateWindow, title) || (browser && matches(privateBrowserWindow, title))
    }

    /// True when a field's descriptive text says its content should not be shown at all.
    static func shouldWithholdValue(context: [String]) -> Bool {
        context.contains { matches(sensitiveField, $0) || matches(addressField, $0) }
    }

    /// Replaces sensitive substrings, then limits length. `inputWasCut` marks text already clipped upstream.
    static func clean(_ text: String, limit: Int, inputWasCut: Bool = false) -> (text: String, redacted: Bool) {
        let inputCap = limit * 4
        var input = String(text.unicodeScalars.prefix(inputCap))
        let cut = inputWasCut || input.unicodeScalars.count < text.unicodeScalars.count
        // A token split by the cap might no longer match a rule, so drop it.
        if cut, let space = input.lastIndex(where: \.isWhitespace) {
            input = String(input[..<space])
        } else if cut {
            input = ""
        }

        var output = input
        for rule in rules {
            output = rule.regex.stringByReplacingMatches(
                in: output, range: NSRange(output.startIndex..., in: output), withTemplate: rule.template)
        }
        output = redactCards(output)
        let redacted = output != input

        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.count > limit {
            output = String(output.prefix(limit)) + "…"
        } else if cut {
            output += "…"
        }
        return (output, redacted)
    }

    private static func redactCards(_ text: String) -> String {
        var output = text
        let found = cardCandidate.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in found.reversed() {
            guard let range = Range(match.range, in: output), passesLuhn(output[range]) else { continue }
            output.replaceSubrange(range, with: "[number]")
        }
        return output
    }

    static func passesLuhn(_ text: some StringProtocol) -> Bool {
        let digits = text.compactMap(\.wholeNumberValue)
        guard digits.count >= 13 else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { total, pair in
            let doubled = pair.offset.isMultiple(of: 2) ? pair.element : pair.element * 2
            return total + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum.isMultiple(of: 10)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
