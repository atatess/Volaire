import AppKit
import SwiftUI
import VolaireLive

/// The small bubble in which Volaire answers, asks and says what it is doing. It never takes the keyboard,
/// stays out of the way of what it is about, and goes away by itself once there was time to read it.
@MainActor
final class Bubble {
    struct Speech: Equatable {
        enum Kind: Equatable {
            /// Said on the way, or an answer that is still being written.
            case passing
            case answer, problem
            /// Volaire waits for words.
            case question
            /// One step waits for a yes. The number belongs to this question alone.
            case confirm(Int)
        }
        var text: String
        var kind: Kind
        /// How long it took, or why a spoken yes did not count.
        var note = ""
        /// The request it belongs to.
        var number = 0
        /// How the user can say yes without the mouse.
        var key: String?
    }

    /// What it shows. Nil when it is closed.
    private(set) var speech: Speech?
    /// The newest answer, for reading it once more.
    private(set) var last: Speech?
    var decide: ((Bool, Int) -> Void)?
    /// The user wants to write an answer.
    var reply: (() -> Void)?
    /// Told where the bubble is now, in global points from the top left.
    var moved: ((CGRect) -> Void)?
    /// A new one for every bubble. The one before may still be fading, and would take the next words with it.
    private var panel: BubblePanel?
    private var letsThrough = false
    private var closing: Task<Void, Never>?
    private var isHovered = false
    /// When it may close.
    private var until = Date.distantFuture
    /// A result is new, and nothing says yet that somebody has seen it.
    private var isUnseen = false
    /// When it came, and whether the user had been away for a while by then.
    private var came = (at: Date.distantPast, unwatched: false)
    /// Whether the user is likely to look at the screen right now.
    var isWatched: (() -> Bool)?
    private var signs: Any?
    private var moves: (any NSObjectProtocol)?
    /// It grows away from what it is about.
    private var growsUp = false
    private var escape: Any?

    var isOpen: Bool { panel?.isVisible == true }
    /// In global points from the top left.
    var frame: CGRect? { isOpen ? panel.flatMap { Self.flipped($0.frame) } : nil }

    // MARK: Showing

    /// How large it will be. A text that is still being written gets a little more room.
    func size(for speech: Speech) -> CGSize {
        var size = BubbleView.size(of: speech)
        if speech.kind == .passing { size = CGSize(width: max(size.width, BubbleView.widest + 2 * BubbleView.edge.width), height: max(size.height, 96)) }
        return size
    }

