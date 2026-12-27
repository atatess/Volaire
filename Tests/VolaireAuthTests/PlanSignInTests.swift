import Foundation
import Security
import Testing
@testable import VolaireAuth

// Everything here is synthetic: an in-memory store, a throwaway RSA key, a fake token
// endpoint and a fake browser that only calls the loopback listener.

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlanSignInTests {
    @Test(arguments: [("invalid_client", PlanSignInError.invalidClient), ("invalid_grant", .invalidGrant),
                       ("invalid_scope", .scopeRejected), ("unexpected", .exchangeFailed)])
    func tokenErrorsDoNotSurfaceFreeText(code: String, expected: PlanSignInError) async {
        let world = World()
        world.server.tokenStatus = 400
        world.server.deniedWith = code
        await #expect(throws: expected) { try await world.signIn.signIn() }
        #expect(!expected.localizedDescription.contains("SENSITIVE"))
        #expect(!world.signIn.registered)
    }

    @Test func unavailableSigningKeysDoNotSpendCode() async {
        let world = World()
        world.server.keyStatus = 503
        await #expect(throws: PlanSignInError.temporarilyUnavailable) { try await world.signIn.signIn() }
        #expect(world.server.exchanges.isEmpty)
    }

    @Test func firstSignInRegistersAndReturnsToken() async throws {
        let world = World()
        #expect(!world.signIn.registered)
        #expect(try await world.signIn.signIn() == World.accessToken)
        #expect(world.signIn.registered)

        let request = try #require(world.authorizations.first)
        #expect(request["client_id"] == "dynamic_agent_client")
        #expect(request["agent_name_hint"] == "Volaire")
        #expect(request["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(request["resource"] == "https://api.openai.com/v1")
        #expect(request["code_challenge_method"] == "S256")
        #expect(request["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        #expect(request["ext_agent_host_id"]?.hasPrefix("urn:uuid:") == true)

        let exchange = try #require(world.server.exchanges.first)
        #expect(exchange["client_id"] == World.clientID)
        #expect(exchange["redirect_uri"] == request["redirect_uri"])
        #expect(exchange["resource"] == request["resource"])
        let digest = SHA256Text.challenge(try #require(exchange["code_verifier"]))
        #expect(digest == request["code_challenge"])

        let stored = world.store.items.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(!stored.contains(World.accessToken))
        #expect(!stored.contains("eyJ"))
    }

    @Test func expiryFollowsTheLastSuccessfulSignIn() async throws {
        let world = World()
        #expect(world.signIn.expiresAt == nil)
        world.server.expiresIn = 120
        let before = Date()
        _ = try await world.signIn.signIn()
        let expiry = try #require(world.signIn.expiresAt)
        #expect(expiry >= before.addingTimeInterval(120))
        #expect(expiry <= Date().addingTimeInterval(120))

        world.server.tokenStatus = 500
        await #expect(throws: PlanSignInError.serverError) { try await world.signIn.signIn() }
        #expect(world.signIn.expiresAt == expiry)
    }

    @Test(arguments: [
        (400, PlanSignInError.exchangeFailed), (429, .rateLimited), (500, .serverError),
        (502, .serverError), (503, .temporarilyUnavailable),
    ])
    func httpFailuresAreNamed(status: Int, expected: PlanSignInError) async {
        let world = World()
        world.server.tokenStatus = status
        await #expect(throws: expected) { try await world.signIn.signIn() }
        world.server.tokenStatus = 200
        world.server.keyStatus = status
        await #expect(throws: expected) { try await world.signIn.signIn() }
        #expect(world.signIn.expiresAt == nil)
    }

    @Test(arguments: [
        ("invalid_scope", PlanSignInError.scopeRejected), ("server_error", .serverError),
        ("temporarily_unavailable", .temporarilyUnavailable), ("something_else", .invalidCallback),
    ])
    func callbackErrorsAreNamed(code: String, expected: PlanSignInError) async {
        let world = World()
        world.extraQuery = "error=\(code)&error_description=SECRET"
        await #expect(throws: expected) { try await world.signIn.signIn() }
        #expect(expected.errorDescription?.contains("SECRET") == false)
        #expect(world.server.exchanges.isEmpty)
    }

    @Test func returningSignInReusesClientAndHostWithFreshSecrets() async throws {
        let world = World()
        _ = try await world.signIn.signIn()
        world.issuedClientID = nil
        _ = try await world.signIn.signIn()
        let (first, second) = (world.authorizations[0], world.authorizations[1])
        #expect(second["client_id"] == World.clientID)
        #expect(second["agent_name_hint"] == nil)
        #expect(second["prompt"] == nil)
        #expect(second["ext_agent_host_id"] == first["ext_agent_host_id"])
        for name in ["state", "nonce", "code_challenge"] { #expect(second[name] != first[name]) }
    }

    @Test func disconnectSignsOutButKeepsAccountAndClient() async throws {
        let world = World()
        _ = try await world.signIn.signIn()
        let before = world.store.items
        try world.signIn.disconnect()
        #expect(world.signIn.registered)
        #expect(world.signIn.expiresAt == nil)
        #expect(world.store.items == before)

        world.server.claims["sub"] = "someone-else"
        world.issuedClientID = nil
        await #expect(throws: PlanSignInError.accountMismatch) { try await world.signIn.signIn() }
        #expect(world.authorizations[1]["client_id"] == World.clientID)
        #expect(world.store.items == before)
    }

    @Test func disconnectKeepsClientIssuedBeforeExchangeSucceeded() async throws {
        let world = World()
        world.server.tokenStatus = 503
        await #expect(throws: PlanSignInError.temporarilyUnavailable) { try await world.signIn.signIn() }
        try world.signIn.disconnect()
        world.server.tokenStatus = 200
        _ = try await world.signIn.signIn()
        #expect(world.authorizations[1]["client_id"] == World.clientID)
    }

    @Test func forgetRegistrationDeletesItButKeepsHost() async throws {
        let world = World()
        _ = try await world.signIn.signIn()
        try world.signIn.forgetRegistration()
        #expect(world.signIn.expiresAt == nil)
        #expect(!world.signIn.registered)
        #expect(world.store.items.keys.map(\.rawValue) == ["host-id"])
        _ = try await world.signIn.signIn()
        #expect(world.authorizations[1]["client_id"] == "dynamic_agent_client")
        #expect(world.authorizations[1]["ext_agent_host_id"] == world.authorizations[0]["ext_agent_host_id"])
    }

    @Test(arguments: [nil, "", "openid profile email", "openid resource.invoke", "chatgpt.tokens.use.directory resource.invoke"])
    func missingPlanScopeReturnsNoToken(scope: String?) async throws {
        let world = World()
        world.server.scope = scope
        await #expect(throws: PlanSignInError.planNotGranted) { try await world.signIn.signIn() }
        world.server.scope = World.planScope
        #expect(try await world.signIn.signIn() == World.accessToken)
        #expect(world.authorizations[1]["client_id"] == World.clientID)
        #expect(world.authorizations[1]["prompt"] == "consent")
    }

    @Test func differentAccountIsRejectedAndRegistrationKept() async throws {
        let world = World()
        _ = try await world.signIn.signIn()
        let before = world.store.items
        world.server.claims["sub"] = "someone-else"
        await #expect(throws: PlanSignInError.accountMismatch) { try await world.signIn.signIn() }
        #expect(world.store.items == before)
    }

    @Test func changedOrMissingClientIDIsRejected() async throws {
        let world = World()
        world.issuedClientID = nil
        await #expect(throws: PlanSignInError.invalidCallback) { try await world.signIn.signIn() }
        world.issuedClientID = "dynamic_agent_client"
        await #expect(throws: PlanSignInError.invalidCallback) { try await world.signIn.signIn() }
        world.issuedClientID = World.clientID
        _ = try await world.signIn.signIn()
        world.issuedClientID = "oaiapp_other"
        await #expect(throws: PlanSignInError.invalidCallback) { try await world.signIn.signIn() }
        #expect(world.server.exchanges.count == 1)
    }

    @Test func declineStopsBeforeExchange() async throws {
        let world = World()
        world.extraQuery = "error=access_denied"
        await #expect(throws: PlanSignInError.declined) { try await world.signIn.signIn() }
        #expect(world.server.exchanges.isEmpty)
        #expect(!world.signIn.registered)
    }

    @Test func failedExchangeKeepsIssuedClientForRetry() async throws {
        let world = World()
        world.server.tokenStatus = 400
        await #expect(throws: PlanSignInError.exchangeFailed) { try await world.signIn.signIn() }
        #expect(!world.signIn.registered)
        world.server.tokenStatus = 200
        _ = try await world.signIn.signIn()
        #expect(world.authorizations[1]["client_id"] == World.clientID)
    }

    @Test(arguments: ["expired", "type", "header"])
    func unusableAccessTokenIsRejected(problem: String) async throws {
        let world = World()
        switch problem {
        case "expired": world.server.expiresIn = 0
        case "type": world.server.tokenType = "DPoP"
        default: world.server.accessToken = "bad\r\nInjected: 1"
        }
        await #expect(throws: PlanSignInError.exchangeFailed) { try await world.signIn.signIn() }
    }

    @Test func invalidIdentityStoresNoRegistration() async throws {
        let world = World()
        world.server.claims["nonce"] = "replayed"
        await #expect(throws: PlanSignInError.invalidIdentity) { try await world.signIn.signIn() }
        #expect(!world.signIn.registered)
    }

    @Test func wrongStateIsIgnoredUntilTimeout() async throws {
        let world = World(timeout: .milliseconds(500))
        world.stateOverride = "forged"
        await #expect(throws: PlanSignInError.timedOut) { try await world.signIn.signIn() }
        #expect(world.callbackStatuses == [404])
        #expect(world.server.exchanges.isEmpty)
    }

    @Test func closedBrowserAndBrokenStoreFail() async throws {
        let world = World()
        world.browserOpens = false
        await #expect(throws: PlanSignInError.browserUnavailable) { try await world.signIn.signIn() }
        world.store.broken = true
        await #expect(throws: PlanSignInError.storage) { try await world.signIn.signIn() }
        #expect(!world.signIn.registered)
        #expect(throws: PlanSignInError.storage) { try world.signIn.forgetRegistration() }
        #expect(world.authorizations.count == 1)
    }

    @Test(arguments: [true, false])
    func cancellationStopsWaiting(byDisconnect: Bool) async throws {
        let world = World()
        world.browserResponds = false
        let task = Task { try await world.signIn.signIn() }
        while world.authorizations.isEmpty { await Task.yield() }
        await #expect(throws: PlanSignInError.alreadyInProgress) { try await world.signIn.signIn() }
        if byDisconnect { try world.signIn.disconnect() } else { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!world.signIn.registered)
    }

    @Test func disconnectDuringExchangeSavesNothing() async throws {
        let world = World()
        world.server.onExchange = { await MainActor.run { try? world.signIn.disconnect() } }
        await #expect(throws: CancellationError.self) { try await world.signIn.signIn() }
        #expect(!world.signIn.registered)
        #expect(world.store.items.keys.map(\.rawValue) == ["host-id"])
    }
}

@Suite struct IDTokenValidatorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func validate(
        _ changes: [String: Any?] = [:], header: [String: Any] = [:],
        jwks: Data = SigningKey.shared.jwks, tamper: (String) -> String = { $0 }
    ) throws -> String {
        var claims: [String: Any] = [
            "iss": "https://auth.openai.com", "sub": "user", "aud": "client", "nonce": "nonce",
            "iat": now.timeIntervalSince1970, "exp": now.timeIntervalSince1970 + 3600,
        ]
        for (name, value) in changes { claims[name] = value }
        let token = tamper(SigningKey.shared.sign(claims, header: header))
        return try IDTokenValidator(clientID: "client", nonce: "nonce", accessToken: "access", now: now)
            .subject(of: token, jwks: jwks)
    }

    @Test func acceptsValidToken() throws {
        #expect(try validate() == "user")
        #expect(try validate(["aud": ["client"], "azp": "client"]) == "user")
        #expect(try validate(["at_hash": SHA256Text.accessTokenHash("access")]) == "user")
    }

    @Test func rejectsWrongClaims() {
        let time = now.timeIntervalSince1970
        let bad: [[String: Any?]] = [
            ["iss": "https://auth.openai.com/"], ["iss": nil], ["sub": ""], ["sub": nil],
            ["aud": "other"], ["aud": ["client", "other"]], ["aud": nil], ["azp": "other"],
            ["nonce": "other"], ["nonce": nil], ["exp": time], ["exp": nil], ["exp": "9999999999"],
            ["iat": time + 120], ["iat": nil], ["nbf": time + 120], ["at_hash": "wrong"],
        ]
        for changes in bad {
            #expect(throws: PlanSignInError.invalidIdentity, "\(changes)") { try validate(changes) }
        }
    }

    @Test func rejectsBadSignaturesAndHeaders() {
        let headers: [[String: Any]] = [
            ["alg": "none"], ["alg": "HS256"], ["kid": "unknown"], ["crit": ["x"], "x": 1],
        ]
        for header in headers {
            #expect(throws: PlanSignInError.invalidIdentity, "\(header)") { try validate(header: header) }
        }
        #expect(throws: PlanSignInError.invalidIdentity) {
            try validate { token in
                var parts = token.split(separator: ".").map(String.init)
                parts[1] = Data(#"{"sub":"attacker"}"#.utf8).base64URL
                return parts.joined(separator: ".")
            }
        }
        #expect(throws: PlanSignInError.invalidIdentity) {
            try validate { $0.split(separator: ".").prefix(2).joined(separator: ".") + "." }
        }
        #expect(throws: PlanSignInError.invalidIdentity) { try validate(jwks: SigningKey().jwks) }
        #expect(throws: PlanSignInError.invalidIdentity) { try validate(jwks: Data("{}".utf8)) }
    }
}

