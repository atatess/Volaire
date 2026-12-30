import AppKit
import CryptoKit
import Observation
import Security
import SwiftUI

/// Keeps Volaire up to date by itself: it looks at the releases page now and then, loads a new version in the background,
/// and changes over to it while nobody needs Volaire.
///
/// GitHub only hands over the file. What counts is the signature: the new copy has to be signed like this one and checked by Apple.
/// That is also what macOS goes by, so the new copy keeps the permissions and the saved sign-in.
@MainActor @Observable
final class Updater {
    enum State: Equatable {
        case idle, looking, loading(Version), ready(Version), changing
        /// The user has asked, and there is nothing newer.
        case newest
        case failed(String)
    }

    /// What reaches outside of this class.
    struct Errands: Sendable {
        /// The newest release, if there is one that could be loaded.
        var latest: @Sendable () async throws -> Offer?
        /// Brings a new version and checks it.
        var load: @Sendable (Offer) async throws -> URL
        /// Puts it in the place of this copy. Tells which version is there now, and where this copy is.
        /// Somebody may already have put a newer one there. Then that one stays, and this copy is nowhere any more.
        var install: @Sendable (URL, Version) async throws -> (there: Version, old: URL?)
        /// The other way round.
        var putBack: @Sendable (URL) async throws -> Void
        /// Throws this copy away.
        var clear: @Sendable (URL) -> Void
        /// Opens this copy, or the one that is in the usual place now. `quietly` means that nobody has asked for it.
        var open: @MainActor (_ copy: URL?, _ quietly: Bool) async -> Newcomer?
    }

    /// The copy that has just been opened. It asks this one to quit as soon as it can.
    struct Newcomer {
        var isUp: @MainActor () -> Bool
        var isGone: @MainActor () -> Bool
        var end: @MainActor () -> Void
    }

    static let page = URL(string: "https://github.com/atatess/Volaire/releases")!
    static let key = "updatesItself", failedKey = "updateThatFailed", leftKey = "versionThatQuit", runsKey = "versionThatRuns"
    /// How long nobody has to need Volaire before it changes over by itself.
    nonisolated static let calm = 20 * 60.0

    private(set) var state = State.idle
    private(set) var isOn: Bool
    let mine: Version
    /// Nobody needs Volaire right now.
    @ObservationIgnored var isFree: () -> Bool = { false }
    /// It does something for the user right now.
    @ObservationIgnored var isWorking: () -> Bool = { false }
    /// How long the new copy may take to come up.
    @ObservationIgnored var patience = 20.0
    /// How long it then has to run before this one believes in it.
    @ObservationIgnored var proof = 3.0
    /// So long after its start a copy says that it runs. A hang while it starts would come before that.
    @ObservationIgnored var warmUp = 2.0
    /// The new copy can be gone before this one hears that it should quit. It waits so long for that.
    @ObservationIgnored var grace = 1.0
    /// How old an answer from GitHub may be when it changes over by itself. A bad release can be withdrawn until then.
    @ObservationIgnored var freshness = 600.0
    @ObservationIgnored var clock: () -> Date = { Date() }
    @ObservationIgnored private var errands: Errands
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var round: Task<Void, Never>?
    /// Loaded, checked, and only waiting for its time.
    @ObservationIgnored private var waiting: (offer: Offer, app: URL)?
    /// It is no good for this Mac, so it is not loaded again until somebody asks.
    @ObservationIgnored private var refused: Offer?
    /// When it last asked GitHub.
    @ObservationIgnored private var asked = Date.distantPast
    /// When it last got an answer.
    @ObservationIgnored private var answered = Date.distantPast
    /// The new copy has asked this one to quit.
    @ObservationIgnored var isLeaving = false
    /// Where this copy is while the new one has its place.
    @ObservationIgnored private var old: URL?
    /// What the user has to know when no copy runs after this one.
    @ObservationIgnored private(set) var farewell: String?

