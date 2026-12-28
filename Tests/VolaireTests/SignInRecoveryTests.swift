import CoreGraphics
import CoreVideo
import Foundation
import Testing
import os
@testable import Volaire
@testable import VolaireAuth
@testable import VolaireLive
@testable import VolaireTransport

private let terra = [PlanModel(id: "gpt-6.1-terra", name: "Terra")]

private final class MemStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretItem: Data] = [
        .registration: Data(#"{"clientID":"oaiapp_x","subject":"user","planGranted":true,"scope":"\#(OpenAI.requestedScope)"}"#.utf8),
        .renewal: Data("renewal-1".utf8)]
    var items: [SecretItem: Data] { lock.withLock { values } }
    func contains(_ item: SecretItem) throws -> Bool { lock.withLock { values[item] != nil } }
    func read(_ item: SecretItem) throws -> Data? { lock.withLock { values[item] } }
    func write(_ data: Data, _ item: SecretItem) throws { lock.withLock { values[item] = data } }
    func delete(_ item: SecretItem) throws { lock.withLock { values[item] = nil } }
}

/// Signs out like PlanConnection, but the Keychain keeps the item.
@MainActor private final class StickyPlan: PlanConnecting {
    var expiresAt: Date?
    var renewable = true
    var session = 0
    var ended: (@MainActor () -> Void)?
    var saves = 0, sticky = true
    var liveError: any Error = PlanSignInError.network
    var connectWith: () async throws -> [PlanModel] = { terra }
    func save() async -> Bool { saves += 1; return true }
    func renew() async throws -> Date? { expiresAt = Date().addingTimeInterval(3600); return expiresAt }
    func resume() async throws -> [PlanModel]? { _ = try await renew(); return terra }
    func live(after refused: LiveClient?) async throws -> LiveClient { throw liveError }
    func connect() async throws -> [PlanModel] { try await connectWith() }
    func complete(model: String, input: String) async throws -> String { "" }
    func disconnect() throws { session += 1; expiresAt = nil; renewable = false; if sticky { throw PlanSignInError.storage } }
    func forget() throws { try disconnect() }
}

