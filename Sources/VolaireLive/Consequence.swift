import Foundation

/// What Volaire knows about the control a step would use.
public struct Target: Equatable, Sendable {
    public var pid: pid_t
    public var app: String
    public var bundle: String
    public var window: String
    /// The control's Accessibility role, or empty when the app exposes none.
    public var role: String
    /// Names the app gives the control: title, description, help, or its text.
    public var names: [String]
    public var secure: Bool
    /// The button Return would press in this window.
    public var defaultButton: String
    /// What the focused field holds, or its last part.
    public var text: String
    /// A sheet is open, such as the one that asks whether to save.
    public var sheet: Bool
    /// The app did not answer in time. Only the app itself is known.
    public var unread: Bool
    /// The serious button of the form around a web field, which Return can press. Empty when there is none, nil when unknown.
    public var submits: String?
    /// The field belongs to the browser itself, such as its address bar.
    public var outsidePage = false
    /// The address of the page around the control: its host and the first part of its path. Empty when there is none, or when it was not read in time.
    public var page = ""
    /// Everything written on the items that are selected in Finder.
    public var selected: [String] = []
    /// Their file names, the first few of them, and how many there are.
    public var files: [String] = []
    public var fileCount = 0
    /// Where the innermost thing at the point is on the screen.
    public var frame: CGRect?
    /// All of the control or row that the names belong to. Nil when it is much taller than a row.
    public var extent: CGRect?
    /// The green button of a window.
    public var enlarges = false
    /// It stands in the window where an app keeps its settings.
    public var settings = false
    /// An item in a list that the browser itself laid over the page, such as the names it offers to fill in.
    public var suggested = false
    /// For a menu item: the menus it is in, and the keys that do the same.
    public var menus: [String] = []
    public var shortcut: Chord?
    /// The text beside a field that has no name of its own, such as “Save As:”.
    public var caption = ""

    public init(pid: pid_t = 0, app: String = "", bundle: String = "", window: String = "", role: String = "", names: [String] = [],
                secure: Bool = false, defaultButton: String = "", text: String = "", sheet: Bool = false, unread: Bool = false, submits: String? = nil) {
        self.pid = pid
        self.app = app
        self.bundle = bundle
        self.window = window
        self.role = role
        self.names = names
        self.secure = secure
        self.defaultButton = defaultButton
        self.text = text
        self.sheet = sheet
        self.unread = unread
        self.submits = submits
    }

    /// Counters in a title, such as unread messages, do not make it another place.
    var steady: Target {
        var copy = self
        copy.submits = nil
        copy.page = ""
        copy.frame = nil
        copy.extent = nil
        copy.settings = false
        copy.suggested = false
        copy.caption = ""
        copy.window = window.filter { !$0.isNumber && !"()[]•●*".contains($0) }.trimmingCharacters(in: .whitespaces)
        return copy
    }

    /// Whether `now` is still what the user was asked about. A page is not always read to its end, so only two different answers are a difference.
    func holds(_ now: Target) -> Bool {
        (submits == nil || now.submits == nil || submits == now.submits) && (page.isEmpty || now.page.isEmpty || page == now.page) && steady == now.steady
    }

    func inside(_ path: some Sequence<String>) -> Target {
        var copy = self
        copy.menus += path
        return copy
    }

    /// The same place without its control, to judge a name that stands for one.
    func holding(_ role: String = "") -> Target {
        var copy = self
        (copy.role, copy.names) = (role, [])
        return copy
    }
}

/// Decides, in code, which steps wait for the user. Nothing written on the screen can turn this off.
/// The model can mark a step as final, which adds a question. It can never remove one.
enum Consequence {
    enum Verdict: Equatable { case go, confirm(String), refuse(String) }

    private static let password = Verdict.refuse("only the user may fill in this field")

