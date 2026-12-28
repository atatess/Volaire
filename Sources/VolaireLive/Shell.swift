import Foundation

/// Tells a command that only looks from one that changes something.
enum Shell {
    /// Whether the line in the terminal holds a prompt and what was typed, and nothing else.
    static func isWhole(_ typed: String, in line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, line.hasSuffix(typed) else { return false }
        let prompt = line.dropLast(typed.count)
        // Something can stand there already, behind the prompt. Then the two would run together.
        guard prompt.last?.isWhitespace == true, let sign = prompt.last(where: { !$0.isWhitespace }) else { return false }
        guard prompt.count(where: { "%$❯➜".contains($0) }) == 1 else { return false }
        // Oh My Zsh writes the folder and the branch behind its arrow, after two spaces. With one, it can be a command that stands there already.
        return "%$❯➜".contains(sign) || String(prompt).wholeMatch(of: #/➜\s\s+\S+(\s+git:\(\S+\))?(\s+✗)?\s+/#) != nil
    }

    /// Only commands from the list, joined by pipes or one after another. Whatever else a shell can do with a line is left to the user.
    /// `said` holds the user's own words.
    static func onlyReads(_ line: String, said: String = "") -> Bool {
        // A dollar sign, brackets and quotes can hide a command in the words of another.
        guard line.count < 400, !line.contains(where: { "<>$`()\\!{}#\n\r\t".contains($0) }), !line.contains(where: { $0.isASCII == false && !$0.isLetter }) else { return false }
        let commands = line.replacing("&&", with: ";").replacing("||", with: ";").replacing("|", with: ";").split(separator: ";", omittingEmptySubsequences: false)
        guard !commands.contains(where: { $0.contains("&") }) else { return false }
        return !commands.isEmpty && commands.allSatisfy { reads(String($0), said: said) }
    }

    private static func reads(_ command: String, said: String) -> Bool {
        guard command.count(where: { $0 == "'" }).isMultiple(of: 2), command.count(where: { $0 == "\"" }).isMultiple(of: 2) else { return false }
        let words = command.lowercased().split(whereSeparator: \.isWhitespace).map { $0.filter { $0 != "'" && $0 != "\"" } }
        guard let name = words.first else { return false }
        let rest = Array(words.dropFirst()), options = rest.filter { $0.hasPrefix("-") }, others = rest.filter { !$0.hasPrefix("-") }
        // What they show goes to the model, and hidden files are where keys and passwords are kept.
        guard !rest.contains(where: { word in secrets.contains(where: Wording.fold(word).contains) || hides(word) || guesses(word) }) else { return false }
        // Not for every tool: a folder can make `yarn --version` run a script of its own.
        if rest == ["--version"] || rest == ["--help"] { return named.contains(name) }
        switch name {
        // The settings of a repository can name programs that git runs. So this is for repositories the user speaks of.
        case "git": return !Set(Wording.words(said)).isDisjoint(with: ["git", "github", "commit", "commits", "branch", "repo", "repository", "diff", "depo", "depoda", "dal"]) && ["status", "log", "diff", "show", "blame", "shortlog", "describe", "rev-parse"].contains(rest.first ?? "") && !options.contains { $0.hasPrefix("--output") || $0.hasPrefix("--ext-diff") || $0.hasPrefix("--textconv") }
        case "brew": return ["list", "info", "outdated", "leaves"].contains(rest.first ?? "")
        case "npm": return ["ls", "list", "outdated"].contains(rest.first ?? "")
        case "diskutil": return ["list", "info"].contains(rest.first ?? "")
        case "pmset": return rest.first == "-g"
        case "networksetup": return rest.first?.hasPrefix("-get") == true || rest.first?.hasPrefix("-list") == true
        case "sort": return options.allSatisfy { !$0.hasPrefix("--") && ($0.hasPrefix("-t") || $0.dropFirst().allSatisfy { "nrhufbgdmsck0123456789.,".contains($0) }) }
        // Below a home folder it would also show what is in hidden files.
        case "grep", "egrep", "fgrep":
            let isDeep = options.contains { $0.hasPrefix("--") ? $0.contains("rec") || $0.contains("dir") : $0.contains("r") || $0.contains("d") }
            return !isDeep || others.count > 1 && others.dropFirst().allSatisfy { $0.first?.isLetter == true || $0.hasPrefix("~/") && $0.count > 2 }
        // With an e, it also shows what programs were started with.
        case "ps": return !command.contains("E") && !(others.first ?? "").contains("e")
        case "uniq": return others.count < 2
        case "date", "hostname": return others.isEmpty || others.allSatisfy { $0.hasPrefix("+") } && name == "date"
        case "find": return rest.allSatisfy { !$0.hasPrefix("-") || ["-name", "-iname", "-type", "-size", "-mtime", "-maxdepth", "-mindepth", "-newer", "-path", "-not", "-empty", "-print"].contains($0) }
        default: return named.contains(name)
        }
    }

    /// `.` and `..` are folders, anything else that starts with a dot is hidden.
    private static func hides(_ word: String) -> Bool { word.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." } }

    /// `~/L*/Messages` is a folder with another name, and nobody can see from the outside which.
    private static func guesses(_ word: String) -> Bool { word.split(separator: "/").dropLast().contains { $0.contains { "*?[".contains($0) } } }

    private static let named: Set<String> = [
        "ls", "pwd", "cal", "whoami", "uptime", "df", "du", "wc", "head", "cat", "stat", "which", "uname", "sw_vers", "system_profiler", "ps", "echo", "grep", "egrep", "fgrep",
        "mdls", "mdfind", "cmp", "md5", "shasum", "basename", "dirname", "cut", "tr", "nl", "id", "groups", "vm_stat", "sort", "uniq", "date", "hostname", "find", "tail",
    ]
    private static let secrets = [".ssh", ".env", ".aws", ".netrc", ".npmrc", ".pypirc", ".gnupg", ".kube", "secret", "token", "passw", "sifre", "parola", "kennw", "contrasena", "mot de passe", "motdepasse", "library", "credential", "keychain", "id_rsa", "id_ed25519", ".pem", ".key", "history", "cookie", "wallet"]
}