private final class Blank: World, @unchecked Sendable {
    private let done = OSAllocatedUnfairLock(initialState: [String]())
    var steps: [String] { done.withLock { $0 } }
    let button: Target
    init(_ button: Target = Target(app: "Fixture", role: "AXButton", names: ["Open"])) { self.button = button }
    private let picture: Frame = {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, nil, &buffer)
        return Frame(buffer: buffer!, shown: 0, number: 1, quietRows: 0)!
    }()
    func open() async throws {}
    func close() {}
    func scene() async throws -> VolaireLive.Scene {
        Scene(shots: [.init(lens: Lens(display: 1, bounds: CGRect(x: 0, y: 0, width: 320, height: 200), picture: CGSize(width: 320, height: 200)), frame: picture)])
    }
    let changes = 1, news = 1
    let newsShown: TimeInterval = 0
    let stirred: TimeInterval = 0
    func changed(within seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(20)) }
    func front() async -> (pid: pid_t, text: String) { (1, "Fixture") }
    let frontPID: pid_t = 1
    func hasWindow(_ pid: pid_t) -> Bool { true }
    let frontWindow: CGRect? = nil
    func reading() async throws -> Reading? { nil }
    func target(at point: CGPoint) async -> Target { button }
    func raise(at point: CGPoint) async -> Bool { false }
    func newest(in area: CGRect) -> TimeInterval { 0 }
    func find(_ name: String, scrolling: Bool) async -> Found { .none }
    func command(_ path: [String]) async -> Command { .silent }
    func focus(submitting: Bool) async -> Target { button }
    func selection(at point: CGPoint) async -> Target? { Target() }
    func release() {}
    func perform(_ step: Step, at points: [CGPoint]) async throws -> pid_t? { done.withLock { $0.append("\(step)") }; return nil }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SignInRecoveryTests {
    private func settle(_ studio: Studio) async throws { while studio.pending { try await Task.sleep(for: .milliseconds(1)) } }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition())
    }

    /// Claim 9: which view the panel shows once the error is there.
    @Test func wrongAccountErrorIsOnTheVisiblePanel() async throws {
        let plan = SavedPlan()
        plan.resumeWith = { try await Task.sleep(for: .milliseconds(100)); plan.expiresAt = Date().addingTimeInterval(3600); return terra }
        plan.connectWith = { throw PlanSignInError.accountMismatch }
        let desktop = Desktop(studio: Studio(connection: plan))
        desktop.studio.signIn()
        try await settle(desktop.studio)
        #expect(desktop.studio.error == PlanSignInError.accountMismatch.localizedDescription)
        await desktop.studio.resumed()
        #expect(desktop.studio.signedIn && desktop.usesLive)
        #expect(desktop.studio.signInIssue == PlanSignInError.accountMismatch.localizedDescription)
        desktop.studio.dismissSignInIssue()
        #expect(desktop.studio.signInIssue == nil && desktop.studio.error == nil)
    }

    @Test func aRefusalAtLaunchSaysSo() async throws {
        let plan = SavedPlan(); plan.renewals = [.success(nil)]
        let studio = Studio(connection: plan)
        studio.resume(); await studio.resumed()
        #expect(!studio.signedIn && !studio.resuming)
        #expect(studio.error != nil, "docs/model-access.md promises the panel says so")
    }

    @Test(arguments: [PlanSignInError.exchangeFailed, .storage, .scopeRejected])
    func aFailureThatNeverPassesIsReported(error: PlanSignInError) async throws {
        let plan = SavedPlan(); var tries = 0
        plan.resumeWith = { tries += 1; throw error }
        let desktop = Desktop(studio: Studio(connection: plan))
        desktop.studio.resume()
        desktop.live.submit("open it")
        try await until { !desktop.live.running }
        #expect(desktop.live.phase == .failed && desktop.live.message == error.localizedDescription)
        #expect(desktop.goal == "open it", "the words are gone")
        #expect(desktop.studio.signInIssue == error.localizedDescription && plan.saved)
        #expect(desktop.studio.resuming == PlanConnection.canRetry(error))
        // Asking again does not wait for the next try.
        if desktop.studio.resuming { let before = tries; desktop.live.submit("again"); try await until { !desktop.live.running }; #expect(tries == before + 1) }
        desktop.live.stop(); desktop.studio.signOut()
    }

    @Test(arguments: [401, 0]) func aModelListThatFailsKeepsTheSavedSignIn(status: Int) async throws {
        let plan = SavedPlan()
        plan.connectWith = {
            plan.expiresAt = Date().addingTimeInterval(3600)
            if status == 0 { throw ConnectionError.noModels }
            throw PlanError.rejected(.init(status: status, code: nil, param: nil, requestID: nil))
        }
        let studio = Studio(connection: plan)
        studio.signIn(); try await settle(studio)
        #expect(plan.saved, "deleted without trying to renew")
    }

    @Test func wordsComeBackWhenTheNetworkIsDown() async throws {
        let plan = StickyPlan()
        plan.expiresAt = Date().addingTimeInterval(3600)
        let studio = Studio(connection: plan)
        studio.signIn(); try await settle(studio)
        let live = LiveSession(studio: studio, world: Blank())
        var back: [String] = []; live.returned = { back.append($0) }
        live.submit("a long request"); try await until { !live.running }
        #expect(back == ["a long request"])
    }

    @Test func renewedAccessDoesNotCutAReply() async throws {
        let answer = Data(#"{"access_token":"access-2","refresh_token":"renewal-2","token_type":"Bearer","expires_in":3600}"#.utf8)
        let answers = OSAllocatedUnfairLock(initialState: 0)
        let auth = PlanSignIn(.init(store: MemStore(), open: { _ in false }, send: { _ in
            let n = answers.withLock { $0 += 1; return $0 }
            return (Data(String(decoding: answer, as: UTF8.self).replacingOccurrences(of: "access-2", with: "access-\(n)").utf8), 200)
        }))
        let connection = PlanConnection(auth: auth)
        let first = try await connection.live(after: nil)
        _ = try await connection.renew()
        let second = try await connection.live(after: nil)
        #expect(first !== second)
        #expect(await !first.isClosed)
        try connection.disconnect()
        for _ in 0..<200 where await !first.isClosed { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await first.isClosed, "signing out left an old connection open")

        let plan = StickyPlan(); plan.expiresAt = Date().addingTimeInterval(3600)
        let studio = Studio(connection: plan)
        studio.signIn(); try await settle(studio)
        let live = LiveSession(studio: studio, world: Blank(), mind: { _ in AsyncThrowingStream { $0.finish(throwing: CancellationError()) } })
        live.submit("go"); try await until { !live.running }
        #expect(!live.message.contains("CancellationError"))
    }

    /// First sign-in ever: the browser part is done, models load, the user presses Cancel.
    @Test func cancelMeansCancel() async throws {
        let plan = SavedPlan(); plan.saved = false
        plan.connectWith = { plan.saved = true; plan.expiresAt = Date().addingTimeInterval(3600); try await Task.sleep(for: .seconds(20)); return terra }
        plan.renewals = [.success(Date().addingTimeInterval(3600))]
        let studio = Studio(connection: plan)
        studio.signIn(); try await Task.sleep(for: .milliseconds(30))
        studio.stop(); try await settle(studio); await studio.resumed()
        #expect(!studio.signedIn, "signed in although the user cancelled")
    }

    @Test func aSignedOutAccountStaysOut() async throws {
        let plan = StickyPlan()
        let studio = Studio(connection: plan)
        studio.resume(); await studio.resumed(); try #require(studio.signedIn)
        studio.signOut()
        #expect(!studio.signedIn && studio.error != nil)
        plan.connectWith = { throw PlanSignInError.declined }
        studio.signIn(); try await settle(studio); await studio.resumed()
        #expect(!studio.signedIn, "declining a new sign-in brought the signed-out account back")
    }

    @Test func studioSavesAnUnsavedRenewal() async throws {
        let plan = StickyPlan()
        let studio = Studio(connection: plan)
        studio.resume(); await studio.resumed(); try await Task.sleep(for: .milliseconds(30))
        #expect(plan.saves >= 1)
    }

    @Test func quittingWaitsLongerThanFiveSeconds() async throws {
        let store = MemStore()
        let auth = PlanSignIn(.init(store: store, open: { _ in false }, send: { _ in
            try await Task.sleep(for: .seconds(7))
            return (Data(#"{"access_token":"a","refresh_token":"renewal-2","token_type":"Bearer","expires_in":3600}"#.utf8), 200)
        }))
        let connection = PlanConnection(auth: auth)
        let renewal = Task { try await connection.renew() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(connection.settling)
        await connection.settle()
        #expect(store.items[.renewal] == Data("renewal-2".utf8) && !connection.settling)
        _ = try await renewal.value
    }

    @Test func aYesStepsAsideFirst() async throws {
        let world = Blank(Target(app: "Mail", bundle: "com.apple.mail", role: "AXButton", names: ["Send"]))
        let plan = StickyPlan(); plan.expiresAt = Date().addingTimeInterval(3600)
        let studio = Studio(connection: plan)
        studio.signIn(); try await settle(studio)
        let sent = OSAllocatedUnfairLock(initialState: 0)
        let live = LiveSession(studio: studio, world: world, mind: { _ in
            let n = sent.withLock { $0 += 1; return $0 }
            return AsyncThrowingStream { sink in
                sink.yield(.call(id: "\(n)")); sink.yield(.commands(n == 1 ? "click 10,10 Send\n" : "done ok\n")); sink.yield(.finished(LiveUsage())); sink.finish()
            }
        }, reading: 0)
        live.submit("send it")
        try await until { if case .confirming = live.phase { true } else { false } }
        var aside = false
        live.stepAside = { try? await Task.sleep(for: .milliseconds(200)); #expect(world.steps.isEmpty); aside = true }
        live.decide(true)
        try await until { !world.steps.isEmpty }
        #expect(aside)
        live.stop()
    }

    /// macOS asks for the Keychain at launch. The user signs out, then clicks Connect, then Cancel.
    @Test func anOpenKeychainPromptDoesNotBlockConnecting() async throws {
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let auth = PlanSignIn(.init(store: SlowStore(), open: { _ in opened.withLock { $0 += 1 }; return false }, send: { _ in throw PlanSignInError.network }))
        let studio = Studio(connection: PlanConnection(auth: auth))
        studio.resume()
        try await Task.sleep(for: .milliseconds(100))
        studio.signOut()
        studio.signIn()
        try await Task.sleep(for: .milliseconds(700))
        studio.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!studio.pending, "Cancel does nothing until the prompt is answered")
        // A new try gets through as soon as macOS answers, although the old renewal never does.
        studio.signIn()
        try await settle(studio)
        #expect(opened.withLock { $0 } == 1)
        studio.signOut()
    }
}

private final class SlowStore: SecretStore, @unchecked Sendable {
    func contains(_ item: SecretItem) throws -> Bool { true }
    func read(_ item: SecretItem) throws -> Data? { Thread.sleep(forTimeInterval: 1); return nil }
    func write(_ data: Data, _ item: SecretItem) throws {}
    func delete(_ item: SecretItem) throws {}
}
