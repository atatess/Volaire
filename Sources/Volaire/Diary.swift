import Foundation
import VolaireLive

/// A short record of the last requests, so one that went wrong can be looked into later. It stays on this Mac.
/// It holds what was asked, which steps ran, the names of what was clicked and the beginning of the answer. What Volaire typed,
/// read, noted or drew never gets into it, nor do words that were not meant for it.
final class Diary: @unchecked Sendable {
    /// Older entries go away by themselves.
    static let days = 3.0, most = 40
    static let key = "keepsRecentRequests"

    let file: URL
    private let defaults: UserDefaults
    private let header: String
    private let lock = NSLock()
    /// Everything on disk happens here, one after the other.
    private let desk = DispatchQueue(label: "app.volaire.diary", qos: .utility)
    private var current: Entry?

    private struct Entry {
        let began = Date()
        let isTyped: Bool
        /// It answers a question about a password or a code.
        let isSecret: Bool
        var lines: [String] = []
        var isLong = false
    }

    init(folder: URL = .applicationSupportDirectory.appending(path: "Volaire"), defaults: UserDefaults = .standard, version: String = Diary.version) {
        file = folder.appending(path: "Recent requests.txt")
        (self.defaults, header) = (defaults, version)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "Volaire \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }

    /// On until the user says otherwise.
    var isOn: Bool { defaults.object(forKey: Self.key) as? Bool ?? true }

    func turn(on: Bool) {
        defaults.set(on, forKey: Self.key)
        if !on { erase() }
    }

    func erase() {
        lock.withLock { current = nil }
        desk.sync { try? FileManager.default.removeItem(at: file) }
    }

    /// Drops what is too old, also when nothing new is asked.
    func tidy() { desk.async { [self] in if let old = kept() { save(old) } } }

    /// Everything is on disk after this.
    func settle() { desk.sync {} }

    // MARK: One request

    /// `question` is what Volaire had asked, if this is the answer.
    func begin(typed: Bool, answering question: String = "") {
        guard isOn else { return }
        lock.withLock { current = Entry(isTyped: typed, isSecret: Self.isSecret(question)) }
    }

    /// The words were nothing, so nobody asked for anything.
    func drop() { lock.withLock { current = nil } }

    func note(_ kind: String, _ text: String) {
        guard let line = Self.line(kind, text) else { return }
        lock.withLock {
            guard var entry = current else { return }
            defer { current = entry }
            // Speech comes in many times a second.
            if kind == "heard", entry.lines.last?.hasSuffix(line) == true { return }
            guard entry.lines.count < 400 else { return entry.isLong = true }
            let time = String(format: "%7.2f", Date().timeIntervalSince(entry.began))
            entry.lines.append("\(time) \(line)")
        }
    }

    func end(_ result: String, asked: String, answer: String, usage: String, model: String = "") {
        guard let entry = lock.withLock({ defer { current = nil }; return current }), isOn else { return }
        let isSecret = entry.isSecret || Self.isSecret(asked)
        let text = (["\(Self.stamp(entry.began)) \(entry.isTyped ? "typed" : "spoken"), \(header)\(model.isEmpty ? "" : ", " + model)", "asked: \(isSecret ? "not kept, because it mentions a password or a code" : Self.cut(asked, 600))"]
            + (isSecret ? [] : entry.lines) + (entry.isLong ? ["        and more"] : [])
            + ["\(result), \(usage)\(isSecret || answer.isEmpty ? "" : Self.isSecret(answer) ? ", with an answer that is not kept" : ": \(Self.cut(answer, 200))")"]).joined(separator: "\n")
        write(text)
    }

    /// Something about listening, outside of a request.
    func remark(_ text: String) {
        guard isOn else { return }
        write("\(Self.stamp(Date())) \(Self.cut(text, 200))")
    }

    // MARK: What is kept

    /// Nil for what stays out of the record.
    static func line(_ kind: String, _ text: String) -> String? {
        switch kind {
        case "user": "words written"
        case "heard": "words \(text.prefix { $0 != ":" })"
        case "unheard": "words taken back"
        case "line": step(text)
        // The step itself comes right before it.
        case "problem": "! " + cut(["” did not run", "” stopped partway"].compactMap { text.range(of: $0, options: .backwards) }.first.map { String(text[$0.lowerBound...].dropFirst(2)) } ?? "a step did not run", 200)
        case "failed": "! " + cut(text, 200)
        case "search": "searches the web for “\(text)”"
        case "takeover": "the user: \(text)"
        case "stop": "stopped"
        case "hold": "waits while the user writes"
        case "app": "in \(cut(text, 60))"
        // The question can quote what was typed, and the other three what is on the screen.
        case "confirm": "asks for a yes"
        case "elsewhere", "covered", "moved", "again": "(\(kind))"
        case "decided": "the user says \(text)"
        case "usage", "raised", "lower": "(\(kind): \(cut(text, 120)))"
        default: nil
        }
    }

    /// What Volaire types, notes or says on the way can be anything, such as a letter. Only its length counts here.
    private static func step(_ line: String) -> String {
        let last = line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("final ")
        switch (try? Step.parse(line)) ?? (last ? try? Step.parse(String(line.trimmingCharacters(in: .whitespaces).dropFirst(6))) : nil) {
        case .type(let text): return "type (\(text.count) characters)"
        case .note(let text): return "note (\(text.count) characters)"
        case .say(let text): return "say (\(text.count) characters)"
        case .ask(let text): return "ask (\(text.count) characters)"
        case .done: return "done"
        case .wait(let seconds): return "wait \(seconds.formatted())"
        case .gather(let text): return text.isEmpty ? "read" : "read (\(text.count) characters)"
        case .draw(let drawing):
            let names = drawing.spots.compactMap(\.name).map { " “\($0)”" }.joined()
            return drawing.shape.rawValue + cut(names, 80) + (drawing.text.isEmpty ? "" : " (\(drawing.text.count) characters)")
        // An address can carry a whole message, a password or the key to an account. The site is enough.
        case .open(let what):
            guard let address = what.range(of: "[a-z][a-z0-9+.-]*:[^ ]*", options: [.regularExpression, .caseInsensitive]) else { return cut(line, 120) }
            return cut("open " + (Pilot.site(String(what[address])) ?? String(what[address].prefix { $0 != ":" }) + ": …") + what[address.upperBound...], 120)
        case nil: return "a line it could not use (\(line.count) characters)"
        default: return cut(line, 120)
        }
    }

    static func isSecret(_ text: String) -> Bool {
        // A capital İ is an i with a dot of its own, and nobody who dictates sees to the dots of ş.
        let text = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
        return text.contains(#/\b(?:pass(?:word|code|wort|phrase)|kennwort|parola|sifre|contrasen|mot de passe|wachtwoord|парол|secret key|api.?key|iban|(?:seed|recovery) phrase|social security)|\b(?:pins?|pin['’]?(?:i|im|in|imi|ini|kodu)|puk|otp|cvv|cvc|senha|2fa|two.factor)\b|\b(?:log.?in|sign.?in|security|recovery|verification|confirmation|authenticat(?:ion|or)|one.time|access|sms|dogrulama|giris|onay|guvenlik)\s(?:code|key|kod)/#)
            || text.contains(#/\d(?:[ -]?\d){11,}/#)
            // Nothing but digits is most often a code that somebody was asked for.
            || text.wholeMatch(of: #/\s*\d(?:[ -]?\d){3,}\s*/#) != nil
    }

    private static func cut(_ text: String, _ length: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " / ")
        return line.count > length ? line.prefix(length - 1) + "…" : line
    }

    private static func stamp(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(timeZone: .current)) }

    // MARK: The file

    private func write(_ entry: String) {
        desk.async { [self] in save((kept() ?? []) + [entry]) }
    }

    /// What is in the file and not too old. Nil without a file.
    private func kept() -> [String]? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.components(separatedBy: "\n\n").filter {
            guard let date = try? Date(String($0.prefix { $0 != " " }), strategy: .iso8601) else { return false }
            return date.timeIntervalSinceNow > -Self.days * 86_400
        }.map { $0.trimmingCharacters(in: .newlines) }
    }

    /// Only this user can open it, from the first moment on, and it stays out of backups.
    private func save(_ entries: [String]) {
        let files = FileManager.default, folder = file.deletingLastPathComponent()
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let next = folder.appending(path: ".requests-\(ProcessInfo.processInfo.processIdentifier)")
        let text = entries.suffix(Self.most).joined(separator: "\n\n") + "\n"
        try? files.removeItem(at: next)
        guard files.createFile(atPath: next.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return }
        var stays = URLResourceValues()
        stays.isExcludedFromBackup = true
        var target = next
        try? target.setResourceValues(stays)
        if rename(next.path, file.path) != 0 { try? files.removeItem(at: next) }
    }
}
