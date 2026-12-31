import AVFoundation
import Observation
import SwiftUI
import VolaireAX

/// The first launch: what Volaire needs before it can do anything, one thing at a time.
/// It looks at what macOS allows rather than at what was clicked, so it goes on at the right place after a restart.
@MainActor @Observable
final class Welcome {
    enum Step: Int, CaseIterable { case hands, eyes, mind, ears }

    enum Page: Equatable {
        /// It still runs from the disk image.
        case astray
        case hello
        case need(Step)
        case ready
    }

    /// What there is already, and how to get the rest. Tests and pictures have their own.
    struct Access {
        var has: @MainActor (Step) -> Bool
        /// Asks macOS or the user's browser. `again` is every time after the first.
        var ask: @MainActor (Step, _ again: Bool) -> Void
        /// What a copy would have that opens now. macOS lets one that was already open see the screen only then, and that one can also miss that it was allowed hands.
        /// Nil if nobody could say.
        var hasAfterReopening: @Sendable () async -> Set<Step>? = { nil }
        /// Some apps only, not all.
        var isLimited: @MainActor () -> Bool = { false }
        /// Takes Volaire off the list for its hands, with whatever macOS has noted there.
        var leaveList: @Sendable () async -> Void = {}
        var lists = Lists()
        /// Says whether the new copy has started. It closes this one.
        var reopen: @MainActor () async -> Bool = { true }
        /// Shows where the app has to be dragged from.
        var showImage: @MainActor () -> Void = {}
        /// Waits in the browser, and what went wrong there.
        var connecting: @MainActor () -> (isWaiting: Bool, problem: String?) = { (false, nil) }
        var cancel: @MainActor () -> Void = {}
        var earsRefused: @MainActor () -> Bool = { false }
    }

    let steps: [Step]
    let isAstray: Bool
    /// The keys that bring up the field, as signs. They can change while another copy still holds them.
    @ObservationIgnored let keys: () -> String?
    private(set) var page: Page {
        didSet {
            guard page != oldValue else { return }
            (waiting, isStuck, askedLast) = (nil, false, .now)
            if page == .ready { whenReady?() }
        }
    }
    private(set) var done: Set<Step> = []
    private(set) var asked: Set<Step> = []
    /// A new copy would have this one.
    private var waiting: Step?
    var mustReopen: Bool { waiting.map { page == .need($0) } == true }
    /// It was asked for a while ago, and nothing has happened.
    private(set) var isStuck = false
    private(set) var isReopening = false
    private(set) var earsRefused = false
    /// The plane leaves the window.
    private(set) var isLeaving = false
    @ObservationIgnored let access: Access
    @ObservationIgnored var patience = Duration.seconds(10)
    /// How long it takes to find a switch, and for macOS to pass it on.
    @ObservationIgnored var stuckAfter = Duration.seconds(12)
    @ObservationIgnored var delay = Duration.seconds(2)
    @ObservationIgnored private var askedLast: ContinuousClock.Instant?
    /// The user has gone through it, or has closed the window.
    @ObservationIgnored var ended: ((_ isReady: Bool) -> Void)?
    /// Something was allowed in another app, so the window should come back to the front.
    @ObservationIgnored var gotOn: (() -> Void)?
    /// Nothing is missing any more.
    @ObservationIgnored var whenReady: (() -> Void)?
    @ObservationIgnored private var declined: Set<Step> = []
    @ObservationIgnored private var greeted: Bool
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(hears: Bool, isAstray: Bool = false, keys: @escaping () -> String? = { "⌥⇧Space" }, access: Access) {
        steps = hears ? Step.allCases : [.hands, .eyes, .mind]
        self.isAstray = isAstray
        self.keys = keys
        self.access = access
        let done = Set(steps.filter(access.has))
        (self.done, page) = (done, .hello)
        // Whoever comes back after a restart has been greeted.
        greeted = !done.isEmpty
        page = next
        earsRefused = access.earsRefused()
    }

    /// Only somebody who has not set it up yet should see it, and whoever has begun should see the end. `hasSignIn` is a saved one, which may still have to be renewed.
    static func isDue(wasThrough: Bool, hasBegun: Bool, isAstray: Bool, hands: Bool, eyes: Bool, hasSignIn: Bool) -> Bool {
        isAstray || !wasThrough && (hasBegun || !(hands && eyes && hasSignIn))
    }