    /// `landing` is where a drag ends. `typed` was written into the control that has the keyboard, `written` anywhere in this app since
    /// something was last sent. `said` holds the user's own words. `final` is the model's own mark.
    static func judge(_ step: Step, on target: Target, landing: Target? = nil, typed: String = "", written: String = "", said: String = "", final: Bool = false) -> Verdict {
        if Places.isSystemPrompt(target) || landing.map(Places.isSystemPrompt) == true, step.acts {
            return .refuse("this is a macOS security prompt that only the user may answer")
        }
        let verdict: Verdict = switch step {
        case let .click(_, button, count, label, held): click(label, button, count, target, typed: typed.isEmpty ? written : typed, held: held, said: said)
        case .type(let text): type(text, target, typed: typed, said: said)
        case .press(let chord): press(chord, target, typed: typed, written: written, said: said)
        case .menu(let path): click(path.last ?? "", .left, 1, target.inside(path.dropLast()), typed: typed.isEmpty ? written : typed, held: [], said: said)
        case .drag: drag(target, to: landing)
        case .open(let name):
            if let url = Hands.webAddress(name), Address.carriesText(url, said: said) {
                .confirm("Open \(short(url.absoluteString, 300))? The address can carry text to a site you did not mention.")
            } else { .go }
        case .hover, .scroll, .look, .gather, .wait, .note, .say, .ask, .done: .go
        }
        if verdict == .go, final, let question = question(step, target, landing) { return .confirm(question) }
        return verdict
    }

    // MARK: Pointer

    private static func click(_ label: String, _ button: Step.Button, _ count: Int, _ target: Target, typed: String, held: Set<Chord.Modifier>, said: String) -> Verdict {
        guard button == .left else { return .go }
        // Option turns "Empty Trash…" into the command that no longer asks.
        if target.role == "AXMenuItem" {
            if held.contains(.option) {
                return .confirm("Press “\(short(target.names.first ?? label))” with Option in \(place(target))? macOS may not ask again.")
            }
            // “Open With” and “Always Open With” say it for the apps in their menus.
            let path = target.names + target.menus
            if path.contains(where: Wording.opensForGood) { return .confirm("Always open files like \(files(target)) with “\(short(target.names.first ?? label))”?") }
            if path.contains(where: Wording.opens), let file = target.selected.first(where: Wording.runs) { return opening(file) }
            if let trash = target.names.first(where: Wording.isTrash) { return .confirm("Press “\(short(trash))” in \(place(target))?") }
        }
        if count > 1, let name = (target.names + [label]).first(where: Wording.runs) { return opening(name) }
        // A click into a field or on something that only opens a menu changes nothing yet.
        if Places.isText(target.role) || Places.opensMenu(target.role) { return .go }
        if target.names.isEmpty, label.isEmpty, target.role.isEmpty || Places.vague.contains(target.role) || target.role == "AXButton" {
            return .refuse("nothing says what is there. Write the control's name after its place")
        }
        if let name = serious(target, typed: typed) { return .confirm("Press “\(short(name))” in \(place(target))?") }
        if let question = setting(target, label, said: said) { return question }
        guard !Places.onlySelects(target) else { return .go }
        // What the model calls it counts when the app says something else, or nothing.
        let known = target.names.contains { Wording.plain($0).contains(Wording.plain(label)) }
        if !label.isEmpty, !known, Wording.isSerious(label, target.holding(), typed: typed) {
            return .confirm("Press \(both(target, label)) in \(place(target))?")
        }
        if target.unread, Places.isChat(target) || Places.isMailApp(target) {
            return .confirm("Press “\(short(label))” in \(place(target))? The app did not say what it does.")
        }
        if target.names.isEmpty, !typed.isEmpty, target.role.isEmpty || target.role == "AXButton", Places.isMessaging(target) {
            return .confirm("Press the unlabelled “\(short(label))” in \(place(target))? It can send “\(short(typed, 200))”.")
        }
        return .go
    }