    /// `isStray` means that this copy could not go back to its place, and runs from a folder that macOS empties now and then.
    init(mine: Version, errands: Errands, isStray: Bool = false, defaults: UserDefaults = .standard) {
        (self.mine, self.errands, self.defaults) = (mine, errands, defaults)
        isOn = defaults.object(forKey: Self.key) as? Bool ?? true
        let failed = failed ?? mine
        if isStray {
            state = .failed(Trouble.stuck(failed).text)
            self.errands.latest = { throw Trouble.stuck(failed) }
        } else if failed > mine { state = .failed(Trouble.notUp(failed).text) }
    }

    /// Nil for a copy that somebody has built, that lies in a disk image, or that this user may not replace.
    convenience init?() {
        let place = Bundle.main.bundleURL
        guard let mine = Version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""), !Welcome.isAstray(place),
              [place, place.deletingLastPathComponent()].allSatisfy({ FileManager.default.isWritableFile(atPath: $0.path) }), let seal = Seal.mine() else { return nil }
        self.init(mine: mine, errands: .real(mine, at: place, seal), isStray: place.pathComponents.contains { $0.hasSuffix("TemporaryItems") })
    }

    /// It was in place once and did not run, so it only gets another chance from somebody who asks for it.
    private var failed: Version? { defaults.string(forKey: Self.failedKey).flatMap { Version($0) } }

    /// Looks a minute after the start, and then every six hours. The copy before this one waits for a sign that all is well.
    func begin() {
        Task {
            try? await Task.sleep(for: .seconds(warmUp))
            defaults.set(mine.description, forKey: Self.runsKey)
        }
        round = Task { [weak self] in
            var next = Date() + 60
            while (try? await Task.sleep(for: .seconds(60), tolerance: .seconds(20))) != nil, let self {
                guard isOn else { continue }
                if Date() >= next {
                    next = Date() + 6 * 3600
                    await look()
                }
                await changeOverIfFree()
            }
        }
    }

    func turn(on: Bool) {
        isOn = on
        defaults.set(on, forKey: Self.key)
    }

    /// `byHand` means that the user waits for an answer. Otherwise nobody hears of it when there is none, because the next look is not far.
    func look(byHand: Bool = false) async {
        let before = state
        switch state {
        case .looking, .loading, .changing: return
        case .idle, .ready, .newest, .failed: state = .looking
        }
        asked = clock()
        var offer: Offer?
        do {
            offer = try await errands.latest()
            answered = clock()
            if let waiting, waiting.offer == offer { return state = .ready(waiting.offer.version) }
            // It is not offered any more, and there will be a reason for that.
            waiting = nil
            guard let offer, offer.version > mine else { return state = byHand ? .newest : .idle }
            guard byHand || offer != refused && offer.version != failed else {
                if case .failed = before { state = before } else { state = .idle }
                return
            }
            state = .loading(offer.version)
            waiting = (offer, try await errands.load(offer))
            state = .ready(offer.version)
        } catch {
            if let waiting { return state = .ready(waiting.offer.version) }
            if (error as? Trouble)?.isFinal == true { refused = offer }
            if byHand { state = .failed(Self.text(error)) } else if case .failed = before { state = before } else { state = .idle }
        }
    }

    func changeOverIfFree() async {
        guard isOn, case .ready(let version) = state, version != failed, isFree() else { return }
        if clock().timeIntervalSince(answered) > freshness {
            guard clock().timeIntervalSince(asked) > freshness else { return }
            await look()
            guard clock().timeIntervalSince(answered) <= freshness, isFree() else { return }
        }
        await changeOver(quietly: true)
    }

    /// The user wants it now. The release can have been withdrawn since it was loaded.
    func changeOverNow() async {
        let offer = waiting?.offer, wasWorking = isWorking()
        await look(byHand: true)
        // To load another one can take minutes, and the user may be doing something else by then.
        guard waiting?.offer == offer, wasWorking || !isWorking() else { return }
        await changeOver()
    }

    /// This copy stays until the new one has shown that it runs. If it does not, this one is put back and goes on.
    func changeOver(quietly: Bool = false) async {
        guard case .ready(var version) = state, let next = waiting else { return }
        (state, waiting, isLeaving) = (.changing, nil, false)
        for key in [Self.leftKey, Self.runsKey] { defaults.removeObject(forKey: key) }
        do {
            (version, old) = try await errands.install(next.app, version)
            // Somebody has quit this copy meanwhile, and wants none at all.
            if isLeaving { return state = .idle }
            guard await takesOver(version, quietly) else { throw Trouble.notUp(version) }
            state = .idle
        } catch Trouble.notUp {
            defaults.set(version.description, forKey: Self.failedKey)
            let isBack = if let old { (try? await errands.putBack(old)) != nil } else { false }, why = isBack ? Trouble.notUp(version) : .stuck(version)
            // This one has let go of everything by then, so a fresh one goes on. If it could not be put back, it is opened where it lies.
            if isLeaving {
                let goesOn = if old != nil { await errands.open(isBack ? nil : old, quietly) != nil } else { false }
                if !goesOn { farewell = why.text }
            }
            old = nil
            state = .failed(why.text)
        } catch {
            let trouble = error as? Trouble
            if trouble?.isFinal == true { refused = next.offer }
            if case .stuck = trouble { defaults.set(version.description, forKey: Self.failedKey) }
            state = if quietly, trouble != .stuck(version) { .idle } else { .failed(Self.text(error)) }
        }
    }

    /// This clock stands still while the Mac sleeps.
    private func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private func takesOver(_ version: Version, _ quietly: Bool) async -> Bool {
        guard let newcomer = await errands.open(nil, quietly) else { return await hasQuit(version) }
        let start = now()
        var since: Double?
        while now() - start < patience {
            if newcomer.isGone() { return await hasQuit(version) }
            if isLeaving, newcomer.isUp() {
                if let since, now() - since >= proof, says(Self.runsKey, version) { return true }
                since = since ?? now()
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        newcomer.end()
        return false
    }

    private func says(_ key: String, _ version: Version) -> Bool { defaults.string(forKey: key) == version.description }

    /// The new copy is gone. Whether somebody has only quit it, or it did not run.
    private func hasQuit(_ version: Version) async -> Bool {
        let start = now()
        while !isLeaving, now() - start < grace { try? await Task.sleep(for: .milliseconds(20)) }
        return says(Self.leftKey, version)
    }

    /// The new copy has asked this one to quit. This returns when that is right.
    func leave() async {
        isLeaving = true
        while state == .changing { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The last thing that this copy does.
    func quit() {
        // The copy before this one may still be watching, and nothing is wrong with one that says goodbye.
        defaults.set(mine.description, forKey: Self.leftKey)
        defaults.synchronize()
        if let old, state == .idle { errands.clear(old) }
    }

    private static func text(_ error: any Error) -> String { (error as? Trouble)?.text ?? "GitHub could not be reached" }

    enum Trouble: Error, Equatable {
        case noAnswer, wrongFile, notSigned, noDisk, changed, noRoom, tooNew(String), notUp(Version), stuck(Version)

        /// The same file would be no better the next time.
        var isFinal: Bool { switch self { case .notSigned, .tooNew: true; default: false } }

        var text: String {
            switch self {
            case .noAnswer: "GitHub gave no answer that helps"
            case .wrongFile: "The file did not arrive in one piece"
            case .notSigned: "The new version is not signed like this one, so it was thrown away"
            case .noDisk: "The disk image does not open"
            case .changed: "Another version has been installed meanwhile. Open Volaire again"
            case .noRoom: "The new version could not be put in place"
            case .tooNew(let least): "The new version needs macOS \(least)"
            case .notUp(let version): "\(version) did not start, so the version before it is back"
            case .stuck(let version): "\(version) does not work here. Please load Volaire again from its page"
            }
        }
    }
}

/// Three numbers, such as 0.16.3.
struct Version: Comparable, CustomStringConvertible, Sendable {
    let parts: [Int]

    init?(_ text: some StringProtocol) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { part in part.count < 6 && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        guard parts.count == 3, !parts.contains(nil) else { return nil }
        self.parts = parts.compactMap(\.self)
    }

    var description: String { parts.map(String.init).joined(separator: ".") }
    static func < (one: Self, other: Self) -> Bool { one.parts.lexicographicallyPrecedes(other.parts) }
}

/// A release that could be loaded.
struct Offer: Equatable, Sendable {
    static let question = URL(string: "https://api.github.com/repos/atatess/Volaire/releases/latest")!
    static let most = 200_000_000
    let version: Version, size: Int, digest: String
    /// Put together here, so no answer can lead anywhere else.
    var address: URL { URL(string: "https://github.com/atatess/Volaire/releases/download/v\(version)/Volaire.dmg")! }

    /// Nil when there is nothing to load in this answer.
    init?(_ answer: Data) {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String, size: Int, digest: String? }
            let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: answer), !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"), let version = Version(release.tag_name.dropFirst()),
              let file = release.assets.first(where: { $0.name == "Volaire.dmg" }), (1...Self.most).contains(file.size), let digest = file.digest, digest.hasPrefix("sha256:") else { return nil }
        (self.version, size, self.digest) = (version, file.size, digest.dropFirst(7).lowercased())
    }
}

/// What a new copy has to be signed like: the same maker, the same app, and Apple has checked it.
struct Seal: Sendable {
    /// In the language of `codesign`.
    let app: String, disk: String

    /// Nil unless this copy is signed for people who download it.
    static func mine() -> Seal? {
        var running: SecCode?, copy: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running, SecCodeCopyStaticCode(running, [], &copy) == errSecSuccess, let copy else { return nil }
        return of(copy)
    }

    static func of(_ code: SecStaticCode) -> Seal? {
        var info: CFDictionary?, rule: SecRequirement?, text: CFString?
        guard passes(code, developer, []), SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              SecCodeCopyDesignatedRequirement(code, [], &rule) == errSecSuccess, let rule, SecRequirementCopyString(rule, [], &text) == errSecSuccess, let text else { return nil }
        return Seal(app: "(\(text)) and notarized", disk: "\(developer) and certificate leaf[subject.OU] = \"\(team)\" and notarized")
    }

    /// A certificate that Apple gives to makers of apps outside of the App Store.
    private static let developer = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"

    func checkDisk(_ file: URL) throws {
        guard let code = Self.code(file), Self.passes(code, disk, []) else { throw Updater.Trouble.notSigned }
    }

    /// Everything inside counts, for every kind of processor. The version is the one in the signed part, so an old copy cannot pass for a new one.
    func checkApp(_ place: URL, is version: Version) throws {
        var info: CFDictionary?
        // Nothing in Volaire is a link, so somebody else has put it there.
        guard !Self.hasLinks(place), let code = Self.code(place), Self.passes(code, app, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)),
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess, let list = (info as? [String: Any])?[kSecCodeInfoPList as String] as? [String: Any] else { throw Updater.Trouble.notSigned }
        try Self.check(list, is: version)
    }

    /// What a new copy says about itself.
    static func check(_ list: [String: Any], is version: Version) throws {
        guard Version(list["CFBundleShortVersionString"] as? String ?? "") == version else { throw Updater.Trouble.notSigned }
        if let least = list["LSMinimumSystemVersion"] as? String, !runs(from: least) { throw Updater.Trouble.tooNew(least) }
    }

    /// Whether this Mac has at least that macOS.
    static func runs(from least: String) -> Bool {
        let parts = least.split(separator: ".").map { Int($0) ?? .max } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
    }

    private static func hasLinks(_ place: URL) -> Bool {
        func isLink(_ file: URL) -> Bool { (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != false }
        guard !isLink(place), let all = FileManager.default.enumerator(at: place, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return true }
        return all.contains { ($0 as? URL).map(isLink) != false }
    }

    private static func code(_ file: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    private static func passes(_ code: SecStaticCode, _ rule: String, _ flags: SecCSFlags) -> Bool {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess && requirement != nil && SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}

// MARK: The real thing

extension Updater.Errands {
    @MainActor static func real(_ mine: Version, at place: URL, _ seal: Seal) -> Self {
        let shelf = URL.applicationSupportDirectory.appending(path: "Volaire/Update")
        return Self(
            latest: { try await Delivery.latest() },
            load: { try await Delivery.load($0, to: shelf, seal) },
            install: { app, version in
                let now = try Delivery.install(app, version, over: place, mine, seal)
                try? FileManager.default.removeItem(at: shelf)
                return now
            },
            putBack: { try Delivery.putBack($0, to: place) },
            clear: { Delivery.clear($0) },
            open: { copy, quietly in
                let place = copy ?? place
                // macOS may still remember what was here before.
                LSRegisterURL(place as CFURL, true)
                let how = NSWorkspace.OpenConfiguration()
                (how.createsNewApplicationInstance, how.activates, how.promptsUserIfNeeded, how.arguments) = (true, !quietly, !quietly, quietly ? [Desktop.quietly] : [])
                guard let app = try? await NSWorkspace.shared.openApplication(at: place, configuration: how) else { return nil }
                let id = app.processIdentifier
                return Updater.Newcomer(isUp: { app.isFinishedLaunching }, isGone: { app.isTerminated || id <= 0 || kill(id, 0) != 0 && errno == ESRCH }, end: { app.forceTerminate() })
            })
    }
}

/// The way of a new version from the releases page to the place of the old one.
enum Delivery {
    /// It says that it is Volaire and nothing else: not which version, and nothing about this Mac. Left alone, macOS adds the user's language.
    static let session = {
        let how = URLSessionConfiguration.ephemeral
        how.httpAdditionalHeaders = ["User-Agent": "Volaire", "Accept-Language": "en"]
        (how.httpShouldSetCookies, how.httpCookieAcceptPolicy, how.httpCookieStorage, how.urlCache) = (false, .never, nil, nil)
        (how.timeoutIntervalForRequest, how.timeoutIntervalForResource) = (30, 900)
        return URLSession(configuration: how)
    }()

    static func latest() async throws -> Offer? {
        let (answer, response) = try await session.data(from: Offer.question)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Updater.Trouble.noAnswer }
        return Offer(answer)
    }

    /// The shelf only holds the newest one, and only this user can open it.
    static func load(_ offer: Offer, to shelf: URL, _ seal: Seal) async throws -> URL {
        let (file, response) = try await session.download(from: offer.address)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Updater.Trouble.noAnswer }
        return try await unpack(file, offer, to: shelf, seal)
    }

    static func unpack(_ file: URL, _ offer: Offer, to shelf: URL, _ seal: Seal) async throws -> URL {
        let files = FileManager.default, data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == offer.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == offer.digest else { throw Updater.Trouble.wrongFile }
        // An image is looked at before it is opened.
        try seal.checkDisk(file)
        let disk = shelf.appending(path: "disk"), app = shelf.appending(path: "Volaire.app")
        // It can still be open from a time when the Mac went off in the middle of this.
        if files.fileExists(atPath: disk.path) { _ = await run("detach", "-force", disk.path) }
        try? files.removeItem(at: shelf)
        do { try files.createDirectory(at: disk, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { throw Updater.Trouble.noRoom }
        guard await run("attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, file.path) else { throw Updater.Trouble.noDisk }
        let copied = Result { try files.copyItem(at: disk.appending(path: "Volaire.app"), to: app) }
        if await !run("detach", disk.path) { _ = await run("detach", "-force", disk.path) }
        do {
            guard case .success = copied else { throw Updater.Trouble.noRoom }
            try seal.checkApp(app, is: offer.version)
        } catch {
            try? files.removeItem(at: shelf)
            throw error
        }
        return app
    }

    /// Changes both copies in one go, so there is a whole one in this place at any moment. Tells which one is there now, and where the old one is.
    /// Somebody can already have put a newer one there, by hand or as another user of this Mac. Then that one is right.
    static func install(_ app: URL, _ version: Version, over place: URL, _ mine: Version, _ seal: Seal) throws -> (there: Version, old: URL?) {
        let files = FileManager.default, there = NSDictionary(contentsOf: place.appending(path: "Contents/Info.plist")).flatMap { Version($0["CFBundleShortVersionString"] as? String ?? "") }
        guard there == mine else {
            guard let there, there > mine, (try? seal.checkApp(place, is: there)) != nil else { throw Updater.Trouble.changed }
            return (there, nil)
        }
        // On the same disk as the old one.
        guard let room = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true) else { throw Updater.Trouble.noRoom }
        let next = room.appending(path: "Volaire.app")
        var holdsOld = false
        do {
            try files.copyItem(at: app, to: next)
            // It may have been on the shelf for days.
            try seal.checkApp(next, is: version)
            try swap(place, next)
            holdsOld = true
            do { try seal.checkApp(place, is: version) } catch {
                do { try swap(place, next) } catch { throw Updater.Trouble.stuck(version) }
                holdsOld = false
                throw error
            }
            return (version, next)
        } catch {
            // The only good copy can be in there.
            if !holdsOld { try? files.removeItem(at: room) }
            throw error as? Updater.Trouble ?? .noRoom
        }
    }

    static func putBack(_ old: URL, to place: URL) throws {
        try swap(place, old)
        clear(old)
    }

    /// Takes the folder that was made for it along.
    static func clear(_ old: URL) { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }

    private static func swap(_ place: URL, _ other: URL) throws {
        if renamex_np(place.path, other.path, UInt32(RENAME_SWAP)) == 0 { return }
        // Not every disk can do that in one go.
        let files = FileManager.default, aside = other.deletingLastPathComponent().appending(path: "aside")
        try files.moveItem(at: place, to: aside)
        do { try files.moveItem(at: other, to: place) } catch {
            try files.moveItem(at: aside, to: place)
            throw error
        }
        try files.moveItem(at: aside, to: other)
    }

    private static func run(_ arguments: String...) async -> Bool {
        await withCheckedContinuation { done in
            let tool = Process()
            (tool.executableURL, tool.arguments, tool.standardOutput, tool.standardError, tool.standardInput) = (URL(filePath: "/usr/bin/hdiutil"), arguments, FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
            tool.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try tool.run() } catch { return done.resume(returning: false) }
            // It has been seen to wait for ever.
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if tool.isRunning { tool.terminate() } }
        }
    }
}

// MARK: Menu

/// The same in the menu bar and in the panel.
struct UpdateMenu: View {
    /// Nil when this copy cannot replace itself.
    let updater: Updater?

    var body: some View {
        if let updater {
            switch updater.state {
            case .idle: look(updater, "Check for Updates")
            case .looking: Button("Checking for Updates…") {}.disabled(true)
            case .loading(let version): Button("Loading \(version.description)…") {}.disabled(true)
            case .ready(let version): Button("Restart to Update to \(version.description)") { Task { await updater.changeOverNow() } }
            case .changing: Button("Updating…") {}.disabled(true)
            case .newest: look(updater, "\(updater.mine.description) Is the Newest Version")
            case .failed(let why):
                Text(verbatim: why)
                look(updater, "Try the Update Again")
            }
            Toggle("Update Automatically", isOn: Binding { updater.isOn } set: { updater.turn(on: $0) })
            Link("What's New", destination: Updater.page)
        } else {
            Link("Newest Version", destination: Updater.page)
        }
    }

    private func look(_ updater: Updater, _ title: String) -> some View { Button(title) { Task { await updater.look(byHand: true) } } }
}