    /// Opened from its disk image. Then macOS may also run it at a hidden place, which changes every time. An app on another drive is at home there.
    static func isAstray(_ app: URL) -> Bool {
        app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") && (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }

    private var next: Page {
        if isAstray { return .astray }
        if !greeted { return .hello }
        return steps.first { !done.contains($0) && !declined.contains($0) }.map(Page.need) ?? .ready
    }

    /// How many stops the plane has behind it.
    var passed: Int {
        switch page {
        case .astray, .hello: 0
        case .need(let step): steps.firstIndex(of: step) ?? 0
        case .ready: steps.count
        }
    }

    func start() {
        watch = Task { [weak self] in
            var turn = 0
            while !Task.isCancelled {
                self?.refresh()
                // This costs more than the rest, so not at the same pace for somebody who has gone to lunch.
                if turn % (turn < 400 ? 3 : 20) == 0 { await self?.askAnother() }
                turn += 1
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func stop() { watch?.cancel() }

    /// Another process has to look, because macOS tells this one what was true when it started.
    /// About the hands it says more later, but if that gets lost, this one would wait for ever.
    private func askAnother() async {
        guard case .need(let step) = page, step == .hands || step == .eyes, asked.contains(step), !mustReopen, !isReopening else { return }
        if step == .hands, !isStuck, let askedLast, askedLast.duration(to: .now) > stuckAfter { isStuck = true }
        guard await access.hasAfterReopening()?.contains(step) == true else { return }
        let end = ContinuousClock.now + delay
        while step == .hands, !access.has(step), .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        refresh()
        guard !Task.isCancelled, page == .need(step), !isReopening else { return }
        waiting = step
        gotOn?()
    }

    func refresh() {
        let now = Set(steps.filter(access.has)), isMore = !now.subtracting(done).isEmpty
        if now != done { done = now }
        if access.earsRefused() != earsRefused { earsRefused.toggle() }
        if next != page { page = next }
        if isMore, page != .hello { gotOn?() }
    }

    /// The one big button.
    func go() {
        switch page {
        case .astray: access.showImage()
        case .hello:
            greeted = true
            page = next
        case .need where mustReopen || isReopening: reopen()
        case .need(let step):
            access.ask(step, asked.contains(step))
            if asked.insert(step).inserted { askedLast = .now }
            refresh()
        case .ready:
            guard !isLeaving else { return }
            isLeaving = true
            let pause = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.75
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(pause))
                self?.ended?(true)
            }
        }
    }

    private func reopen(first: @escaping @Sendable () async -> Void = {}) {
        // A second new copy would only be in the way of the first.
        guard !isReopening else { return }
        isReopening = true
        Task { [weak self, access, patience] in
            await first()
            // The new copy closes this one. If it has not done so by then, something is wrong with it.
            if await access.reopen() { try? await Task.sleep(for: patience) }
            self?.isReopening = false
        }
    }

    /// The small button beside the big one.
    func goAnotherWay() {
        switch page {
        // macOS can hold on to an old answer, for example the one for a copy that was deleted. A new copy with a new entry begins like the first one ever.
        case .need(.hands) where isStuck && !mustReopen:
            refresh()
            guard page == .need(.hands) else { return }
            // They may have found the switch just before the click. Then it must stay as it is.
            reopen { [access] in if let has = await access.hasAfterReopening(), !has.contains(.hands) { await access.leaveList() } }
        case .need(.mind): access.cancel()
        // Only the ears can wait. Without the others it can do nothing.
        case .need(.ears):
            declined.insert(.ears)
            page = next
        default: break
        }
    }
}

// MARK: Words

extension Welcome.Step {
    var name: String {
        switch self {
        case .hands: "Hands"
        case .eyes: "Eyes"
        case .mind: "Mind"
        case .ears: "Ears"
        }
    }

    var symbol: String {
        switch self {
        case .hands: "hand.point.up.left.fill"
        case .eyes: "eye.fill"
        case .mind: "brain.fill"
        case .ears: "ear.fill"
        }
    }
}

extension Welcome {
    struct Words {
        var title: String, text: String, button: String
        var note = ""
        var second: String?
    }

    var words: Words {
        let lists = access.lists
        func path(_ list: String) -> String { "Privacy & Security → \(list)" }
        switch page {
        case .astray:
            return Words(title: "Not landed yet", text: "Volaire is still in its disk image. Drag it into Applications and open it from there.", button: "Show me")
        case .hello:
            let needs = steps.count == 4 ? "Four things and it can start: hands, eyes, a mind and ears." : "Three things and it can start: hands, eyes and a mind."
            return Words(title: "Volaire has landed", text: needs, button: "Let’s go", note: "macOS and your browser will ask you for them, one after another.")
        case .need where isReopening && !mustReopen:
            return Words(title: "One blink, please", text: "Volaire opens once more.", button: "")
        case .need(.hands) where mustReopen:
            return Words(title: "One blink, please", text: "It has hands now. Volaire has to open once more to use them.", button: "Reopen Volaire")
        case .need(.hands):
            guard asked.contains(.hands) else {
                return Words(title: "Give it hands", text: "So it can click, type and read in other apps, as you do. Touch the mouse and it steps aside.", button: "Allow Access",
                             note: "You can take this back at any time in System Settings.")
            }
            var text = "Turn on Volaire in the list. This window notices it by itself."
            if let everything = lists.everything {
                text = access.isLimited() ? "So far it may use some apps only. Take Volaire off the list with − and add it again with +. Then choose “\(everything)”."
                    : "Click + under the list and pick Volaire. Then choose “\(everything)” and confirm each point."
            }
            if isStuck { text += " Is it on already? Then start over: Volaire leaves the list, opens again and asks once more." }
            return Words(title: "Give it hands", text: text, button: "Open Settings", note: path(lists.hands), second: isStuck ? "Start over" : nil)
        case .need(.eyes) where mustReopen:
            return Words(title: "One blink, please", text: "It may see the screen now. macOS wants Volaire to open once more for that.", button: isReopening ? "" : "Reopen Volaire")
        case .need(.eyes):
            return asked.contains(.eyes)
                ? Words(title: "Give it eyes", text: "Turn on Volaire in the list. If macOS offers to quit and reopen it, say yes.", button: "Open Settings", note: path(lists.eyes))
                : Words(title: "Give it eyes", text: "So it can see what you see. Once it starts on something, ChatGPT gets pictures of all your screens and can read what is in your windows.", button: "Allow Screen Recording",
                        note: "Close what it should not see.")
        case .need(.mind):
            let state = access.connecting()
            return state.isWaiting
                ? Words(title: "Give it a mind", text: "Finish signing in in your browser.", button: "", second: "Cancel")
                : Words(title: "Give it a mind", text: "Volaire thinks with your own ChatGPT plan. There is no API key, and it never buys credits.", button: "Continue with ChatGPT",
                        note: state.problem ?? "Your browser opens for this.")
        case .need(.ears):
            return earsRefused
                ? Words(title: "Give it ears", text: "macOS keeps the microphone from Volaire. Turn it on in the list, or type instead.", button: "Open Settings", note: path(lists.ears), second: "I’d rather type")
                : Words(title: "Give it ears", text: "Then just talk. Your voice stays on this Mac. Only words that may be for Volaire go to ChatGPT.", button: "Allow Microphone", second: "I’d rather type")
        case .ready:
            return done.contains(.ears)
                ? Words(title: "Ready for take-off", text: "Say what you want. It works out by itself what is meant for it.", button: "Take off", note: "It listens from now on. A click on its microphone switches that off.")
                : Words(title: "Ready for take-off", text: keys().map { "Press \($0) in any app and write what you want." } ?? "Click Volaire in the menu bar and write what you want.", button: "Take off", note: "Touch the mouse and it steps aside. Escape twice stops everything.")
        }
    }
}

// MARK: The real thing

extension Welcome.Access {
    @MainActor static func real(_ desktop: Desktop) -> Self {
        let studio = desktop.studio
        return Self(
            has: { [weak desktop] step in
                switch step {
                case .hands: WindowReader.trustedEverywhere
                case .eyes: CGPreflightScreenCaptureAccess()
                // A saved sign-in counts while it is being renewed, unless that has failed before.
                case .mind: desktop.map { $0.studio.signedIn || $0.studio.resuming && $0.studio.failures == 0 } == true
                case .ears: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                }
            },
            ask: { [weak desktop] step, again in
                switch step {
                case .hands: Grant.hands.ask(again: again)
                case .eyes: Grant.eyes.ask(again: again)
                case .mind: desktop?.studio.signIn()
                case .ears:
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { Task { await AVCaptureDevice.requestAccess(for: .audio) } } else {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
            },
            hasAfterReopening: { await Grant.ofNewCopy().map { Set($0.allowed.map { $0 == .hands ? .hands : .eyes }) } },
            isLimited: { WindowReader.trusted && !WindowReader.trustedEverywhere },
            leaveList: { await Grant.hands.leaveList() },
            lists: .here,
            reopen: {
                let how = NSWorkspace.OpenConfiguration()
                how.createsNewApplicationInstance = true
                return (try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: how)) != nil
            },
            showImage: {
                let image = URL(filePath: "/Volumes/Volaire")
                NSWorkspace.shared.open(FileManager.default.fileExists(atPath: image.path) ? image : .downloadsDirectory)
                NSApp.terminate(nil)
            },
            connecting: { (studio.active == "Connecting…" || studio.active == "Loading models…", studio.signInIssue ?? studio.error) },
            cancel: { studio.stop() },
            earsRefused: { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) })
    }
}

// MARK: Window

/// Night sky from edge to edge, like the picture behind the disk image.
final class WelcomeWindow: NSWindow {
    nonisolated static let size = CGSize(width: 720, height: 500)

    init(_ welcome: Welcome) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        title = "Welcome to Volaire"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(srgbRed: 0.043, green: 0.031, blue: 0.157, alpha: 1)
        for button in [ButtonType.miniaturizeButton, .zoomButton] { standardWindowButton(button)?.isHidden = true }
        let host = NSHostingView(rootView: WelcomeView(welcome: welcome))
        host.safeAreaRegions = []
        contentView = host
        setContentSize(Self.size)
        center()
    }
}

struct WelcomeView: View {
    let welcome: Welcome
    /// For pictures: everything stands still.
    var isStill = false
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private var stands: Bool { isStill || isCalm }