    /// `place` is in global points from the top left, and may be larger than the bubble. `above` means that it ends where the place ends.
    /// `brightness` is what the screen has there.
    func open(_ speech: Speech, at place: CGRect, above: Bool, over brightness: Double? = nil) {
        if isOpen { dismiss() }
        let panel = BubblePanel()
        self.panel = panel
        panel.ignoresMouseEvents = letsThrough
        if let brightness { look(over: brightness) }
        growsUp = above
        let size = BubbleView.size(of: speech)
        let left = place.minX, top = above ? place.maxY - size.height : place.minY
        panel.setFrame(Self.flipped(CGRect(x: left, y: top, width: size.width, height: size.height)), display: false)
        fill(speech)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
            panel.animator().alphaValue = 1
        }
        escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // A question is answered with a no, and that is not one yet.
            guard event.keyCode == 53, event.cgEvent.map(Self.isOwn) != true else { return }
            MainActor.assumeIsolated { if case .confirm = self?.speech?.kind {} else { self?.close(byUser: true) } }
        }
        signs = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard event.cgEvent.map(Self.isOwn) != true else { return }
            MainActor.assumeIsolated { self?.sawUser() }
        }
        // The user can drag it away.
        moves = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.moved?(self.frame ?? .null) } }
        }
        moved?(frame ?? .null)
    }

    /// Glass takes on what is behind it. Black words on a dark app would be hard to read, whatever the Mac is set to.
    static func look(over brightness: Double?) -> NSAppearance.Name? {
        guard let brightness else { return nil }
        return brightness < 0.42 ? .darkAqua : brightness > 0.58 ? .aqua : nil
    }

    func look(over brightness: Double) { panel?.appearance = Self.look(over: brightness).flatMap(NSAppearance.init(named:)) }

    private nonisolated static func isOwn(_ event: CGEvent) -> Bool { UserWatch.isOwn(event) }

    /// Where the open bubble would be with these words in it.
    func frame(for speech: Speech) -> CGRect? {
        guard let panel, isOpen else { return nil }
        let size = BubbleView.size(of: speech)
        var frame = Self.flipped(panel.frame)
        if growsUp { frame.origin.y = frame.maxY - size.height }
        // Words that are added must not make it narrower and wider all the time.
        frame.size = CGSize(width: speech.kind == .passing && self.speech?.kind == .passing ? max(size.width, frame.width) : size.width, height: size.height)
        if let area = panel.screen.map({ Self.flipped($0.visibleFrame) }) {
            frame.origin.x = max(area.minX + 8, min(frame.minX, area.maxX - frame.width - 8))
            frame.origin.y = max(area.minY + 8, min(frame.minY, area.maxY - frame.height - 8))
        }
        return frame
    }

    /// More words for the open bubble, or a new ending.
    func update(_ speech: Speech) {
        guard let panel, let frame = frame(for: speech) else { return }
        if Self.flipped(frame) != panel.frame { panel.setFrame(Self.flipped(frame), display: true) }
        fill(speech)
        moved?(self.frame ?? .null)
    }

    private func fill(_ speech: Speech) {
        self.speech = speech
        if speech.kind == .answer || speech.kind == .question || speech.kind == .problem { last = speech }
        panel?.show(BubbleView(speech: speech, width: panel?.frame.width ?? 0, close: { [weak self] in self?.close(byUser: true) }, decide: { [weak self] yes, id in self?.decide?(yes, id) },
                               reply: { [weak self] in self?.reply?() }, hover: { [weak self] in self?.hovered($0) }))
        until = Self.reading(speech).map { Date() + $0 } ?? .distantFuture
        isUnseen = speech.kind == .answer || speech.kind == .problem
        came = (Date(), isWatched?() == false)
        wait()
    }

    /// Somebody moves the mouse or types.
    func sawUser() {
        guard isUnseen, let speech else { return }
        isUnseen = false
        // Whoever comes back to it has not read a word yet.
        let isBack = came.unwatched || Date().timeIntervalSince(came.at) > 20
        until = max(until, Date() + (isBack ? Self.reading(speech) ?? 0 : 2.5))
        wait()
    }

    /// Clicks go through it for a moment, to what is under it.
    func letThrough(_ on: Bool) {
        letsThrough = on
        panel?.ignoresMouseEvents = on
    }

    /// Another account comes next.
    func forget() { last = nil }

    // MARK: Closing

    /// Told when it closes without anything new to show, and whether the user did it.
    var closed: ((Speech, _ byUser: Bool) -> Void)?

    /// How long someone needs to see it and read it. Nil for what waits for the user.
    static func reading(_ speech: Speech) -> TimeInterval? {
        let words = Double(speech.text.split(whereSeparator: \.isWhitespace).count)
        return switch speech.kind {
        case .question, .confirm: nil
        // While the work goes on, the next words may be a long time away.
        case .passing: 4 + words * 0.35
        case .answer: min(60, max(3.5, 2.5 + words * 0.4))
        case .problem: min(60, max(9, 4 + words * 0.4))
        }
    }

    private func hovered(_ on: Bool) {
        isHovered = on
        if on { sawUser() }
        if !on, until != .distantFuture { until = max(until, Date() + 2.5) }
    }

    /// Whoever has gone for a coffee finds the result when they are back.
    private var end: Date { isUnseen ? .distantFuture : until }

    private func wait() {
        closing?.cancel()
        guard end != .distantFuture else { return }
        closing = Task { [weak self] in
            while !Task.isCancelled, let self, isHovered || end > Date() {
                try? await Task.sleep(for: .seconds(isHovered ? 0.5 : max(0.05, end.timeIntervalSinceNow)))
            }
            if !Task.isCancelled { self?.close(byUser: false) }
        }
    }

    func close(byUser: Bool) {
        guard let speech else { return }
        dismiss()
        closed?(speech, byUser)
    }

    /// Without a word to anyone, because something else is to be seen now.
    func dismiss() {
        closing?.cancel()
        [escape, signs].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        moves.map(NotificationCenter.default.removeObserver)
        moves = nil
        (escape, signs, speech, isHovered, isUnseen) = (nil, nil, nil, false, false)
        moved?(.null)
        guard let panel else { return }
        self.panel = nil
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
            panel.animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } }
    }

    /// Between AppKit's places, which count from the bottom left of the main screen, and the ones events use.
    static func flipped(_ rect: CGRect) -> CGRect {
        guard let main = NSScreen.screens.first else { return rect }
        return CGRect(x: rect.minX, y: main.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Never takes the keyboard. The user can put it somewhere else with the mouse.
private final class BubblePanel: NSPanel {
    private final class Host: NSHostingView<BubbleView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    private var host: Host?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Over everything that Volaire draws. A drawing could otherwise hide a question, or change what it seems to say.
        level = NSWindow.Level(Stage.level.rawValue + 1)
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        title = "Volaire"
    }

    override var canBecomeKey: Bool { false }

    func show(_ view: BubbleView) {
        if let host { host.rootView = view } else {
            let host = Host(rootView: view)
            host.sizingOptions = []
            host.safeAreaRegions = []
            contentView = host
            self.host = host
        }
        invalidateShadow()
    }
}

struct BubbleView: View {
    let speech: Bubble.Speech
    var width: CGFloat = 0
    var close: () -> Void = {}
    var decide: (Bool, Int) -> Void = { _, _ in }
    var reply: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }
    @State private var isHovered = false

    // MARK: Measures

    private static let font = NSFont.systemFont(ofSize: 14), small = NSFont.systemFont(ofSize: 11)
    static let widest: CGFloat = 340, edge = CGSize(width: 16, height: 12)
    private static let tallest: CGFloat = 340

    private static func measure(_ text: String, _ font: NSFont, within width: CGFloat = widest) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let size = NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    private static func isConfirm(_ speech: Bubble.Speech) -> Bool { if case .confirm = speech.kind { true } else { false } }

    /// Worked out ahead, so the window has its size before anything is drawn.
    static func size(of speech: Bubble.Speech) -> CGSize {
        let words = measure(shown(speech), font), note = measure(speech.note, small)
        let least: CGFloat = isConfirm(speech) ? 236 : speech.kind == .question ? 170 : 60
        // SwiftUI breaks lines a little earlier than this measures.
        let wide = min(widest, max(least, max(words.width + 6, note.width + 6))) + mark(speech)
        var tall = min(tallest, measure(shown(speech), font, within: wide - mark(speech) - 6).height + 4)
        if isConfirm(speech) { tall += 31 + (note.height > 0 ? measure(speech.note, small, within: wide).height + 6 : 0) } else if !footnote(speech).isEmpty { tall += 20 }
        return CGSize(width: wide + 2 * edge.width, height: tall + 2 * edge.height)
    }

    private static func mark(_ speech: Bubble.Speech) -> CGFloat { speech.kind == .problem ? 24 : 0 }
    private static func footnote(_ speech: Bubble.Speech) -> String {
        switch speech.kind {
        case .question: "Click to write the answer"
        case .answer, .problem: speech.note
        case .passing, .confirm: ""
        }
    }

    // MARK: Words

    /// Only `[site](address)` has a meaning. Everything else is shown as it is, stars and all.
    /// Whatever a link is called, it says where it leads.
    static func written(_ speech: Bubble.Speech) -> AttributedString {
        // The names in a question come from the screen, and anybody can give a button one that looks like a link.
        guard !isConfirm(speech) else { return AttributedString(speech.text) }
        var all = AttributedString(), rest = speech.text[...]
        while let link = rest.firstMatch(of: #/\[([^\[\]]+)\]\((https?:\/\/(?:[^\s()]|\([^\s()]*\))+)\)/#) {
            all += AttributedString(rest[..<link.range.lowerBound])
            rest = rest[link.range.upperBound...]
            guard let site = Pilot.site(String(link.2)) else {
                all += AttributedString(link.0)
                continue
            }
            var name = AttributedString([site, "www." + site].contains(link.1.lowercased()) ? String(link.1) : "\(link.1) (\(site))")
            name.link = URL(string: String(link.2))
            name.underlineStyle = .single
            name.foregroundColor = Color(nsColor: Look.ink)
            all += name
        }
        return all + AttributedString(rest)
    }

    static func shown(_ speech: Bubble.Speech) -> String { String(written(speech).characters) }

    // MARK: View

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if speech.kind == .problem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 16).accessibilityLabel("Problem") }
                words
            }
            if case .confirm(let id) = speech.kind { confirm(id) } else if !Self.footnote(speech).isEmpty { footer }
        }
        .padding(.horizontal, Self.edge.width).padding(.vertical, Self.edge.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) { if isHovered, !Self.isConfirm(speech) { tools } }
        .glass(in: .rect(cornerRadius: 18, style: .continuous), ground: 0.35)
        .onTapGesture { if speech.kind == .question { reply() } }
        .onHover { isHovered = $0; hover($0) }
        .tint(Color(nsColor: Look.purple))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Volaire")
        .accessibilityActions { if speech.kind == .question { Button("Write the answer", action: reply) } }
    }

    @ViewBuilder private var words: some View {
        let text = Text(Self.written(speech)).font(.system(size: 14, weight: Self.isConfirm(speech) ? .medium : .regular))
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        if Self.measure(Self.shown(speech), Self.font).height + 4 > Self.tallest { ScrollView { text } } else { text }
    }

    private var footer: some View {
        Text(verbatim: Self.footnote(speech)).font(.system(size: 11)).foregroundStyle(Look.quiet).lineLimit(1).frame(height: 14)
    }

    /// Only while the pointer is there, over the end of the first line.
    private var tools: some View {
        HStack(spacing: 2) {
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.shown(speech), forType: .string)
            }
            .help("Copy")
            Button("Close", systemImage: "xmark", action: close).help("Close")
        }
        .labelStyle(.iconOnly).buttonStyle(ToolStyle())
        .padding(3)
        .background(.thickMaterial, in: .capsule)
        .padding(6)
    }

    private struct ToolStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 10.5, weight: .semibold)).foregroundStyle(configuration.isPressed ? AnyShapeStyle(.primary) : AnyShapeStyle(Look.quiet))
                .frame(width: 22, height: 18).contentShape(.rect)
        }
    }

    /// The bubble never has the keyboard, and macOS draws its own buttons grey then.
    private struct AnswerStyle: ButtonStyle {
        var isMain = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12).frame(height: 26)
                .foregroundStyle(isMain ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(isMain ? AnyShapeStyle(Color(nsColor: Look.deep)) : AnyShapeStyle(.quaternary), in: .capsule)
                .opacity(configuration.isPressed ? 0.7 : 1).contentShape(.capsule)
        }
    }

    private func confirm(_ id: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !speech.note.isEmpty { Text(verbatim: speech.note).font(.system(size: 11)).foregroundStyle(Look.quiet).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Don’t") { decide(false, id) }.buttonStyle(AnswerStyle())
                Button { decide(true, id) } label: {
                    HStack(spacing: 6) {
                        Text("Go ahead")
                        if let key = speech.key { Text(verbatim: key).opacity(0.75) }
                    }
                }
                .buttonStyle(AnswerStyle(isMain: true))
                .help("Allow this one step")
            }
        }
    }
}

extension View {
    /// See-through, with a breath of purple. `ground` is how much is put behind words, so that they can be read over anything.
    @ViewBuilder func glass(in shape: some Shape, ground: Double = 0) -> some View {
        if #available(macOS 26, *) {
            background(Color(nsColor: Look.ground).opacity(ground), in: shape).glassEffect(.regular.tint(Color(nsColor: Look.purple).opacity(0.10)), in: shape)
        } else {
            background(Color(nsColor: Look.purple).opacity(0.08), in: shape)
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.25), lineWidth: 1))
        }
    }
}