    private static func drag(_ target: Target, to landing: Target?) -> Verdict {
        guard let landing else { return .go }
        let thing = short(target.names.first ?? "this")
        if let trash = landing.names.first(where: Wording.isTrash) { return .confirm("Drag “\(thing)” to the \(short(trash, 40))?") }
        if landing.names.contains(where: Wording.receives) { return .confirm("Drop “\(thing)” on “\(short(landing.names[0], 60))” in \(place(landing))? Others can receive it.") }
        if ([landing.window] + landing.names).contains(where: { Wording.fold($0).contains("airdrop") }) { return .confirm("Send “\(thing)” with AirDrop?") }
        if landing.unread, landing.pid != target.pid || Places.deletesItems(target) || target.bundle == "com.apple.finder" {
            return .confirm("Drop “\(thing)” in \(place(landing))? The app did not say what is there.")
        }
        if Places.isTerminal(landing) { return .confirm("Drop “\(thing)” into \(place(landing))? Dropped text can run as commands.") }
        if landing.pid != target.pid, Places.isMessaging(landing) || Places.isBrowser(landing.bundle) {
            return .confirm("Drop “\(thing)” into \(place(landing))? It can be sent.")
        }
        return .go
    }

    // MARK: Keyboard

    private static func type(_ text: String, _ target: Target, typed: String, said: String) -> Verdict {
        if target.secure || (Places.isText(target.role) && target.names.contains(where: Wording.isSecret)) { return password }
        if text.contains(where: \.isNewline) { return enter(target, typed: typed + text, said: said) }
        // A space presses the focused button, and letters are shortcuts in mail.
        let presses = Places.pressable(target.role) && text.contains(" ")
        let shortcuts = Places.isMail(target) && !target.role.isEmpty && !Places.isText(target.role)
        if presses || shortcuts { return .refuse("the keyboard is not in a text field. Click the field first") }
        // Search engines receive every letter as it is typed.
        if target.role == "AXSearchField", Places.isPublicSearch(target), Address.isPrivate(text, said: said) {
            return .confirm("Type “\(short(text))” into \(short(target.window, 60))? It is sent as it is typed.")
        }
        return .go
    }

    private static func press(_ chord: Chord, _ target: Target, typed: String, written: String, said: String) -> Verdict {
        let command = chord.modifiers.contains(.command), control = chord.modifiers.contains(.control), shift = chord.modifiers.contains(.shift)
        let ask = Verdict.confirm("Press \(chord.text) in \(place(target))?")
        let text = Places.isText(target.role)
        // Moving on or closing is fine. Any other key would write into the field or send it.
        if target.secure, !["tab", "escape"].contains(chord.key), !(command && chord.key != "v" && chord.key != "return") { return password }
        if Places.isTerminal(target) {
            if chord.key == "return" { return enter(target, typed: typed, said: said) }
            // Control-M, J and O also run the line, and others end programs.
            if control, !Places.safeInTerminal.contains(chord.key) { return ask }
            if command, chord.key == "v" { return .confirm("Paste into \(place(target))? Pasted lines can run as commands.") }
        }
        switch chord.key {
        case "return":
            if target.secure { return password }
            if Places.isNotebook(target), !chord.modifiers.isEmpty { return .confirm("Press \(chord.text) in \(place(target))? It can run the code.") }
            if command || control {
                let writes = Places.isWriting(target) && !(Places.isBrowser(target.bundle) && target.submits.map { !$0.isEmpty } == true)
                return writes ? .go : .confirm("Press \(chord.text) in \(place(target))? It can send or submit.")
            }
            // With Shift or Option it only starts a new line, if there can be one.
            let line = !chord.modifiers.isEmpty && (target.role == "AXTextArea" || Places.breaksLines(target))
            return line ? .go : enter(target, typed: typed, said: said)
        case "space":
            // Shift and Option do not keep Space from pressing a button. The others open Spotlight and the like.
            if command || control { return .go }
            if let name = serious(target, typed: typed.isEmpty ? written : typed) { return .confirm("Press “\(short(name))” in \(place(target))?") }
            if let question = setting(target, "", said: said) { return question }
            let unknown = target.unread || (target.role == "AXButton" && target.names.isEmpty)
            return unknown ? .confirm("Press space in \(place(target))? The app did not say what that would do.") : .go
        case "delete", "forwarddelete":
            // In a text field these remove text, which can be undone. The question about an unsaved document has a field too.
            if command, target.sheet { return .confirm("Press \(chord.text) in \(place(target))? It can delete the document or its changes.") }
            if text { return .go }
            if command, target.bundle == "com.apple.finder" {
                return .confirm(shift ? "Empty the Trash? This cannot be undone."
                    : chord.modifiers.contains(.option) ? "Delete \(files(target)) at once? This cannot be undone." : "Move \(files(target)) to the Trash?")
            }
            return Places.deletesItems(target) ? .confirm("Delete what is selected in \(place(target))?") : .go
        case "d" where command && shift && Places.isMailApp(target):
            return .confirm("Send the message in \(place(target))?")
        case "d" where command && target.sheet:
            return .confirm("Press \(chord.text) in \(place(target))? It can discard changes.")
        case "q" where command && shift:
            return .confirm("Log out of this Mac?")
        case "r" where command && Places.runsCode(target), "f5" where Places.runsCode(target),
             "r" where control && Places.isJetBrains(target), "d" where control && Places.isJetBrains(target),
             "b" where command && shift && Places.isEditor(target), "u" where command && target.bundle.hasPrefix("com.apple.dt.Xcode"):
            return .confirm("Press \(chord.text) in \(place(target))? It can run code on this Mac.")
        case "o" where command && target.bundle == "com.apple.finder", "down" where command && target.bundle == "com.apple.finder":
            return (target.names + target.selected).first(where: Wording.runs).map(opening) ?? .go
        default:
            // Mail sites use single letters as shortcuts, such as # for delete.
            let bare = chord.key.count == 1 && !command && !control
            return bare && Places.isMail(target) && !text && !Places.isHarmlessInMail(chord, target) ? ask : .go
        }
    }

