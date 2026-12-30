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
    /// Where an item in Finder is, with a slash at the end of a folder. Nil when Finder did not say.
    public var path: String?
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
    /// Where a link leads, when the app says so. It is only looked at here, and never passed on.
    public var link: URL?
    /// One of the tabs on a page. Browsers give them the role of a radio button.
    public var tab = false
    /// The text beside a field that has no name of its own, such as “Save As:”.
    public var caption = ""
    /// Whether a check box or a switch is on.
    public var isOn: Bool?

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
        copy.link = nil
        copy.window = window.filter { !$0.isNumber && !"()[]•●*".contains($0) }.trimmingCharacters(in: .whitespaces)
        return copy
    }

    /// Whether `now` is still what the user was asked about.
    func holds(_ now: Target) -> Bool { change(to: now) == nil }

    /// What about it is no longer as it was when the user was asked. A page is not always read to its end, so only two different answers are a difference.
    func change(to now: Target) -> String? {
        let (old, new) = (steady, now.steady)
        if old.pid != new.pid || old.bundle != new.bundle || old.app != new.app { return "the app in front" }
        if old.unread != new.unread { return "what the app says" }
        if old.window != new.window { return "the window" }
        if !page.isEmpty, !now.page.isEmpty, page != now.page { return "the page" }
        if old.role != new.role || old.names != new.names { return "the control" }
        if isOn != now.isOn { return "the switch" }
        if let submits, let button = now.submits, submits != button { return Self.button }
        var same = new
        same.text = old.text
        // Whatever else is known of it, and the text last, because only that can be explained.
        return old != same ? "something around it" : old.text != new.text ? Self.text : nil
    }
    static let text = "the text", button = "the button of the form"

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
    enum Verdict: Equatable {
        case go, confirm(String, Matter), refuse(String)

        var question: String? { if case .confirm(let text, _) = self { text } else { nil } }
        var matter: Matter? { if case .confirm(_, let matter) = self { matter } else { nil } }
    }

    private static let password = Verdict.refuse("only the user may fill in this field")

    /// `landing` is where a drag ends. `typed` was written into the control that has the keyboard, `written` anywhere in this app since
    /// something was last sent. `said` holds the user's own words. `final` is the model's own mark. `points` are where the mouse goes on the screen.
    /// `trusted` means that the user has agreed to drags in this app, although it says nothing about what it shows.
    static func judge(_ step: Step, on target: Target, landing: Target? = nil, at points: [CGPoint] = [], typed: String = "", written: String = "", said: String = "", final: Bool = false, trusted: Bool = false) -> Verdict {
        if Places.isSystemPrompt(target) || landing.map(Places.isSystemPrompt) == true, step.acts {
            return .refuse("this is a macOS security prompt that only the user may answer")
        }
        let verdict: Verdict = switch step {
        case let .click(_, button, count, label, held): click(label, button, count, target, typed: typed.isEmpty ? written : typed, held: held, said: said)
        case .type(let text): type(text, target, typed: typed, said: said)
        case .press(let chord): press(chord, target, typed: typed, written: written, said: said)
        case .menu(let path): click(path.last ?? "", .left, 1, target.inside(path.dropLast()), typed: typed.isEmpty ? written : typed, held: [], said: said)
        case .drag: drag(target, to: landing, at: points, typed: typed.isEmpty ? written : typed, said: said, trusted: trusted)
        case .open(let name):
            if let url = Hands.webAddress(name), Address.carriesText(url, said: said) {
                .confirm("Open \(short(url.absoluteString, 300))? The address can carry text to a site you did not mention.", .unclear)
            } else if Places.isMessenger(target.bundle) || Places.isMailApp(target) {
                .confirm("Give “\(short(Hands.split(name).thing))” to \(place(target))? It can be sent.", .upload)
            } else { .go }
        case .hover, .scroll, .look, .gather, .wait, .draw, .clear, .note, .say, .ask, .done: .go
        }
        if verdict == .go, final, let question = question(step, target, landing) { return .confirm(question, marked(step, target)) }
        return verdict
    }

    // MARK: Before the sentence ends

    /// Whether a click may happen while the user is still saying what they want, and `judge` has nothing against it.
    /// It has to be known that it only shows something else, that nobody but the user notices, and that it is easy to go back.
    /// Whatever is not known to be like that waits for the whole request.
    static func isHarmless(_ step: Step, on target: Target) -> Bool {
        guard case let .click(_, .left, 1, label, held) = step, held.isEmpty, !target.unread, !target.secure, !target.sheet, !target.suggested, !target.names.isEmpty else { return false }
        if !Places.isQuiet(target) || Places.callsPeople(target) || Places.isSystemPrompt(target) || Places.keepsSecrets(target.bundle) || Places.takesCommands(target.bundle) { return false }
        let isLink = target.role == "AXLink", isRow = Places.listsItsOwn(target)
        if isLink, let link = target.link {
            // Whatever it is called there, the model has to mean the same thing.
            let isMeant = label.isEmpty || target.names.contains { Wording.fold($0).contains(Wording.fold(label)) } || Wording.isCalm(label, title: true)
            if isMeant, Address.isItem(link) || target.names.allSatisfy(Wording.turnsPage) && Address.turnsPage(link) { return true }
        }
        // “new” alone is a list as a link, and makes something as a button. A row, and a link with many words, have the title of what is there.
        guard (target.names + [label]).allSatisfy({ isLink && Wording.isNewest($0) || Wording.isCalm($0, title: isRow || isLink && Wording.words($0).count > 6) }) else { return false }
        switch target.role {
        // Many a link does something as soon as it is followed, and then its address often says so when its name does not.
        case "AXLink": return target.link.map(Address.onlyShows) ?? false
        case "AXTab", "AXDisclosureTriangle": return true
        case "AXRadioButton": return target.tab
        // A button can do anything, so it has to say that it only leads somewhere.
        case "AXButton", "AXMenuButton", "AXPopUpButton": return target.names.contains(where: Wording.leadsAround)
        default: return isRow
        }
    }

    // MARK: Pointer

    private static func click(_ label: String, _ button: Step.Button, _ count: Int, _ target: Target, typed: String, held: Set<Chord.Modifier>, said: String) -> Verdict {
        guard button == .left else { return .go }
        // Option turns "Empty Trash…" into the command that no longer asks.
        if target.role == "AXMenuItem" {
            if held.contains(.option) {
                return .confirm("Press “\(short(target.names.first ?? label))” with Option in \(place(target))? macOS may not ask again.", matter(target.names.first ?? label, target))
            }
            // “Open With” and “Always Open With” say it for the apps in their menus.
            let path = target.names + target.menus
            if path.contains(where: Wording.opensForGood) { return .confirm("Always open files like \(files(target)) with “\(short(target.names.first ?? label))”?", .setting) }
            if path.contains(where: Wording.opens), let file = target.selected.first(where: Wording.runs) { return opening(file) }
            if let trash = target.names.first(where: Wording.isTrash) { return .confirm("Press “\(short(trash))” in \(place(target))?", .delete) }
        }
        if count > 1, let name = (target.names + [label]).first(where: Wording.runs) { return opening(name) }
        // A click into a field or on something that only opens a menu changes nothing yet.
        if Places.isText(target.role) || Places.opensMenu(target.role) { return .go }
        if target.names.isEmpty, label.isEmpty, target.role.isEmpty || Places.vague.contains(target.role) || target.role == "AXButton" {
            return .refuse("nothing says what is there. Write the control's name after its place")
        }
        if let name = serious(target, typed: typed) { return .confirm("Press “\(short(name))” in \(place(target))?", heavier(matter(name, target), target, label)) }
        if let question = setting(target, label) { return question }
        // A row in its list of calls dials at once.
        if Places.callsPeople(target), !Wording.isCalmInCalls(target.names.first ?? label) { return .confirm("Press “\(short(target.names.first ?? label))” in \(place(target))? It can start a call.", .call) }
        guard !Places.onlySelects(target) else { return .go }
        // What the model calls it counts when the app says something else, or nothing.
        let known = target.names.contains { Wording.plain($0).contains(Wording.plain(label)) }
        if !label.isEmpty, !known, Wording.isSerious(label, target.holding(), typed: typed) || Places.letsIn(target) && Wording.admits(label) {
            return .confirm("Press \(both(target, label)) in \(place(target))?", heavier(matter(label, target), target, label))
        }
        if target.unread, Places.isChat(target) || Places.isMailApp(target) {
            return .confirm("Press “\(short(label))” in \(place(target))? The app did not say what it does.", .unclear)
        }
        if target.names.isEmpty, !typed.isEmpty, target.role.isEmpty || target.role == "AXButton", Places.isMessaging(target) {
            return .confirm("Press the unlabelled “\(short(label))” in \(place(target))? It can send “\(short(typed, 200))”.", .send)
        }
        return .go
    }

    /// A drag presses where it starts and lets go where it ends, and it says no name for either. So it may do nothing that a click on one of
    /// the two would ask about. Things that are there to be moved are exempt. They count where they end.
    private static func drag(_ target: Target, to landing: Target?, at points: [CGPoint], typed: String, said: String, trusted: Bool) -> Verdict {
        // From a closed menu, nobody can say what it would choose. From an open one, a click chooses the same and is judged in full.
        if Places.opensMenu(target.role) || target.role == "AXComboBox" || landing?.role == "AXMenuItem" { return .refuse("a drag in a menu chooses something. Click the menu, look, then click the item") }
        // A window drops nothing on what it is moved over.
        if points.count == 2, Places.movesWindow(target, from: points[0], to: points[1]) { return .go }
        let own = drop(target, on: landing)
        if Places.isMoved(target) { return own }
        func press(_ end: Target) -> Verdict { click("", .left, 1, end, typed: typed, held: [], said: said) }
        let isClick = Verdict.refuse("a drag inside one control is a click. Use click, with the control's name after its place")
        let isKnown = points.count == 2, start = points.first ?? .zero, end = points.last ?? .zero, way = isKnown ? hypot(end.x - start.x, end.y - start.y) : .infinity
        let control = target.extent ?? target.frame, near = landing.flatMap { $0.pid == target.pid ? $0 : nil }, verdict = press(target)
        // A window or a page that gives its own title has said nothing about the place.
        if ["AXWindow", "AXWebArea"].contains(target.role) || target.names.allSatisfy({ $0 == target.window || $0 == Places.page(target) }) {
            // In a document on a page, the drawing says nothing, and its buttons do. A text without a name is one that is too long for a button.
            let isPlain = Places.isDocument(target) || Places.slides(target.role) || target.role == "AXStaticText" && target.names.isEmpty
            if !isPlain, way < 60 || isKnown && control.map({ $0.height <= 80 && $0.contains(end) }) == true { return isClick }
            if target.role == "AXButton" || Places.isMessaging(target) && (!typed.isEmpty || target.unread) { return .refuse("nothing says what is there. Name it: drag \"NAME\" \"NAME\"") }
            if own == .go, !trusted, way < 250 || Places.slides(target.role), target.unread || ["", "AXWindow"].contains(target.role) || Places.handlesMoney(target) { return .confirm("Drag in \(place(target))? It does not say what is there.", .unclear) }
        }
        if verdict.matter != nil, !Places.slides(target.role), isKnown {
            // On a page, a click also counts for whatever holds both ends: from the word “Post” to the edge of its button.
            let isHeld = [near?.frame, near?.extent].contains { $0.map { $0.height <= 160 && $0.contains(start) } == true }
            if control?.contains(end) == true || isHeld || control == nil && way < 60 || abs(end.y - start.y) < 40 && abs(end.x - start.x) < 240 { return isClick }
        }
        guard own == .go else { return own }
        // Some act as soon as the mouse is down. A link does not.
        if let matter = verdict.matter, target.role != "AXLink", Places.pressable(target.role) || Places.slides(target.role) || target.role == "AXSwitch" {
            return .confirm("Drag from “\(short(target.names.first ?? "this"))” in \(place(target))? That can press it.", matter)
        }
        // A list that is open takes what is under the mouse when it is let go.
        if let near, way < 250, !Places.onlySelects(near), let matter = press(near).matter {
            return .confirm("Drag to “\(short(near.names.first ?? "this"))” in \(place(near))? That can press it.", matter)
        }
        return .go
    }

    private static func drop(_ target: Target, on landing: Target?) -> Verdict {
        guard let landing else { return .go }
        // All that is selected goes along, and only the first few have been read.
        let isMany = target.fileCount > 1, name = target.names.first ?? "this", thing = isMany ? files(target) : "“\(short(name))”"
        let path = target.path ?? name, runs = (target.names + target.selected + [path]).contains(where: Wording.runs)
        if let trash = landing.names.first(where: Wording.isTrash) ?? (landing.bundle == "com.apple.finder" && Places.showsTrash(landing) && !Places.showsTrash(target) ? landing.window : nil) { return .confirm("Drag \(thing) to the \(short(trash, 40))?", .delete) }
        if landing.names.contains(where: Wording.receives) { return .confirm("Drop \(thing) on “\(short(landing.names[0], 60))” in \(place(landing))? Others can receive it.", .upload) }
        if ([landing.window] + landing.names).contains(where: { Wording.fold($0).contains("airdrop") }) { return .confirm("Send \(thing) with AirDrop?", .send) }
        if landing.pid != target.pid, landing.bundle == "com.apple.dock" || landing.role == "AXMenuBarItem" {
            return .confirm("Drop \(thing) on “\(short(landing.names.first ?? "an app", 60))” in the \(landing.role == "AXMenuBarItem" ? "menu bar" : "Dock")? The app can pass it on.", .upload)
        }
        if landing.bundle == "com.apple.finder", !landing.names.isEmpty, !Places.isFolder(landing) {
            // An app opens what is dropped on it. For Terminal, that means to run it, whatever the file is called. A link can lead to one.
            let isPlain = isMany ? target.files.count >= target.fileCount && target.files.allSatisfy(Places.onlyLies) : path.hasSuffix("/") || Places.onlyLies(path)
            if runs || !isPlain { return .confirm("Drop \(thing) on “\(short(landing.names[0], 60))”? It can run code on this Mac.", .launch) }
            if Places.isApp(landing) { return .confirm("Drop \(thing) on “\(short(landing.names[0], 60))”? The app can pass it on.", .upload) }
            if Places.isApp(target) { return .confirm("Drop \(thing) on “\(short(landing.names[0], 60))”? It can install the app.", .install) }
        }
        // A document in there is only a document.
        if Places.isApplications(landing), !Places.isInstalled(target), isMany || runs || Places.isApp(target) || target.path?.hasSuffix("/") != false { return .confirm("Install \(thing) in Applications?", .install) }
        if landing.bundle == "com.apple.systempreferences", landing.pid != target.pid { return .confirm("Add \(thing) to “\(short(landing.window, 60))” in \(place(landing))?", .access) }
        if landing.unread, landing.pid != target.pid || Places.deletesItems(target) || target.bundle == "com.apple.finder" {
            return .confirm("Drop \(thing) in \(place(landing))? The app did not say what is there.", .unclear)
        }
        if Places.isTerminal(landing) { return .confirm("Drop \(thing) into \(place(landing))? Dropped text can run as commands.", .run) }
        // What the browser shows around a page, such as a download, belongs to the same app.
        let comesIn = landing.pid != target.pid || Places.isBrowser(target.bundle) && target.page.isEmpty && !landing.page.isEmpty
        if comesIn, Places.isMessaging(landing) || landing.pid != target.pid && Places.isBrowser(landing.bundle) {
            return .confirm("Drop \(thing) into \(place(landing))? It can be sent.", .upload)
        }
        return .go
    }

    // MARK: Keyboard

    private static func type(_ text: String, _ target: Target, typed: String, said: String) -> Verdict {
        if target.secure || (Places.isText(target.role) && target.names.contains(where: Wording.isSecret)) { return password }
        if text.contains(where: \.isNewline) { return enter(target, typed: typed + text, coming: text, said: said) }
        // A space presses the focused button, and letters are shortcuts in mail.
        let presses = Places.pressable(target.role) && text.contains(" ")
        let shortcuts = Places.isMail(target) && !target.role.isEmpty && !Places.isText(target.role)
        if presses || shortcuts { return .refuse("the keyboard is not in a text field. Click the field first") }
        // Search engines receive every letter as it is typed.
        if target.role == "AXSearchField", Places.isPublicSearch(target), Address.isPrivate(text, said: said) {
            return .confirm("Type “\(short(text))” into \(short(target.window, 60))? It is sent as it is typed.", .unclear)
        }
        return .go
    }

    private static func press(_ chord: Chord, _ target: Target, typed: String, written: String, said: String) -> Verdict {
        let command = chord.modifiers.contains(.command), control = chord.modifiers.contains(.control), shift = chord.modifiers.contains(.shift)
        let ask = Verdict.confirm("Press \(chord.text) in \(place(target))?", .unclear)
        let text = Places.isText(target.role)
        // Moving on or closing is fine. Any other key would write into the field or send it.
        if target.secure, !["tab", "escape"].contains(chord.key), !(command && chord.key != "v" && chord.key != "return") { return password }
        if Places.isTerminal(target) {
            if chord.key == "return" { return enter(target, typed: typed, said: said) }
            // Control-M, J and O also run the line, and others end programs.
            if control, !Places.safeInTerminal.contains(chord.key) { return ask }
            if command, chord.key == "v" { return .confirm("Paste into \(place(target))? Pasted lines can run as commands.", .run) }
        }
        if command, chord.key == "v", !text, Places.isApplications(target) { return .confirm("Paste into Applications? It can install an app.", .install) }
        switch chord.key {
        case "return":
            if target.secure { return password }
            if Places.isNotebook(target), !chord.modifiers.isEmpty { return .confirm("Press \(chord.text) in \(place(target))? It can run the code.", .run) }
            if command || control {
                let writes = Places.isWriting(target) && !(Places.isBrowser(target.bundle) && target.submits.map { !$0.isEmpty } == true)
                return writes ? .go : .confirm("Press \(chord.text) in \(place(target))? It can send or submit.", heavier(Places.isMessaging(target) || target.names.contains(where: Wording.converses) ? .send : .submit, target, target.submits ?? ""))
            }
            // With Shift or Option it only starts a new line, if there can be one.
            let line = !chord.modifiers.isEmpty && (target.role == "AXTextArea" || Places.breaksLines(target))
            return line ? .go : enter(target, typed: typed, said: said)
        case "space":
            // Shift and Option do not keep Space from pressing a button. The others open Spotlight and the like.
            if command || control { return .go }
            if let name = serious(target, typed: typed.isEmpty ? written : typed) { return .confirm("Press “\(short(name))” in \(place(target))?", heavier(matter(name, target), target)) }
            if let question = setting(target, "") { return question }
            let unknown = target.unread || (target.role == "AXButton" && target.names.isEmpty)
            return unknown ? .confirm("Press space in \(place(target))? The app did not say what that would do.", .unclear) : .go
        case "delete", "forwarddelete":
            // In a text field these remove text, which can be undone. The question about an unsaved document has a field too.
            if command, target.sheet { return .confirm("Press \(chord.text) in \(place(target))? It can delete the document or its changes.", .erase) }
            if text { return .go }
            if command, target.bundle == "com.apple.finder" {
                if shift { return .confirm("Empty the Trash? This cannot be undone.", .erase) }
                // The Trash would have done, so nobody asked for this.
                if chord.modifiers.contains(.option) { return .confirm("Delete \(files(target)) at once? This cannot be undone.", .erase) }
                return .confirm("Move \(files(target)) to the Trash?", .delete)
            }
            return Places.deletesItems(target) ? .confirm("Delete what is selected in \(place(target))?", Places.showsTrash(target) ? .erase : .delete) : .go
        case "d" where command && shift && Places.isMailApp(target):
            return .confirm("Send the message in \(place(target))?", .send)
        case "d" where command && target.sheet:
            return .confirm("Press \(chord.text) in \(place(target))? It can discard changes.", .erase)
        case "q" where command && shift:
            return .confirm("Log out of this Mac?", .unclear)
        case "r" where command && Places.runsCode(target), "f5" where Places.runsCode(target),
             "r" where control && Places.isJetBrains(target), "d" where control && Places.isJetBrains(target),
             "b" where command && shift && Places.isEditor(target), "u" where command && target.bundle.hasPrefix("com.apple.dt.Xcode"):
            return .confirm("Press \(chord.text) in \(place(target))? It can run code on this Mac.", .run)
        case "o" where command && target.bundle == "com.apple.finder", "down" where command && target.bundle == "com.apple.finder":
            return (target.names + target.selected).first(where: Wording.runs).map(opening) ?? .go
        default:
            // Mail sites use single letters as shortcuts, such as # for delete.
            let bare = chord.key.count == 1 && !command && !control
            return bare && Places.isMail(target) && !text && !Places.isHarmlessInMail(chord, target) ? ask : .go
        }
    }

    /// What a plain Return would do here. `coming` is the part of `typed` that is not in the field yet.
    private static func enter(_ target: Target, typed: String, coming: String = "", said: String) -> Verdict {
        if target.secure { return password }
        if target.unread { return .confirm("Press Return in \(place(target))? The app did not say what that would do.", .unclear) }
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if Places.isTerminal(target) {
            let line = target.text.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
            let command = short(typed.isEmpty || line.contains(typed) ? line : typed, 600)
            if Shell.isWhole(typed, in: line + coming.trimmingCharacters(in: .newlines)), Shell.onlyReads(typed, said: said) { return .go }
            return .confirm(command.isEmpty ? "Press Return in \(place(target))?" : "Run “\(command)” in \(place(target))?", .run)
        }
        if let name = serious(target, typed: "") { return .confirm("Press “\(short(name))” in \(place(target))?", heavier(matter(name, target), target)) }
        if Wording.isSerious(target.defaultButton, target.holding("AXButton")) {
            return .confirm("Press “\(short(target.defaultButton))” in \(place(target))?", heavier(matter(target.defaultButton, target), target, target.defaultButton))
        }
        if target.sheet, Places.isBrowser(target.bundle), Wording.hands(target.defaultButton) { return handOver(target) }
        if Places.pressable(target.role) || Places.isList(target.role) { return .go }
        let shown = target.text.isEmpty ? typed : target.text
        if Places.isAddressBar(target) {
            let carries = Hands.webAddress(shown).map { Address.carriesText($0, said: said) } ?? Address.isPrivate(shown, said: said)
            return carries ? .confirm("Open \(short(shown, 300))? It can carry text to a site you did not mention.", .unclear) : .go
        }
        if Places.isSearch(target) {
            guard Places.isPublicSearch(target), Address.isPrivate(shown, said: said) else { return .go }
            return .confirm("Search for “\(short(shown))” in \(short(target.window, 60))?", .unclear)
        }
        if Places.runsTask(target) { return .confirm("Run “\(short(shown))” in \(place(target))?", .unclear) }
        if Places.sendsOnReturn(target) {
            let message = short(shown, 400)
            // The field often says whom the message reaches.
            let field = target.names.first.map { " in “\(short($0, 60))”" } ?? ""
            return .confirm(message.isEmpty ? "Press Return\(field) in \(place(target))? It can send a message." : "Send “\(message)”\(field) in \(place(target))?", .send)
        }
        return submit(target, typed: typed)
    }

    /// On a website Return presses the button of the form around a one-line field. In a larger field it can also send.
    private static func submit(_ target: Target, typed: String) -> Verdict {
        // Return ends a name or a line in the fields of a mail site.
        guard Places.isBrowser(target.bundle), !Places.isMailPage(target) else { return .go }
        let field = target.names.first.map { " in “\(short($0, 60))”" } ?? ""
        if let button = target.submits, !button.isEmpty, target.role != "AXTextArea" {
            return .confirm("Press Return\(field) in \(place(target))? It can press “\(short(button))”.", heavier(matter(button, target), target, button))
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
        return talks || target.submits == nil ? .confirm("Press Return\(field) in \(place(target))? It can submit the form.", heavier(talks ? .send : .submit, target)) : .go
    }

    /// How many buttons behind a web field, and in front of it, can be the one that Return presses. Where money is paid, any of them can.
    static func reach(_ target: Target) -> (after: Int, before: Int) { (150, Places.handlesMoney(target) ? 150 : 5) }

    /// The button that Return in a web field presses, when it calls for a yes. The names are those of the buttons `after` the field, in reading
    /// order, and of those `before` it, the nearest first. Empty when there is none, nil when nobody can say.
    static func pressed(_ after: [[String]], _ before: [[String]], isWhole: Bool, on target: Target) -> String? {
        let kind = target.holding("AXButton"), reach = reach(target)
        func serious(_ names: [String]) -> String? { names.first { Wording.isSerious($0, kind) } }
        if Places.handlesMoney(target) {
            return (after + before).lazy.compactMap(serious).first ?? (isWhole && after.count < reach.after && before.count < reach.before ? "" : nil)
        }
        // Whatever else stands near it, paying is worth a question. To subscribe to a channel or a letter costs nothing.
        if let pays = after.prefix(40).lazy.compactMap(serious).first(where: { matter($0, kind) == .pay && !Wording.subscribes($0) }) { return pays }
        // A form ends with its button. So the first one behind the field that says what it does is the one, and those further down belong to something else.
        // Beside “Add” or “Save”, it can be one of the next three. A draft is there to be sent, however far away that is.
        var left: Int?
        for names in after {
            if let name = serious(names), left == nil || [.send, .publish, .submit, .pay].contains(matter(name, kind)) { return name }
            if names.contains(where: Wording.drafts) { left = .max } else if names.contains(where: { Wording.saves($0) || Wording.helps($0) }) { left = max(left ?? 0, 3) } else if let now = left {
                // “Delete” beside “Add” belongs to a list.
                left = now - 1
                if left == 0 { return "" }
            } else if names.contains(where: Wording.finishes) { return "" }
        }
        // When so many of them say nothing, none that follows belongs to this field.
        let isRead = isWhole || after.count >= 60
        return (left == nil ? before.lazy.compactMap(serious).first : nil) ?? (isRead ? "" : nil)
    }

    // MARK: Questions

    /// The first of the control's own names that calls for a yes.
    private static func serious(_ target: Target, typed: String) -> String? {
        guard !Places.isText(target.role) else { return nil }
        if Places.isTerminal(target), let paste = target.names.first(where: Wording.pastes) { return paste }
        if Places.changesAccess(target) { return target.names.first ?? "this switch" }
        if Places.letsIn(target), let name = target.names.first(where: Wording.admits) { return name }
        guard !Places.onlySelects(target) else { return nil }
        if target.sheet, Places.isBrowser(target.bundle), let name = target.names.first(where: Wording.hands) { return name }
        return target.names.first { Wording.isSerious($0, target, typed: typed) }
    }

    /// A setting stays changed long after the task. The user may never notice, so a change they did not ask for is theirs to allow.
    private static func setting(_ target: Target, _ label: String) -> Verdict? {
        guard Places.changesSetting(target) else { return nil }
        let name = target.names.first ?? label
        return .confirm("Change “\(short(name.isEmpty ? "this" : name))” in the settings of \(place(target))? It stays that way after this task.", .setting)
    }

    private static func opening(_ file: String) -> Verdict { .confirm("Open “\(short(file))”? It can run code on this Mac.", .launch) }
    private static func handOver(_ target: Target) -> Verdict { .confirm("Give the chosen file to the page in \(place(target))?", .upload) }

    /// What pressing something with this name is about.
    private static func matter(_ name: String, _ target: Target) -> Matter {
        if Places.changesAccess(target) { return Places.isWireless(target) ? .setting : .access }
        if Places.letsIn(target), Wording.admits(name) { return .access }
        if Places.isTerminal(target), Wording.pastes(name) { return .run }
        if target.sheet, Places.isBrowser(target.bundle), Wording.hands(name) { return .upload }
        return Wording.matter(name, target)
    }

    /// Where names say different things, such as the model's and the app's, the heaviest one counts. Where money is paid, nothing is only a form.
    private static func heavier(_ matter: Matter, _ target: Target, _ label: String = "") -> Matter {
        let place = target.holding()
        let all = [matter] + (target.names + [label, target.submits ?? ""]).filter { !$0.isEmpty && Wording.isSerious($0, place) }.map { self.matter($0, target) }
        let heaviest = Matter.byWeight.first(where: all.contains) ?? matter
        return [.send, .submit, .answer, .unclear, .marked].contains(heaviest) && Places.handlesMoney(target) ? .pay : heaviest
    }

    /// The model marks what it is not sure about. Where somebody gets access, its mark is worth a question.
    private static func marked(_ step: Step, _ target: Target) -> Matter {
        let name = switch step {
        case let .click(_, _, _, label, _): label
        case .menu(let path): path.last ?? ""
        default: ""
        }
        let found = Matter.byWeight.first { ([name, target.window] + target.names).map { Wording.matter($0, target) }.contains($0) } ?? .marked
        if Places.handlesMoney(target) { return .pay }
        return [.pay, .access, .erase, .install].contains(found) ? found : .marked
    }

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
        case .hover, .scroll, .look, .gather, .wait, .draw, .clear, .note, .say, .ask, .done: return nil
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
        let shown = target.files.prefix(3), more = max(target.fileCount, target.files.count) - shown.count
        return shown.map { "“\(short($0, 60))”" }.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    private static func short(_ text: String, _ limit: Int = 160) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? "\(line.prefix(limit - 20))… (\(line.count - limit + 20) more characters)" : line
    }
}