    var body: some View {
        let words = welcome.words, route = Route(stops: welcome.steps.count)
        ZStack {
            Sky(stands: stands)
            FlightLine(route: route, far: route.place(passed: welcome.passed)).animation(stands ? nil : .smooth(duration: 1.1), value: welcome.passed)
            ForEach(Array(welcome.steps.enumerated()), id: \.element) { index, step in
                Stop(step: step, state: state(of: step)).position(route.stops[index]).offset(y: 11)
            }
            Flyer(route: route, far: welcome.isLeaving ? 1 : route.place(passed: welcome.passed), leaves: welcome.isLeaving ? 1 : 0)
                .animation(stands ? nil : welcome.isLeaving ? .easeIn(duration: 0.7) : .smooth(duration: 1.1), value: welcome.passed)
                .animation(stands ? nil : .easeIn(duration: 0.7), value: welcome.isLeaving)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Spacer().frame(height: welcome.page == .ready ? 236 : 246)
                message(words).id("\(words.title)\(words.text)\(words.button)").transition(.opacity.combined(with: .offset(y: 8)))
                Spacer(minLength: 0)
            }
            .animation(stands ? nil : .smooth(duration: 0.45), value: words.title + words.text + words.button)
        }
        .frame(width: WelcomeWindow.size.width, height: WelcomeWindow.size.height)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func state(of step: Welcome.Step) -> Stop.State {
        if welcome.done.contains(step) { return .done }
        return welcome.page == .need(step) ? .now : .ahead
    }

