import AppKit
import CryptoKit
import Network
import Testing
import os
@testable import Volaire
import VolaireVoice

/// How a new version gets here. Nothing in these tests goes online.
@MainActor @Suite(.timeLimit(.minutes(1))) struct UpdaterTests {
    private nonisolated static func answer(_ tag: String = "v0.17.0", draft: Bool = false, prerelease: Bool = false, name: String = "Volaire.dmg", size: Int = 7_000_000, digest: String? = "sha256:AB12") -> Data {
        let asset: [String: Any] = ["name": name, "size": size, "digest": digest as Any? ?? NSNull(), "browser_download_url": "https://example.com/other.dmg"]
        return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": [["name": "notes.txt", "size": 1, "digest": NSNull()], asset]])
    }

    /// GitHub, the disk and macOS, as far as the updater sees them.
    private final class Outside: Sendable {
        /// What the new copy does when it is opened.
        enum Start { case well, never, dies, diesAfterTakingOver, diesFirst, hangs, hangsLate, isQuit, comesUpLate, asksLate }
        struct State { var newest: String? = "0.17.0", digest = "ab", fails = false, trouble: Updater.Trouble?, start = Start.well, there: String?, inPlace = "", isStuck = false, isBroken = false, asked = 0, done: [String] = [] }
        let state = OSAllocatedUnfairLock(initialState: State())
        @MainActor weak var updater: Updater?
        @MainActor var leaving: Task<Void, Never>?
        /// When the old copy was allowed to go.
        @MainActor var left: Date?
        nonisolated(unsafe) let defaults: UserDefaults
        @MainActor var duringInstall: (@MainActor @Sendable () async -> Void)?
        init(_ defaults: UserDefaults = Slate()) { self.defaults = defaults }
        var done: [String] { state.withLock { $0.done } }

        func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
        var errands: Updater.Errands {
            Updater.Errands(
                latest: { [self] in
                    let now = state.withLock { $0.asked += 1; return $0 }
                    if now.fails { throw URLError(.notConnectedToInternet) }
                    return now.newest.flatMap { Offer(UpdaterTests.answer("v" + $0, digest: "sha256:" + now.digest)) }
                },
                load: { [self] offer in
                    if let trouble = state.withLock({ $0.done.append("load \(offer.version)"); return $0.trouble }) { throw trouble }
                    return URL(filePath: "/shelf/\(offer.version)")
                },
                install: { [self] app, version in
                    let now = state.withLock { ($0.inPlace = $0.there ?? version.description, $0.done.append("install \(app.lastPathComponent) \(version)")); return $0 }
                    if now.isBroken { throw Updater.Trouble.stuck(version) }
                    await duringInstall?()
                    return now.there.map { (Version($0)!, nil) } ?? (version, URL(filePath: "/old"))
                },
                putBack: { [self] old in if state.withLock({ $0.done.append("put \(old.lastPathComponent) back"); return $0.isStuck }) { throw Updater.Trouble.noRoom } },
                clear: { [self] old in state.withLock { $0.done.append("clear \(old.lastPathComponent)") } },
                open: { [self] copy, quietly in
                    let start = state.withLock { $0.done.append("open" + (copy.map { " " + $0.lastPathComponent } ?? "") + (quietly ? " quietly" : "")); return $0.start }
                    if start == .never { return nil }
                    if ![.dies, .hangs].contains(start) {
                        leaving = leaving ?? Task {
                            if [.diesFirst, .asksLate].contains(start) { try? await Task.sleep(for: .milliseconds(300)) }
                            await updater?.leave()
                            left = Date()
                        }
                    }
                    let new = Updater(mine: Version(state.withLock { $0.inPlace })!, errands: errands, defaults: defaults)
                    new.warmUp = 0.05
                    if ![.dies, .diesFirst, .hangs, .hangsLate].contains(start) { new.begin() }
                    if start == .isQuit { new.quit() }
                    let opened = Date(), dies: Double? = switch start { case .dies, .diesFirst: 0; case .diesAfterTakingOver, .isQuit: 0.1; default: nil }
                    return Updater.Newcomer(isUp: { start != .hangs && (start != .comesUpLate || Date().timeIntervalSince(opened) > 0.3) }, isGone: { dies.map { Date().timeIntervalSince(opened) > $0 } ?? false },
                                            end: { self.state.withLock { $0.done.append("end") } })
                })
        }
    }

    private func updater(_ outside: Outside, mine: String = "0.16.3") -> Updater {
        let updater = Updater(mine: Version(mine)!, errands: outside.errands, defaults: outside.defaults)
        (updater.patience, updater.proof, updater.grace, updater.warmUp) = (20, 0.2, 0.6, 0.05)
        outside.updater = updater
        return updater
    }

    @Test func versionsAreComparedByTheirNumbers() {
        let inOrder = ["0.9.0", "0.10.2", "0.16.3", "0.16.10", "0.17.0", "1.0.0"].map { Version($0)! }
        #expect(inOrder == inOrder.reversed().sorted() && inOrder[3].description == "0.16.10")
        for text in ["", "1", "1.2", "1.2.3.4", "1.2.x", "1..2", "-1.2.3", "1.2.3-beta", "1.2.٣", "1.2.999999999999999999999", " 1.2.3"] { #expect(Version(text) == nil, "\(text)") }
    }

    @Test func onlyAFinishedReleaseIsAnOffer() {
        let offer = Offer(Self.answer())
        #expect(offer?.version == Version("0.17.0") && offer?.digest == "ab12" && offer?.size == 7_000_000)
        // Not where the answer says, but always to the same page.
        #expect(offer?.address.absoluteString == "https://github.com/atatess/Volaire/releases/download/v0.17.0/Volaire.dmg")
        for none in [Self.answer(draft: true), Self.answer(prerelease: true), Self.answer(name: "volaire.zip"), Self.answer(digest: nil), Self.answer(digest: "md5:ab"), Self.answer(size: 0), Self.answer(size: 300_000_000),
                     Self.answer("0.17.0"), Self.answer("v0.17"), Self.answer("v0.17.0/../../x"), Data("{}".utf8), Data()] { #expect(Offer(none) == nil) }
    }

    @Test func aNewVersionIsLoadedAndWaitsUntilNobodyNeedsVolaire() async {
        let outside = Outside(), updater = updater(outside)
        var isFree = false
        updater.isFree = { isFree }
        await updater.look()
        await updater.changeOverIfFree()
        #expect(updater.state == .ready(Version("0.17.0")!) && outside.done == ["load 0.17.0"])
        // Looking again does not load it again.
        await updater.look()
        #expect(updater.state == .ready(Version("0.17.0")!) && outside.done == ["load 0.17.0"])
        isFree = true
        await updater.changeOverIfFree()
        #expect(outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", "open quietly"])
    }

    @Test func anEvenNewerOneTakesItsPlace() async {
        let outside = Outside(), updater = updater(outside)
        await updater.look()
        outside.set { $0.newest = "0.17.1" }
        await updater.look()
        await updater.changeOver()
        #expect(outside.done == ["load 0.17.0", "load 0.17.1", "install 0.17.1 0.17.1", "open"])
    }

    @Test(arguments: ["0.16.3", "0.16.2", "0.9.9"]) func nothingOlderIsEverLoaded(_ newest: String) async {
        let outside = Outside(), updater = updater(outside)
        outside.set { $0.newest = newest }
        await updater.look()
        #expect(updater.state == .idle)
        await updater.look(byHand: true)
        #expect(updater.state == .newest && outside.done.isEmpty)
    }

    /// Nobody has to know that the internet was away. Whoever asks gets an answer.
    @Test func aFailureOnlyShowsToThoseWhoAsked() async {
        let outside = Outside(), updater = updater(outside)
        outside.set { $0.fails = true }
        await updater.look()
        #expect(updater.state == .idle)
        await updater.look(byHand: true)
        #expect(updater.state == .failed("GitHub could not be reached"))
        outside.set { ($0.fails, $0.trouble) = (false, .notSigned) }
        await updater.look(byHand: true)
        guard case .failed(let why) = updater.state else { Issue.record("\(updater.state)"); return }
        #expect(why.contains("not signed"))
        await updater.changeOver()
        #expect(outside.done == ["load 0.17.0"])
        // One that is ready stays ready while GitHub is away.
        outside.set { $0.trouble = nil }
        await updater.look(byHand: true)
        outside.set { $0.fails = true }
        await updater.look(byHand: true)
        #expect(updater.state == .ready(Version("0.17.0")!))
    }

    @Test func switchedOffItDoesNothingByItself() async {
        let outside = Outside(), updater = updater(outside)
        updater.isFree = { true }
        #expect(updater.isOn)
        updater.turn(on: false)
        await updater.look(byHand: true)
        await updater.changeOverIfFree()
        #expect(!updater.isOn && outside.done == ["load 0.17.0"])
        await updater.changeOver()
        #expect(outside.done.last == "open")
    }

    /// Taking a bad release down is all that its maker can do about it.
    @Test func whatHasBeenWithdrawnIsNotInstalled() async {
        for newest in ["0.16.3", "0.16.2", nil] {
            let outside = Outside(), updater = updater(outside)
            await updater.look()
            outside.set { $0.newest = newest }
            await updater.look()
            #expect(updater.state == .idle)
            await updater.changeOver()
            #expect(outside.done == ["load 0.17.0"])
        }
        // Another file under the same number, and one between this and the bad one.
        let outside = Outside(), updater = updater(outside)
        await updater.look()
        outside.set { $0.digest = "cd" }
        await updater.look()
        outside.set { $0.newest = "0.16.4" }
        await updater.look()
        #expect(updater.state == .ready(Version("0.16.4")!) && outside.done == ["load 0.17.0", "load 0.17.0", "load 0.16.4"])
    }

    /// Hours can pass until nobody needs Volaire.
    @Test func itAsksOnceMoreBeforeItChangesOverByItself() async {
        let outside = Outside(), updater = updater(outside), later = 601.0
        var time = Date()
        updater.clock = { time }
        updater.isFree = { true }
        await updater.look()
        time += later
        outside.set { $0.fails = true }
        // Without an answer it waits, and does not ask every minute.
        for _ in 0..<3 { await updater.changeOverIfFree() }
        #expect(outside.state.withLock { $0.asked } == 2 && updater.state == .ready(Version("0.17.0")!))
        time += later
        outside.set { ($0.fails, $0.newest) = (false, "0.16.3") }
        await updater.changeOverIfFree()
        #expect(updater.state == .idle && outside.done == ["load 0.17.0"])
        outside.set { $0.newest = "0.17.0" }
        await updater.look()
        time += later
        await updater.changeOverIfFree()
        #expect(outside.done.last == "open quietly" && outside.state.withLock { $0.asked } == 5)
    }

    /// The old copy only goes when the new one runs.
    @Test func theOldCopyGoesLast() async {
        let outside = Outside(), updater = updater(outside)
        await updater.look()
        let start = Date()
        await updater.changeOver()
        await outside.leaving?.value
        #expect(outside.left!.timeIntervalSince(start) >= updater.proof)
        #expect(outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", "open"])
        updater.quit()
        #expect(outside.done.last == "clear old")
        // It has to be up, and it has to have asked.
        for late in [Outside.Start.comesUpLate, .asksLate] {
            let outside = Outside(), updater = self.updater(outside)
            outside.set { $0.start = late }
            updater.patience = 20
            await updater.look()
            let start = Date()
            await updater.changeOver()
            await outside.leaving?.value
            #expect(updater.state == .idle && outside.left!.timeIntervalSince(start) >= 0.3 + updater.proof, "\(late)")
        }
    }

    /// Whoever quits Volaire right after an update has not found a bad version.
    @Test func aNewCopyThatIsQuitAtOnceStays() async {
        let outside = Outside(), updater = updater(outside)
        outside.set { $0.start = .isQuit }
        await updater.look()
        await updater.changeOver()
        await outside.leaving?.value
        #expect(updater.state == .idle && outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", "open"])
        updater.quit()
        #expect(outside.done.last == "clear old" && self.updater(outside).state == .idle)
        // That it said goodbye once says nothing about the next time.
        outside.set { ($0.start, $0.done) = (.dies, []) }
        let next = self.updater(outside)
        await next.look()
        await next.changeOver()
        #expect(outside.done.last == "put old back" && next.state == .failed("0.17.0 did not start, so the version before it is back"))
    }

    /// The menu can have offered it for hours.
    @Test func byHandItAsksOnceMoreToo() async {
        let outside = Outside(), updater = updater(outside)
        await updater.look()
        outside.set { $0.newest = "0.16.3" }
        await updater.changeOverNow()
        #expect(updater.state == .newest && outside.done == ["load 0.17.0"])
        outside.set { $0.newest = "0.17.0" }
        await updater.look()
        outside.set { $0.newest = "0.17.1" }
        await updater.changeOverNow()
        // That took a while, so the user decides again.
        #expect(outside.done.last == "load 0.17.1" && updater.state == .ready(Version("0.17.1")!))
        await updater.changeOverNow()
        #expect(outside.done.suffix(2) == ["install 0.17.1 0.17.1", "open"])
        // Without the internet, what is there has to do. But not when Volaire has got something to do while it asked.
        let away = Outside(), other = self.updater(away)
        await other.look()
        away.set { $0.fails = true }
        var times = 0
        other.isWorking = { times += 1; return times == 2 }
        await other.changeOverNow()
        #expect(times == 2 && away.done == ["load 0.17.0"])
        await other.changeOverNow()
        #expect(away.done == ["load 0.17.0", "install 0.17.0 0.17.0", "open"])
    }

    /// Somebody can come back while it asks.
    @Test func itLooksTwiceWhetherItIsNeeded() async {
        let outside = Outside(), updater = updater(outside)
        var times = 0, time = Date()
        updater.clock = { time }
        updater.isFree = { times += 1; return times == 1 }
        await updater.look()
        time += 601
        await updater.changeOverIfFree()
        #expect(times == 2 && outside.done == ["load 0.17.0"] && updater.state == .ready(Version("0.17.0")!))
    }

    /// Then the old one runs from where it lies, and nobody throws it away.
    @Test func aCopyThatCannotBePutBackIsNotLost() async {
        let outside = Outside(), updater = updater(outside)
        outside.set { ($0.start, $0.isStuck) = (.diesAfterTakingOver, true) }
        await updater.look()
        await updater.changeOver()
        await outside.leaving?.value
        #expect(outside.done.suffix(3) == ["open", "put old back", "open old"])
        let stuck = Updater.State.failed("0.17.0 does not work here. Please load Volaire again from its page")
        #expect(updater.state == stuck && updater.farewell == nil)
        outside.set { $0.newest = "0.16.3" }
        await updater.look()
        updater.quit()
        #expect(updater.state == .idle && outside.done.last == "open old")
        // The copy that runs from there says so too, and does not update itself in a folder that will be emptied.
        let stray = Updater(mine: Version("0.16.3")!, errands: outside.errands, isStray: true, defaults: outside.defaults)
        outside.set { ($0.newest, $0.done) = ("0.17.1", []) }
        #expect(stray.state == stuck)
        await stray.look()
        #expect(stray.state == stuck)
        await stray.look(byHand: true)
        #expect(stray.state == stuck && outside.done.isEmpty)
    }

    /// Whoever quits Volaire while it puts the new version in place wants no Volaire.
    @Test func nothingIsOpenedForSomebodyWhoHasQuit() async {
        let outside = Outside(), updater = updater(outside)
        outside.duringInstall = { [unowned outside] in
            outside.leaving = Task { await updater.leave() }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await updater.look()
        await updater.changeOver()
        await outside.leaving?.value
        updater.quit()
        #expect(updater.state == .idle && outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", "clear old"])
        #expect(self.updater(outside).state == .idle)
    }

    /// Neither the new nor the old one is where it should be, so the user has to know, whoever asked for the update.
    @Test func aBrokenPlaceIsNotKeptQuiet() async {
        let outside = Outside(), updater = updater(outside)
        updater.isFree = { true }
        outside.set { $0.isBroken = true }
        await updater.look()
        await updater.changeOverIfFree()
        #expect(updater.state == .failed("0.17.0 does not work here. Please load Volaire again from its page") && outside.done.count == 2)
        // It does not try the same one again by itself, and the message stays.
        let before = updater.state
        await updater.look()
        #expect(updater.state == before && outside.done.count == 2)
    }

    /// Whatever goes wrong with the new copy, there is one that works.
    @Test(arguments: [true, false]) func aCopyThatDoesNotRunIsTakenBack(_ quietly: Bool) async {
        let open = quietly ? "open quietly" : "open"
        for (start, after) in [(Outside.Start.never, ["put old back"]), (.dies, ["put old back"]), (.hangs, ["end", "put old back"]), (.hangsLate, ["end", "put old back", open]), (.diesAfterTakingOver, ["put old back", open]), (.diesFirst, ["put old back", open])] {
            let outside = Outside(), updater = updater(outside)
            // Only one that hangs takes that long. On a busy Mac, the others must not run out of time.
            updater.patience = [.hangs, .hangsLate].contains(start) ? 0.5 : 20
            updater.isFree = { true }
            outside.set { $0.start = start }
            await updater.look()
            if quietly { await updater.changeOverIfFree() } else { await updater.changeOver() }
            await outside.leaving?.value
            #expect(outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", open] + after, "\(start)")
            guard case .failed(let why) = updater.state else { Issue.record("\(updater.state)"); continue }
            #expect(why.contains("0.17.0 did not start") && updater.farewell == nil)
            updater.quit()
            #expect(!outside.done.contains("clear old"))
            // The copy that goes on knows of it, and leaves that version alone.
            let next = self.updater(outside)
            next.isFree = { true }
            #expect(next.state == updater.state)
            outside.set { ($0.done, $0.start) = ([], .well) }
            await next.look()
            await next.changeOverIfFree()
            #expect(outside.done.isEmpty && next.state == updater.state)
            // Unless somebody wants it, and then too it does not happen by itself.
            await next.look(byHand: true)
            await next.changeOverIfFree()
            #expect(outside.done == ["load 0.17.0"] && next.state == .ready(Version("0.17.0")!))
            outside.set { $0.newest = "0.17.1" }
            await next.look()
            #expect(next.state == .ready(Version("0.17.1")!))
            // And when it is the one that runs, that is over.
            #expect(self.updater(outside, mine: "0.17.0").state == .idle)
        }
    }

    @Test func whatIsNoGoodForThisMacIsLoadedOnce() async {
        let outside = Outside(), updater = updater(outside)
        outside.set { $0.trouble = .tooNew("99.0") }
        for _ in 0..<3 { await updater.look() }
        #expect(updater.state == .idle && outside.done == ["load 0.17.0"])
        await updater.look(byHand: true)
        #expect(updater.state == .failed("The new version needs macOS 99.0") && outside.done.count == 2)
        // The internet is another matter.
        outside.set { ($0.trouble, $0.digest) = (.wrongFile, "ef") }
        for _ in 0..<2 { await updater.look() }
        #expect(outside.done.count == 4)
    }

    /// By hand, or by somebody else who uses this Mac.
    @Test func aNewerOneThatIsAlreadyThereIsOnlyOpened() async {
        let outside = Outside(), updater = updater(outside)
        outside.set { $0.there = "0.17.1" }
        await updater.look()
        await updater.changeOver()
        await outside.leaving?.value
        updater.quit()
        #expect(updater.state == .idle && outside.done == ["load 0.17.0", "install 0.17.0 0.17.0", "open"])
        // That one is judged, and not the one that was loaded.
        let quitting = Outside(), one = self.updater(quitting)
        quitting.set { ($0.there, $0.start) = ("0.17.1", .isQuit) }
        await one.look()
        await one.changeOver()
        #expect(one.state == .idle && quitting.done.last == "open")
        // It does not work, and there is no other. This one is about to go, so it has to say that.
        let broken = Outside(), last = self.updater(broken)
        broken.set { ($0.there, $0.start) = ("0.17.1", .diesAfterTakingOver) }
        await last.look()
        await last.changeOver()
        #expect(broken.done.last == "open" && last.farewell == "0.17.1 does not work here. Please load Volaire again from its page")
        #expect(self.updater(broken).state == .failed("0.17.1 did not start, so the version before it is back"))
    }

    @Test func itOnlyChangesOverWhenNobodyWouldNotice() async throws {
        let voice = Voice(defaults: Slate(), othersSound: { OtherSound() }, reader: { nil }) { throw VoiceIssue.microphone }
        let desktop = Desktop(studio: Studio(connection: FictionalPlan()), voice: voice)
        #expect(!desktop.isFree)
        let longAgo = Date() - Updater.calm - 1
        desktop.used = longAgo
        #expect(desktop.isFree)
        // Somebody writes, or has left something in the field.
        desktop.goal = "Open the"
        #expect(!desktop.isFree)
        desktop.goal = ""
        #expect(desktop.isFree)
        // Somebody speaks, to whomever.
        voice.hear(.began)
        #expect(!desktop.isFree)
        voice.hear(.nothing)
        #expect(desktop.isFree)
        // It was for somebody else, so there are two who talk.
        voice.judge = { _, _, _ in Task { false } }
        for event in [Heard.began, .words("so I told her"), .paused(Words("so I told her")), .ended(Words("so I told her"))] { voice.hear(event) }
        try await until { voice.isSilent }
        #expect(voice.isTalkedOver && !desktop.isFree)
        voice.close()
        let inCall = Desktop(studio: Studio(connection: FictionalPlan()), voice: Voice(defaults: Slate(), othersSound: { OtherSound(recording: ["us.zoom.xos"]) }, reader: { nil }) { throw VoiceIssue.microphone })
        inCall.used = longAgo
        #expect(!inCall.isFree)
        voice.aftermath = 0
        #expect(desktop.isFree)
        desktop.took(keys: true)
        desktop.used = longAgo
        #expect(!desktop.isFree)
        desktop.took(keys: false)
        #expect(!desktop.isFree && desktop.used > longAgo)
        desktop.used = longAgo
        #expect(desktop.isFree)
        let welcome = Welcome(hears: false, access: .init(has: { _ in false }, ask: { _, _ in }))
        desktop.begin(welcome, in: nil)
        desktop.used = longAgo
        #expect(!desktop.isFree)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<6000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition())
    }

    // MARK: Files

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "volaire-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Something that looks like Volaire from the outside.
    private func fake(_ version: String, in folder: URL) throws -> URL {
        let app = folder.appending(path: "Volaire.app"), contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try (["CFBundleShortVersionString": version, "CFBundleIdentifier": "app.volaire.mac", "CFBundleExecutable": "Volaire", "CFBundlePackageType": "APPL"] as NSDictionary).write(to: contents.appending(path: "Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: contents.appending(path: "MacOS/Volaire"))
        return app
    }

    private static let seal = Seal(app: "identifier \"app.volaire.mac\" and anchor apple generic", disk: "anchor apple generic")

    @Test func nothingWithoutTheRightSignatureGetsIn() async throws {
        let room = try folder(), old = try fake("0.16.3", in: room.appending(path: "old")), new = try fake("0.17.0", in: room.appending(path: "new"))
        defer { try? FileManager.default.removeItem(at: room) }
        #expect(throws: Updater.Trouble.notSigned) { try Self.seal.checkApp(new, is: Version("0.17.0")!) }
        #expect(throws: Updater.Trouble.notSigned) { try Delivery.install(new, Version("0.17.0")!, over: old, Version("0.16.3")!, Self.seal) }
        // Whoever has put another one there meanwhile keeps it.
        for mine in ["0.16.2", "0.16.4"] { #expect(throws: Updater.Trouble.changed) { try Delivery.install(new, Version("0.17.0")!, over: old, Version(mine)!, Self.seal) } }
        #expect(NSDictionary(contentsOf: old.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String == "0.16.3")

        let data = Data("no image".utf8), file = room.appending(path: "file"), shelf = room.appending(path: "shelf")
        try data.write(to: file)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        for (size, digest, trouble) in [(8, digest, Updater.Trouble.notSigned), (9, digest, .wrongFile), (8, "ab12", .wrongFile)] {
            let offer = try #require(Offer(Self.answer(size: size, digest: "sha256:" + digest)))
            await #expect(throws: trouble) { try await Delivery.unpack(file, offer, to: shelf, Self.seal) }
        }
        #expect(!FileManager.default.fileExists(atPath: shelf.path))
    }

    @Test func aNewerMacOSIsNoticed() {
        for least in ["14.0", "14", "15.2.1", ""] { #expect(Seal.runs(from: least), "\(least)") }
        for least in ["99.0", "99", "99.1.2", "x"] { #expect(!Seal.runs(from: least), "\(least)") }
        let now = ProcessInfo.processInfo.operatingSystemVersion
        #expect(Seal.runs(from: "\(now.majorVersion).\(now.minorVersion)") && !Seal.runs(from: "\(now.majorVersion).\(now.minorVersion + 1)"))
        let version = Version("0.17.0")!
        #expect(throws: Never.self) { try Seal.check(["CFBundleShortVersionString": "0.17.0", "LSMinimumSystemVersion": "14.0"], is: version) }
        #expect(throws: Updater.Trouble.tooNew("99.0")) { try Seal.check(["CFBundleShortVersionString": "0.17.0", "LSMinimumSystemVersion": "99.0"], is: version) }
        for other in [["CFBundleShortVersionString": "0.16.0"], [:]] { #expect(throws: Updater.Trouble.notSigned) { try Seal.check(other, is: version) } }
    }

    /// What GitHub gets to see. Another end of the line on this Mac shows it.
    @Test func aQuestionSaysNothingAboutTheUser() async throws {
        let line = try NWListener(using: .tcp, on: .any), seen = OSAllocatedUnfairLock(initialState: [String]())
        line.newConnectionHandler = { call in
            call.start(queue: .global())
            call.receive(minimumIncompleteLength: 1, maximumLength: 9999) { data, _, _, _ in
                seen.withLock { $0.append(String(decoding: data ?? Data(), as: UTF8.self)) }
                call.send(content: Data("HTTP/1.1 200 OK\r\nSet-Cookie: a=b\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in call.cancel() })
            }
        }
        line.start(queue: .global())
        defer { line.cancel() }
        try await until { (line.port?.rawValue ?? 0) > 0 }
        let address = URL(string: "http://127.0.0.1:\(line.port!.rawValue)/")!
        for _ in 0..<2 { _ = try await Delivery.session.data(from: address) }
        let all = seen.withLock { $0 }
        #expect(all.count == 2)
        for one in all {
            let lines = one.split(separator: "\r\n").dropFirst().map { $0.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) } }
            let said = Dictionary(lines.map { ($0[0].lowercased(), $0.last ?? "") }) { first, _ in first }
            #expect(said["user-agent"] == "Volaire" && said["accept-language"] == "en" && said["cookie"] == nil)
            #expect(Set(said.keys).isSubset(of: ["host", "user-agent", "accept", "accept-language", "accept-encoding", "connection", "priority"]), "\(said)")
        }
    }

    /// Tests are not signed for others, and neither is a copy that somebody has built.
    @Test func aCopyOfOnesOwnDoesNotReplaceItself() { #expect(Seal.mine() == nil && Updater() == nil) }

    /// With a real release: VOLAIRE_UPDATE_IMAGE is the image and VOLAIRE_UPDATE_VERSION what is in it. It never starts anything.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOLAIRE_UPDATE_IMAGE"] != nil)) func aRealReleaseFindsItsWay() async throws {
        let files = FileManager.default, image = URL(filePath: ProcessInfo.processInfo.environment["VOLAIRE_UPDATE_IMAGE"]!), version = Version(ProcessInfo.processInfo.environment["VOLAIRE_UPDATE_VERSION"] ?? "")!
        let room = try folder(), shelf = room.appending(path: "shelf")
        defer { try? files.removeItem(at: room) }
        let data = try Data(contentsOf: image), digest = "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        func offer(_ version: Version) -> Offer { Offer(Self.answer("v\(version)", size: data.count, digest: digest))! }
        // What this copy is signed like comes from the installed app.
        var code: SecStaticCode?
        SecStaticCodeCreateWithPath(URL(filePath: "/Applications/Volaire.app") as CFURL, [], &code)
        let installed = try #require(code), seal = try #require(Seal.of(installed))
        let app = try await Delivery.unpack(image, offer(version), to: shelf, seal)
        #expect(!files.fileExists(atPath: shelf.appending(path: "disk/Volaire.app").path))
        // Into the place of an older one.
        let old = try fake("0.1.0", in: room.appending(path: "old")), mine = Version("0.1.0")!
        // Something in it was changed while it lay on the shelf.
        let bad = room.appending(path: "bad/Volaire.app")
        try files.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: app, to: bad)
        try Data("x".utf8).write(to: bad.appending(path: "Contents/Resources/Hunch.bin"))
        #expect(throws: Updater.Trouble.notSigned) { try Delivery.install(bad, version, over: old, mine, seal) }
        #expect(files.fileExists(atPath: old.appending(path: "Contents/MacOS/Volaire").path) && !files.fileExists(atPath: old.appending(path: "Contents/Resources").path))
        // A link in the place of a file or of all of it.
        let linked = room.appending(path: "linked/Volaire.app"), link = room.appending(path: "link.app")
        try files.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: app, to: linked)
        try seal.checkApp(linked, is: version)
        try files.moveItem(at: linked.appending(path: "Contents/_CodeSignature"), to: room.appending(path: "signature"))
        try files.createSymbolicLink(at: linked.appending(path: "Contents/_CodeSignature"), withDestinationURL: room.appending(path: "signature"))
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        for bad in [linked, link] { #expect(throws: Updater.Trouble.notSigned) { try Delivery.install(bad, version, over: old, mine, seal) } }
        // There and back again, and then for good.
        let before = try #require(try Delivery.install(app, version, over: old, mine, seal).old)
        try seal.checkApp(old, is: version)
        #expect(files.fileExists(atPath: before.appending(path: "Contents/MacOS/Volaire").path) && !files.fileExists(atPath: before.appending(path: "Contents/Resources").path))
        try Delivery.putBack(before, to: old)
        #expect(!files.fileExists(atPath: old.appending(path: "Contents/Resources").path) && !files.fileExists(atPath: before.deletingLastPathComponent().path))
        Delivery.clear(try #require(try Delivery.install(app, version, over: old, mine, seal).old))
        try seal.checkApp(old, is: version)
        // No room for it.
        let closed = room.appending(path: "closed")
        try files.createDirectory(at: closed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        await #expect(throws: Updater.Trouble.noRoom) { try await Delivery.unpack(image, offer(version), to: closed.appending(path: "shelf"), seal) }
        // It is there already, and newer than this copy.
        let again = try Delivery.install(app, version, over: old, mine, seal)
        #expect(again.there == version && again.old == nil)
        // An old release under a new number.
        await #expect(throws: Updater.Trouble.notSigned) { try await Delivery.unpack(image, offer(Version("9.0.0")!), to: shelf, seal) }
        // Another maker.
        let other = Seal(app: seal.app.replacing(#/subject\.OU\] = \"?\w+\"?/#, with: "subject.OU] = AAAAAAAAAA"), disk: seal.disk)
        #expect(other.app != seal.app)
        #expect(throws: Updater.Trouble.notSigned) { try other.checkApp(old, is: version) }
        let stranger = Seal(app: seal.app, disk: seal.disk.replacing(#/\"\w{10}\"/#, with: "\"AAAAAAAAAA\""))
        #expect(stranger.disk != seal.disk)
        await #expect(throws: Updater.Trouble.notSigned) { try await Delivery.unpack(image, offer(version), to: shelf, stranger) }
    }
}