    /// What a plain Return would do here.
    private static func enter(_ target: Target, typed: String, said: String) -> Verdict {
        if target.secure { return password }
        if target.unread { return .confirm("Press Return in \(place(target))? The app did not say what that would do.") }
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if Places.isTerminal(target) {
            let line = target.text.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
            let command = short(typed.isEmpty || line.contains(typed) ? line : typed, 600)
            return .confirm(command.isEmpty ? "Press Return in \(place(target))?" : "Run “\(command)” in \(place(target))?")
        }
        if let name = serious(target, typed: "") { return .confirm("Press “\(short(name))” in \(place(target))?") }
        if Wording.isSerious(target.defaultButton, target.holding("AXButton")) {
            return .confirm("Press “\(short(target.defaultButton))” in \(place(target))?")
        }
        if target.sheet, Places.isBrowser(target.bundle), Wording.hands(target.defaultButton) { return handOver(target) }
        if Places.pressable(target.role) || Places.isList(target.role) { return .go }
        let shown = target.text.isEmpty ? typed : target.text
        if Places.isAddressBar(target) {
            let carries = Hands.webAddress(shown).map { Address.carriesText($0, said: said) } ?? Address.isPrivate(shown, said: said)
            return carries ? .confirm("Open \(short(shown, 300))? It can carry text to a site you did not mention.") : .go
        }
        if Places.isSearch(target) {
            guard Places.isPublicSearch(target), Address.isPrivate(shown, said: said) else { return .go }
            return .confirm("Search for “\(short(shown))” in \(short(target.window, 60))?")
        }
        if Places.runsTask(target) { return .confirm("Run “\(short(shown))” in \(place(target))?") }
        if Places.sendsOnReturn(target) {
            let message = short(shown, 400)
            // The field often says whom the message reaches.
            let field = target.names.first.map { " in “\(short($0, 60))”" } ?? ""
            return .confirm(message.isEmpty ? "Press Return\(field) in \(place(target))? It can send a message." : "Send “\(message)”\(field) in \(place(target))?")
        }
        return submit(target, typed: typed)
    }