    private func message(_ words: Welcome.Words) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: words.title).font(.system(size: 31, weight: .bold)).kerning(-0.5).accessibilityAddTraits(.isHeader)
            Text(verbatim: words.text).font(.system(size: 14.5)).lineSpacing(3).foregroundStyle(.white.opacity(0.88)).multilineTextAlignment(.center)
                .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.top, 9)
            if welcome.page == .ready { Spoken(stands: stands, isHeard: welcome.done.contains(.ears)).padding(.top, 16) }
            HStack(spacing: 18) {
                if words.button.isEmpty { ProgressView().controlSize(.small) } else {
                    Button(words.button) { welcome.go() }.buttonStyle(Bright()).keyboardShortcut(.defaultAction)
                }
                if let second = words.second {
                    Button(second) { welcome.goAnotherWay() }
                        .buttonStyle(.plain).font(.system(size: 13.5, weight: .medium)).foregroundStyle(.white.opacity(0.85)).keyboardShortcut(.cancelAction)
                }
            }
            .padding(.top, welcome.page == .ready ? 15 : 22)
            if !words.note.isEmpty {
                Text(verbatim: words.note).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.78)).multilineTextAlignment(.center)
                    .frame(maxWidth: 460).fixedSize(horizontal: false, vertical: true).padding(.top, welcome.page == .ready ? 11 : 13)
            }
        }
    }
}