@Suite struct CallbackTests {
    @Test func interpretsOnlyThisAttempt() throws {
        let secrets = try AttemptSecrets()
        let state = "state=\(secrets.state)"
        #expect(secrets.interpret(query: "\(state)&code=a%2Bb+c&client_id=x") == .code("a+b c", clientID: "x"))
        #expect(secrets.interpret(query: "code=a") == nil)
        #expect(secrets.interpret(query: "\(state)&\(state)&code=a") == nil)
        #expect(secrets.interpret(query: "\(state)&code=a&code=b") == .invalid)
        #expect(secrets.interpret(query: "\(state)&error=server_error&code=a") == .failed(.serverError))
        #expect(secrets.interpret(query: "\(state)&code=") == .invalid)
        #expect(secrets.interpret(query: "\(state)&code=a&iss=https%3A%2F%2Fevil.example") == .invalid)
        #expect(secrets.interpret(query: "\(state)&code=a&iss=https%3A%2F%2Fauth.openai.com") == .code("a", clientID: nil))
    }

    @Test func callbackRequestMustMatchPathMethodAndHost() {
        func query(_ start: String, _ headers: String) -> String? {
            LoopbackReceiver.callbackQuery(Data("\(start)\r\n\(headers)\r\n\r\n".utf8), port: 5000)
        }
        let good = "GET /auth/callback?a=b HTTP/1.1"
        #expect(query(good, "Host: 127.0.0.1:5000") == "a=b")
        #expect(query(good, "Host: localhost:5000") == nil)
        #expect(query(good, "Host: evil.example:5000") == nil)
        #expect(query(good, "Host: 127.0.0.1:5000\r\nHost: evil.example") == nil)
        #expect(query(good, "Accept: */*") == nil)
        #expect(query("POST /auth/callback?a=b HTTP/1.1", "Host: 127.0.0.1:5000") == nil)
        #expect(query("GET /callback?a=b HTTP/1.1", "Host: 127.0.0.1:5000") == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct RenewalTests {
    private func renewable() async throws -> World {
        let world = World()
        world.server.refreshToken = "renewal-1"
        _ = try await world.signIn.signIn()
        #expect(world.signIn.renewable)
        world.server.refreshToken = "renewal-2"
        world.server.accessToken = "second-access-token"
        return world
    }

    @Test func renewalReplacesBothTokensWithoutTheBrowser() async throws {
        let world = try await renewable()
        #expect(try await world.signIn.renew() == "second-access-token")
        #expect(world.authorizations.count == 1)
        #expect(world.server.exchanges.last == ["grant_type": "refresh_token", "client_id": World.clientID,
                                                "refresh_token": "renewal-1", "resource": OpenAI.resource])
        #expect(world.store.items[.renewal] == Data("renewal-2".utf8))
    }

    @Test func aRenewalMayLeaveOutIdentityAndPermissions() async throws {
        let world = try await renewable()
        world.server.omitsIDToken = true
        world.server.scope = nil
        world.server.refreshToken = nil
        #expect(try await world.signIn.renew() == "second-access-token")
        #expect(world.store.items[.renewal] == Data("renewal-1".utf8))
    }

    @Test(arguments: ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                      "refresh_token_invalidated", "refresh_token_reused"], [true, false])
    func anUnusableRenewalAsksForANewSignIn(code: String, nested: Bool) async throws {
        let world = try await renewable()
        world.server.tokenStatus = 400
        if nested { world.server.deniedCode = code } else { world.server.deniedWith = code }
        #expect(try await world.signIn.renew() == nil)
        #expect(!world.signIn.renewable)
        #expect(world.signIn.registered)
    }

    @Test(arguments: [(429, PlanSignInError.rateLimited), (500, .serverError), (503, .temporarilyUnavailable)])
    func aTemporaryFailureKeepsTheRenewal(status: Int, error: PlanSignInError) async throws {
        let world = try await renewable()
        world.server.tokenStatus = status
        world.server.deniedWith = "server_error"
        await #expect(throws: error) { try await world.signIn.renew() }
        #expect(world.store.items[.renewal] == Data("renewal-1".utf8))
    }

    @Test func aRenewalForAnotherAccountOrWithoutPlanUseIsDropped() async throws {
        let other = try await renewable()
        other.server.claims["sub"] = "someone-else"
        #expect(try await other.signIn.renew() == nil)
        #expect(!other.signIn.renewable)

        let limited = try await renewable()
        limited.server.scope = "openid profile"
        #expect(try await limited.signIn.renew() == nil)
        #expect(!limited.signIn.renewable)
    }

    @Test func anotherCopysNewerRenewalIsUsed() async throws {
        let world = try await renewable()
        world.server.used = ["renewal-1"]
        let store = world.store
        world.server.onExchange = { if store.items[.renewal] == Data("renewal-1".utf8) { try? store.write(Data("newer".utf8), .renewal) } }
        #expect(try await world.signIn.renew() == "second-access-token")
        #expect(world.server.exchanges.suffix(2).map { $0["refresh_token"] } == ["renewal-1", "newer"])
        #expect(world.store.items[.renewal] == Data("renewal-2".utf8))
    }

    @Test func aRefusedRenewalIsTriedOnlyOnce() async throws {
        let world = try await renewable()
        world.server.used = ["renewal-1", "newer"]
        let store = world.store
        world.server.onExchange = { try? store.write(Data("newer".utf8), .renewal) }
        #expect(try await world.signIn.renew() == nil)
        #expect(world.server.exchanges.count == 3)
        #expect(!world.signIn.renewable)
    }

    @Test func aRenewalTheKeychainRefusedIsNotLost() async throws {
        let world = try await renewable()
        world.store.refusesWrites = true
        #expect(try await world.signIn.renew() == "second-access-token")
        #expect(world.signIn.hasUnsavedRenewal && world.signIn.renewable)
        #expect(world.store.items[.renewal] == Data("renewal-1".utf8))
        // The old token is spent, so the next renewal must use the one in memory.
        world.server.used = ["renewal-1"]
        world.server.refreshToken = "renewal-3"
        #expect(try await world.signIn.renew() == "second-access-token")
        #expect(world.server.exchanges.last?["refresh_token"] == "renewal-2")
        world.store.refusesWrites = false
        await world.signIn.saveRenewal()
        #expect(!world.signIn.hasUnsavedRenewal)
        #expect(world.store.items[.renewal] == Data("renewal-3".utf8))
    }

    @Test func theKeychainIsReadOncePerLaunchAndNeverOnTheMainThread() async throws {
        let world = try await renewable()
        let next = world.relaunched(), before = world.store.reads.count
        for _ in 0..<3 { #expect(try await next.renew() == "second-access-token") }
        let reads = world.store.reads.dropFirst(before)
        #expect(reads.map(\.item) == [.registration, .renewal])
        #expect(world.store.reads.allSatisfy { !$0.onMain })
    }

    @Test func aBrokenKeychainDoesNotMeanSignedOut() async throws {
        let world = try await renewable()
        let next = world.relaunched()
        world.store.broken = true
        #expect(next.renewable)
        await #expect(throws: PlanSignInError.storage) { try await next.renew() }
        world.store.broken = false
        #expect(try await next.renew() == "second-access-token")
    }

    @Test func aRefusedKeychainPromptIsReportedAndDeletesNothing() async throws {
        let world = try await renewable()
        let next = world.relaunched()
        world.store.declined = true
        await #expect(throws: PlanSignInError.storageDeclined) { try await next.renew() }
        #expect(world.store.items[.renewal] == Data("renewal-1".utf8))
    }

    @Test func signingOutWhileTheKeychainIsReadSendsNothing() async throws {
        let world = try await renewable()
        let next = world.relaunched(), sent = world.server.exchanges.count
        let renewed = Task { try await next.renew() }
        await Task.yield()
        try next.disconnect()
        await #expect(throws: CancellationError.self) { try await renewed.value }
        #expect(world.server.exchanges.count == sent && !next.renewable)
    }

    @Test func signingOutDropsAnUnsavedRenewal() async throws {
        let world = try await renewable()
        world.store.refusesWrites = true
        _ = try await world.signIn.renew()
        try world.signIn.disconnect()
        #expect(!world.signIn.hasUnsavedRenewal && !world.signIn.renewable)
    }

    @Test func aFailedSignInKeepsTheEarlierRenewal() async throws {
        let world = try await renewable()
        world.extraQuery = "error=access_denied"
        await #expect(throws: PlanSignInError.declined) { try await world.signIn.signIn() }
        #expect(world.store.items[.renewal] == Data("renewal-1".utf8))
        #expect(try await world.signIn.renew() == "second-access-token")
    }

    @Test func signingOutDuringARenewalWins() async throws {
        let world = try await renewable()
        world.server.onExchange = { [signIn = world.signIn!] in try? await signIn.disconnect() }
        await #expect(throws: CancellationError.self) { try await world.signIn.renew() }
        #expect(world.store.items[.renewal] == nil)
        #expect(world.signIn.expiresAt == nil)
    }

    @Test func nothingToRenewSendsNothing() async throws {
        let world = World()
        _ = try await world.signIn.signIn()
        #expect(!world.signIn.renewable)
        #expect(try await world.signIn.renew() == nil)
        #expect(world.server.exchanges.count == 1)
    }

    @Test func signInWithoutPlanUseSavesNoRenewal() async throws {
        let world = World()
        world.server.refreshToken = "renewal-1"
        world.server.scope = "openid profile email offline_access"
        await #expect(throws: PlanSignInError.planNotGranted) { try await world.signIn.signIn() }
        #expect(!world.signIn.renewable)
        // Taking the permission back later also ends the earlier sign-in.
        let earlier = try await renewable()
        earlier.server.scope = "openid profile email offline_access"
        await #expect(throws: PlanSignInError.planNotGranted) { try await earlier.signIn.signIn() }
        #expect(!earlier.signIn.renewable)
    }

    @Test func aRegistrationForFewerPermissionsIsReplacedOnlyAfterSuccess() async throws {
        let world = World()
        let old = Data(#"{"clientID":"oaiapp_old","subject":"old-subject","planGranted":true}"#.utf8)
        try world.store.write(old, .registration)
        world.extraQuery = "error=access_denied"
        await #expect(throws: PlanSignInError.declined) { try await world.signIn.signIn() }
        #expect(world.authorizations[0]["client_id"] == "dynamic_agent_client")
        #expect(world.store.items[.registration] == old)

        world.extraQuery = "code=synthetic-code"
        _ = try await world.signIn.signIn()
        #expect(world.authorizations[1]["client_id"] == "dynamic_agent_client")
        world.issuedClientID = nil
        _ = try await world.signIn.signIn()
        #expect(world.authorizations[2]["client_id"] == World.clientID)
    }
}
