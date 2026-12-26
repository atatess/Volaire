import Testing

@testable import VolaireAX

// Every string here is synthetic.
@Suite struct RedactionTests {
    @Test(arguments: [
        "see https://user:hunter2@example.test/reset?token=abc",
        "mail.example.com/mail/u/0/#inbox",
        "open www.example.org now",
        "example.com",
        "localhost:3000/admin",
        "192.168.0.1/setup",
        "mailto:someone@example.com",
        "file:///Users/synthetic/notes.txt",
    ])
    func links(_ input: String) {
        let result = Redaction.clean(input, limit: 200)
        #expect(result.redacted)
        for leak in ["example", "localhost", "192.168", "synthetic", "hunter2"] {
            #expect(!result.text.contains(leak))
        }
    }

    @Test(arguments: [
        ("someone@example.test wrote", "[email] wrote"),
        ("/Users/synthetic/My Files/secret plan.key", "[path]"),
        ("password: hunter2", "password: [secret]"),
        ("card 4111 1111 1111 1111 ok", "card [number] ok"),
        ("id 123-45-6789", "id [number]"),
        ("key sk-abcdefgh12345678", "key [secret]"),
        ("a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7", "[secret]"),
    ])
    func secrets(_ input: String, _ expected: String) {
        #expect(Redaction.clean(input, limit: 200).text == expected)
    }

    @Test(arguments: [
        "Revenue grew 24% from 2023 to 2025", "Width 640 pt", "$1,250,000", "Q3 report.pdf",
        "Forgot password?", "Node.js and/or Swift 6.0",
    ])
    func ordinaryTextSurvives(_ input: String) {
        let result = Redaction.clean(input, limit: 200)
        #expect(result.text == input)
        #expect(!result.redacted)
    }

    @Test func lengthIsLimited() {
        let result = Redaction.clean(String(repeating: "word ", count: 500), limit: 20)
        #expect(result.text.count == 21)
        #expect(result.text.hasSuffix("…"))
    }

    @Test func tokenSplitByInputCapIsDropped() {
        let result = Redaction.clean("ok 4111111111", limit: 100, inputWasCut: true)
        #expect(result.text == "ok…")
        #expect(Redaction.clean(String(repeating: "1", count: 100), limit: 5).text == "…")
    }

    @Test func secureDetection() {
        #expect(Redaction.isSecure(role: "AXTextField", subrole: "AXSecureTextField", protected: false))
        #expect(Redaction.isSecure(role: "AXSecureTextField", subrole: "", protected: false))
        #expect(Redaction.isSecure(role: "AXGroup", subrole: "", protected: true))
        #expect(!Redaction.isSecure(role: "AXTextField", subrole: "", protected: false))
    }

    @Test func sensitiveContext() {
        for label in ["Password", "passwordField", "Verification code", "API key", "PIN", "Address and search bar"] {
            #expect(Redaction.shouldWithholdValue(context: ["", label]), "\(label)")
        }
        for label in ["Width", "Spinning wheel", "Title", "Street address", "Curl"] {
            #expect(!Redaction.shouldWithholdValue(context: [label]), "\(label)")
        }
    }

    @Test func excludedAppsAndWindows() {
        #expect(Redaction.isSensitiveApp(bundleID: "com.apple.Passwords"))
        #expect(Redaction.isSensitiveApp(bundleID: "com.1password.1password"))
        #expect(!Redaction.isSensitiveApp(bundleID: "com.apple.iWork.Keynote"))
        #expect(Redaction.isPrivateWindow(title: "New Tab - Google Chrome (Incognito)"))
        #expect(Redaction.isPrivateWindow(title: "Private Browsing"))
        #expect(!Redaction.isPrivateWindow(title: "Private equity deck"))
    }

    @Test func luhn() {
        #expect(Redaction.passesLuhn("4111111111111111"))
        #expect(!Redaction.passesLuhn("4111111111111112"))
    }
}