private struct Bright: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Color(red: 0.15, green: 0.13, blue: 0.45))
            .padding(.horizontal, 24).frame(height: 38)
            .background { Capsule().fill(.white).shadow(color: Color(red: 0.03, green: 0.02, blue: 0.2).opacity(0.35), radius: isOver ? 14 : 9, y: 4) }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(.capsule)
            .onHover { isOver = $0 }
            .animation(.easeOut(duration: 0.15), value: isOver)
    }
}

// MARK: Sky

private let mint = Color(red: 0.624, green: 0.961, blue: 0.863)

private struct Sky: View {
    let stands: Bool

    private struct Star { var x, y, size, light, pace, shift: Double }
    /// The same ones every time.
    private static let stars: [Star] = {
        var seed: UInt64 = 20_261_229
        func random(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(seed >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
        }
        return (0..<130).map { _ in
            Star(x: random(0...1), y: pow(random(0...1), 1.5) * 0.62, size: random(0.4...1.3), light: random(0.25...0.95), pace: random(0.5...1.6), shift: random(0...6.3))
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: stands)) { moment in
            Canvas { context, size in draw(context, size, stands ? 0 : moment.date.timeIntervalSinceReferenceDate) }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ time: Double) {
        func tone(_ hex: UInt32, _ alpha: Double = 1) -> Color {
            Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
        }
        let all = Path(CGRect(origin: .zero, size: size))
        context.fill(all, with: .linearGradient(Gradient(stops: [
            .init(color: tone(0x0B0828), location: 0), .init(color: tone(0x1D1960), location: 0.34), .init(color: tone(0x3B399A), location: 0.62),
            .init(color: tone(0x5A5CBB), location: 0.83), .init(color: tone(0x8890E6), location: 1),
        ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        context.fill(all, with: .radialGradient(Gradient(colors: [tone(0x9B7BFF, 0.42), tone(0x9B7BFF, 0)]), center: CGPoint(x: size.width * 0.74, y: size.height * 0.2), startRadius: 0, endRadius: 320))

        for star in Self.stars {
            let twinkle = stands ? 1 : 0.72 + 0.28 * sin(time * star.pace + star.shift), light = star.light * (1 - star.y * 1.2) * twinkle
            let place = CGRect(x: star.x * size.width, y: star.y * size.height, width: 0, height: 0).insetBy(dx: -star.size, dy: -star.size)
            context.fill(Path(ellipseIn: place), with: .color(tone(0xE6E9FF, light)))
        }
        for (x, y, r, color) in [(0.09, 0.2, 6.5, mint), (0.9, 0.36, 4.5, .white), (0.47, 0.07, 3.6, tone(0xD9CCFF))] {
            let center = CGPoint(x: x * size.width, y: y * size.height)
            var star = Path()
            star.move(to: CGPoint(x: center.x, y: center.y - r))
            for (dx, dy) in [(r, 0), (0, r), (-r, 0), (0, -r)] { star.addQuadCurve(to: CGPoint(x: center.x + dx, y: center.y + dy), control: CGPoint(x: center.x + dx * 0.12, y: center.y + dy * 0.12)) }
            context.fill(star, with: .color(color.opacity(0.95)))
        }
        for (top, swing, shift, pace, hex, alpha) in [(0.905, 9, 0.4, 0.05, 0xBFC8FF, 0.22), (0.94, 7, 2.3, 0.08, 0xD5DBFF, 0.28), (0.972, 5, 4.1, 0.12, 0xF2F3FF, 0.40)] as [(Double, Double, Double, Double, UInt32, Double)] {
            let height = top * size.height
            var cloud = Path()
            cloud.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: 0, through: size.width, by: 4) {
                let long = sin(x / 74 + shift + time * pace), short = sin(x / 35 + shift * 2.1 - time * pace * 0.7)
                cloud.addLine(to: CGPoint(x: x, y: height + swing * long + swing * 0.6 * short))
            }
            cloud.addLine(to: CGPoint(x: size.width, y: size.height))
            context.fill(cloud, with: .linearGradient(Gradient(colors: [tone(hex, alpha), tone(hex, alpha * 0.25)]), startPoint: CGPoint(x: 0, y: height - swing * 1.6), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

// MARK: Flight

/// The way through all stops, from the left edge out to the upper right.
struct Route {
    let stops: [CGPoint]
    private let line: [CGPoint]
    private let lengths: [CGFloat]
    private let marks: [CGFloat]

    init(stops count: Int) {
        let width = WelcomeWindow.size.width, first = 142.0, step = (width - 2 * first) / Double(max(1, count - 1))
        stops = (0..<count).map { CGPoint(x: first + Double($0) * step, y: $0.isMultiple(of: 2) ? 158 : 124) }
        let knots = [CGPoint(x: -120, y: 130), CGPoint(x: -14, y: 178)] + stops + [CGPoint(x: width + 60, y: 44), CGPoint(x: width + 160, y: -70)]
        var line: [CGPoint] = []
        for index in 1..<(knots.count - 2) {
            let (a, b, c, d) = (knots[index - 1], knots[index], knots[index + 1], knots[index + 2])
            for turn in 0..<40 {
                let t = CGFloat(turn) / 40
                func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t)
                }
                line.append(CGPoint(x: mix(a.x, b.x, c.x, d.x), y: mix(a.y, b.y, c.y, d.y)))
            }
        }
        line.append(knots[knots.count - 2])
        var lengths: [CGFloat] = [0]
        for (from, to) in zip(line, line.dropFirst()) { lengths.append(lengths.last! + hypot(to.x - from.x, to.y - from.y)) }
        (self.line, self.lengths) = (line, lengths)
        marks = (0..<(count + 2)).map { lengths[$0 * 40] / lengths.last! }
    }

    /// Halfway to the next stop, or past the last one.
    func place(passed: Int) -> CGFloat {
        let from = marks[min(passed, marks.count - 2)], to = marks[min(passed + 1, marks.count - 1)]
        return from + (to - from) * (passed == 0 ? 0.52 : 0.5)
    }

    func point(_ far: CGFloat) -> (at: CGPoint, angle: Angle) {
        let length = min(max(far, 0), 1) * lengths.last!
        let index = min(max(lengths.partitioningIndex { $0 > length } - 1, 0), line.count - 2)
        let (from, to) = (line[index], line[index + 1]), part = (length - lengths[index]) / max(lengths[index + 1] - lengths[index], 0.001)
        return (CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part), .radians(atan2(to.y - from.y, to.x - from.x)))
    }

    func path(to far: CGFloat = 1) -> Path {
        let end = point(far), length = far * lengths.last!
        var path = Path()
        path.addLines(zip(line, lengths).filter { $0.1 < length }.map(\.0) + [end.at])
        return path
    }
}

private extension Array {
    /// The first index that fulfils `isAfter`, in an array where all that do come last.
    func partitioningIndex(where isAfter: (Element) -> Bool) -> Int {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

private struct FlightLine: View, @preconcurrency Animatable {
    let route: Route
    var far: CGFloat
    var animatableData: CGFloat { get { far } set { far = newValue } }

    var body: some View {
        let dots = StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [0.1, 7.6])
        ZStack {
            route.path().stroke(.white.opacity(0.26), style: dots)
            route.path(to: far).stroke(.white.opacity(0.9), style: dots)
        }
        .accessibilityHidden(true)
    }
}

/// The plane from the app icon.
private struct Flyer: View, @preconcurrency Animatable {
    let route: Route
    var far: CGFloat
    var leaves: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> { get { .init(far, leaves) } set { (far, leaves) = (newValue.first, newValue.second) } }

    private static func wing(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    var body: some View {
        let place = route.point(far)
        ZStack {
            Self.wing([CGPoint(x: 62, y: 20), CGPoint(x: 4, y: 3), CGPoint(x: 18, y: 23)]).fill(Color(red: 1, green: 0.992, blue: 0.957))
            Self.wing([CGPoint(x: 62, y: 20), CGPoint(x: 18, y: 23), CGPoint(x: 15, y: 44)]).fill(Color(red: 0.725, green: 0.686, blue: 0.902))
        }
        .frame(width: 66, height: 46)
        .compositingGroup()
        .shadow(color: Color(red: 0.03, green: 0.02, blue: 0.16).opacity(0.55), radius: 9, y: 7)
        .scaleEffect(0.95 - 0.35 * leaves)
        .rotationEffect(place.angle)
        .position(place.at)
    }
}

private struct Stop: View {
    enum State { case done, now, ahead }
    let step: Welcome.Step
    let state: State

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: step.symbol).font(.system(size: 19, weight: .medium))
                .foregroundStyle(state == .ahead ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(Color(red: 0.15, green: 0.13, blue: 0.45)))
                .frame(width: 48, height: 48)
                .background {
                    // Nothing of the line may shine through.
                    Circle().fill(Color(red: 0.16, green: 0.14, blue: 0.42))
                    Circle().fill(state == .done ? AnyShapeStyle(mint) : AnyShapeStyle(.white.opacity(state == .now ? 1 : 0.1)))
                    Circle().strokeBorder(.white.opacity(state == .ahead ? 0.35 : 0), lineWidth: 1)
                }
                .shadow(color: state == .ahead ? .clear : (state == .done ? mint : .white).opacity(state == .now ? 0.65 : 0.3), radius: state == .now ? 16 : 9)
                .overlay(alignment: .bottomTrailing) {
                    if state == .done {
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(mint)
                            .frame(width: 18, height: 18).background(Color(red: 0.15, green: 0.13, blue: 0.45), in: .circle).offset(x: 3, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            Text(verbatim: step.name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(state == .ahead ? 0.72 : 1))
        }
        .animation(.spring(duration: 0.5, bounce: 0.35), value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: step.name))
        .accessibilityValue(state == .done ? "done" : state == .now ? "now" : "to do")
    }
}

/// Things one could say, one after another.
private struct Spoken: View {
    let stands: Bool
    let isHeard: Bool
    private static func height(of bar: Double, at time: Double) -> Double {
        let pace = 1.9 + bar.truncatingRemainder(dividingBy: 4) * 0.45
        return 5 + 11 * abs(sin(time * pace + bar * 1.3 + 0.6))
    }
    private static let lines = ["“Open Hacker News and tell me what the first story is about”", "“Where do I change the wallpaper here?”", "“Pull up the article about the moon, or no, I mean Mars”"]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: stands)) { moment in
            let time = stands ? 0 : moment.date.timeIntervalSinceReferenceDate, line = Int(time / 4) % Self.lines.count
            HStack(spacing: 11) {
                if isHeard {
                    HStack(spacing: 2.5) {
                        ForEach(0..<9, id: \.self) { bar in
                            Capsule().fill(mint).frame(width: 2.5, height: Self.height(of: Double(bar), at: time))
                        }
                    }
                    .frame(height: 18)
                } else { Image(systemName: "keyboard").font(.system(size: 13)).foregroundStyle(mint) }
                Text(verbatim: Self.lines[line]).font(.system(size: 13.5, weight: .medium)).lineLimit(1).id(line).transition(.opacity)
            }
            .animation(stands ? nil : .easeInOut(duration: 0.4), value: line)
            .padding(.horizontal, 18).frame(height: 38)
            .background(Color(red: 0.043, green: 0.031, blue: 0.157).opacity(0.5), in: .capsule)
            .overlay { Capsule().strokeBorder(.white.opacity(0.22)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "For example: " + Self.lines[0]))
    }
}