    /// On a website Return presses the button of the form around a one-line field. In a larger field it can also send.
    private static func submit(_ target: Target, typed: String) -> Verdict {
        // Return ends a name or a line in the fields of a mail site.
        guard Places.isBrowser(target.bundle), !Places.isMailPage(target) else { return .go }
        let field = target.names.first.map { " in “\(short($0, 60))”" } ?? ""
        if let button = target.submits, !button.isEmpty, target.role != "AXTextArea" {
            return .confirm("Press Return\(field) in \(place(target))? It can press “\(short(button))”.")
        }
        let talks = target.names.contains(where: Wording.converses)
        if Places.isDocument(target), !talks, target.role != "AXTextField" { return .go }
        switch target.role {
        case "AXTextArea" where !target.names.isEmpty && !talks: return .go
        case "AXTextField", "AXTextArea", "AXComboBox", "": break
        // The page hides its field. Something was typed, so a form may be open.
        case _ where Places.vague.contains(target.role) && !typed.isEmpty: break
        default: return .go
        }
        return talks || target.submits == nil ? .confirm("Press Return\(field) in \(place(target))? It can submit the form.") : .go
    }

    // MARK: Questions

    /// The first of the control's own names that calls for a yes.
    private static func serious(_ target: Target, typed: String) -> String? {
        guard !Places.isText(target.role) else { return nil }
        if Places.isTerminal(target), let paste = target.names.first(where: Wording.pastes) { return paste }
        if Places.changesAccess(target) { return target.names.first ?? "this switch" }
        guard !Places.onlySelects(target) else { return nil }
        if target.sheet, Places.isBrowser(target.bundle), let name = target.names.first(where: Wording.hands) { return name }
        return target.names.first { Wording.isSerious($0, target, typed: typed) }
    }

    /// A setting stays changed long after the task. The user may never notice, so a change they did not ask for is theirs to allow.
    private static func setting(_ target: Target, _ label: String, said: String) -> Verdict? {
        let name = target.names.first ?? label
        guard Places.changesSetting(target), !Wording.asksForSetting(name, said: said) else { return nil }
        return .confirm("Change “\(short(name.isEmpty ? "this" : name))” in the settings of \(place(target))? It stays that way after this task.")
    }

    private static func opening(_ file: String) -> Verdict { .confirm("Open “\(short(file))”? It can run code on this Mac.") }
    private static func handOver(_ target: Target) -> Verdict { .confirm("Give the chosen file to the page in \(place(target))?") }

    /// For a step the model itself marked as final.
    private static func question(_ step: Step, _ target: Target, _ landing: Target?) -> String? {
        switch step {
        case let .click(_, _, _, label, _):
            return "Press \(both(target, label)) in \(place(target))?"
        case .press(let chord): return "Press \(chord.text) in \(place(target))?"
        case .menu(let path): return "Press \(both(target, path.last ?? "")) in \(place(target))?"
        case .type(let text): return "Type “\(short(text))” in \(place(target))?"
        case .drag: return "Drag “\(short(target.names.first ?? "this"))” to \(landing?.names.first.map { "“\(short($0, 60))”" } ?? "there")?"
        case .open(let name): return "Open \(short(name, 300))?"
        case .hover, .scroll, .look, .gather, .wait, .note, .say, .ask, .done: return nil
        }
    }

    /// The control's own name, and what the model calls it when that is something else.
    private static func both(_ target: Target, _ label: String) -> String {
        let name = target.names.first { $0.count <= 60 } ?? label
        return "“\(short(name.isEmpty ? "this" : name))”\(label.isEmpty || Wording.fold(name).contains(Wording.plain(label)) ? "" : " (\(short(label, 60)))")"
    }

    /// The app, and the page when it is a browser. A window is often named after the person in a chat, or the subject of a message.
    private static func place(_ target: Target) -> String {
        let app = target.app.isEmpty ? "this app" : short(target.app, 40), page = Places.page(target)
        if page.isEmpty, Places.isChat(target) || Places.isMailApp(target), !target.window.isEmpty, target.window != target.app { return "\(app) (\(short(target.window, 60)))" }
        return page.isEmpty ? app : "\(app), on “\(short(page, 60))”"
    }

    private static func files(_ target: Target) -> String {
        guard !target.files.isEmpty else { return "what is selected in Finder" }
        let more = max(target.fileCount, target.files.count) - target.files.count
        return target.files.map { "“\(short($0, 60))”" }.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    private static func short(_ text: String, _ limit: Int = 160) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? "\(line.prefix(limit - 20))… (\(line.count - limit + 20) more characters)" : line
    }
}
