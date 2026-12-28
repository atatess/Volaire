import Foundation
import Testing
@testable import Volaire

@Suite struct DiaryTests {
    private func fresh() -> (diary: Diary, folder: URL, end: () -> Void) {
        let name = "diary-\(UUID().uuidString)", folder = URL.temporaryDirectory.appending(path: name)
        let diary = Diary(folder: folder, defaults: UserDefaults(suiteName: name)!, version: "Volaire 1 (1)")
        return (diary, folder, {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        })
    }
    private func text(_ diary: Diary) -> String {
        diary.settle()
        return (try? String(contentsOf: diary.file, encoding: .utf8)) ?? ""
    }

    @Test func keepsWhatWasAskedAndDoneButNotWhatWasTyped() throws {
        let (diary, folder, end) = fresh()
        defer { end() }
        diary.begin(typed: true)
        diary.note("user", "write to Sam that I am ill")
        diary.note("send", "a whole window title")
        diary.note("line", "click 10,20 \"Reply\"")
        diary.note("line", "type I have a fever")
        diary.note("line", "final type and a cough")
        diary.note("line", "I have a fever too")
        diary.note("problem", "“type I have a fever” did not run: no field has the keyboard.")
        diary.note("read", "all: private mail")
        diary.end("finished", asked: "write to Sam\nthat I am ill", answer: "Done.", usage: "2 s · 1 step · 3K tokens", model: "Terra")
        let text = text(diary)
        #expect(text.contains("typed, Volaire 1 (1), Terra") && text.contains("asked: write to Sam / that I am ill\n"))
        #expect(text.contains("click 10,20 \"Reply\"") && text.contains("type (14 characters)") && text.contains("! did not run: no field has the keyboard."))
        #expect(text.contains("finished, 2 s · 1 step · 3K tokens: Done."))
        #expect(!text.contains("fever") && !text.contains("cough") && !text.contains("window title") && !text.contains("private mail"))
        // Nobody else on this Mac can read it.
        func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try mode(diary.file) == 0o600 && mode(folder) == 0o700)
        #expect(try diary.file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [diary.file.lastPathComponent])
    }

    /// Notes, remarks and questions can hold what was read on the screen.
    @Test func whatWasReadStaysOutHoweverItComesBack() {
        let (diary, _, end) = fresh()
        defer { end() }
        diary.begin(typed: true)
        for line in ["note Passport C01X00T47", "say Your blood test says 9.1", "ask Is C01X00T47 yours?", "point \"Total\" Her salary is 5100"] { diary.note("line", line) }
        diary.note("confirm", "Press “Send” in WhatsApp? It can send “I have a fever”.")
        for kind in ["covered", "moved", "elsewhere"] { diary.note(kind, "Moda Cd. 12") }
        diary.note("app", "WhatsApp")
        diary.end("finished", asked: "fill in the form", answer: "Done.", usage: "1 s")
        let text = text(diary)
        for words in ["C01X00T47", "9.1", "5100", "fever", "Moda"] { #expect(!text.contains(words), "\(words)") }
        #expect(text.contains("point “Total” (18 characters)") && text.contains("asks for a yes") && text.contains("in WhatsApp"))
    }

    @Test func wordsThatWereNothingLeaveNoTrace() {
        let (diary, _, end) = fresh()
        defer { end() }
        diary.begin(typed: false)
        diary.note("heard", "speaking: so I told her")
        diary.drop()
        #expect(text(diary).isEmpty)
        // And a passing stage says nothing about the words.
        diary.begin(typed: false)
        for words in ["open", "open my", "open my mail"] { diary.note("heard", "speaking: \(words)") }
        diary.note("heard", "ended: open my mail")
        diary.end("stopped", asked: "open my mail", answer: "", usage: "1 s")
        let lines = text(diary).split(separator: "\n")
        #expect(lines.count == 5 && lines[2].hasSuffix("words speaking") && lines[3].hasSuffix("words ended") && lines[4] == "stopped, 1 s")
    }

    @Test func aRequestWithAPasswordIsNotKept() {
        let (diary, _, end) = fresh()
        defer { end() }
        diary.begin(typed: true)
        diary.note("line", "click 10,20 \"hunter2\"")
        diary.end("finished", asked: "log in with the password hunter2", answer: "hunter2 worked.", usage: "1 s")
        #expect(!text(diary).contains("hunter2") && text(diary).contains("not kept"))
        for words in ["Şifrem 1234", "my PIN is 1", "my passwords are hunter2 and hunter3", "PIN'im 1234", "PİN 1234", "ŞİFRE 1234", "the password's hunter2", "use password123", "the login code is 553201",
                      "mein Kennwort ist hunter2", "card number 4111 1111 1111 1111", "giriş kodu 5532", "553201", "my 2FA code is 553201", "authentication code 553201",
                      "confirmation code is 553201", "authenticator code", "mi contraseña es hunter2", "mot de passe hunter2", "wachtwoord hunter2", "senha hunter2", "пароль hunter2",
                      "my social security number is 123-45-6789", "card 4111 1111 1111 1111", "onay kodu 5532", "doğrulama kodu 5532", "PUK 12345678", "seed phrase apple banana"] { #expect(Diary.isSecret(words), "\(words)") }
        for words in ["spin the globe", "pinned tabs", "find pink shoes", "pinch to zoom", "the code of this page", "call 0532 555 12 12"] { #expect(!Diary.isSecret(words), "\(words)") }
    }

    /// What a line says about how it is done is no reason to keep what it types, nor what an address carries along.
    @Test func noWayOfWritingALineGivesAwayWhatItTypes() {
        for line in ["type fever", "Final: type fever", "final  type fever", "`type fever`", "- type fever", "TYPE fever", "type: fever", "click type fever",
                     "wait for the results of my fever test", "read fever", "open https://wa.me/905321234567?text=I+have+a+fever", "open https://example.com/#fever"] {
            #expect(Diary.line("line", line)?.contains("fever") != true, "\(line): \(Diary.line("line", line) ?? "")")
        }
        for line in ["open https://ada:hunter2@example.com/", "open https://example.com/reset/hunter2", "open mailto:hunter2@example.com"] { #expect(Diary.line("line", line)?.contains("hunter2") == false, "\(line)") }
        #expect(Diary.line("line", "open https://wa.me/905321234567?text=I+have+a+fever in Google Chrome") == "open wa.me in Google Chrome")
        #expect(Diary.line("line", "open System Settings") == "open System Settings")
    }

    /// Nobody asked for a password, but the answer has one.
    @Test(arguments: ["It says: your login code is 553201.", "The Wi-Fi password is hunter2."]) func aSecretInTheAnswerIsNotKept(_ answer: String) {
        let (diary, _, end) = fresh()
        defer { end() }
        diary.begin(typed: true)
        diary.end("finished", asked: "what does the last message say", answer: answer, usage: "1 s")
        let text = text(diary)
        #expect(!text.contains("553201") && !text.contains("hunter2") && text.contains("what does the last message say") && text.contains("not kept"))
    }

    @Test func oldEntriesGoAway() throws {
        let (diary, folder, end) = fresh()
        defer { end() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func entry(_ days: Double, _ name: String) -> String { "\(Date(timeIntervalSinceNow: -days * 86_400).formatted(.iso8601)) typed\nasked: \(name)\nfinished" }
        try [entry(4, "old"), entry(2, "new")].joined(separator: "\n\n").write(to: diary.file, atomically: true, encoding: .utf8)
        diary.tidy()
        #expect(!text(diary).contains("old") && text(diary).contains("new"))
        for number in 0..<Diary.most + 5 { diary.remark("Listened \(number).") }
        #expect(!text(diary).contains("new") && !text(diary).contains("Listened 4.") && text(diary).contains("Listened 5.") && text(diary).contains("Listened \(Diary.most + 4)."))
    }

    @Test func switchingItOffDeletesIt() {
        let (diary, _, end) = fresh()
        defer { end() }
        #expect(diary.isOn)
        diary.remark("Listened.")
        #expect(!text(diary).isEmpty)
        diary.turn(on: false)
        diary.remark("Listened.")
        diary.begin(typed: true)
        diary.end("finished", asked: "x", answer: "", usage: "")
        #expect(!FileManager.default.fileExists(atPath: diary.file.path) && text(diary).isEmpty)
    }

    @Test func saysHowListeningWent() {
        #expect(Voice.sum("USB", 45.2, 0, 0, 0) == "Listened to “USB” for 45 s: only silence")
        #expect(Voice.sum("USB", 45, 0, 0, 0.4) == "Listened to “USB” for 45 s: sound, but no words")
        #expect(Voice.sum("USB", 9, 3, 1, 0.4) == "Listened to “USB” for 9 s: 3 sentences, 1 for Volaire")
    }
}
