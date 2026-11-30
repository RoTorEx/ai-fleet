import XCTest
@testable import AIFleet

final class ClaudeTokenRefreshTests: XCTestCase {
    private let stored = Data(#"""
    {"claudeAiOauth":{"accessToken":"old-access","refreshToken":"old-refresh","expiresAt":1000,
    "refreshTokenExpiresAt":5000,"scopes":["user:inference","user:profile"],"subscriptionType":"pro",
    "rateLimitTier":"default","accountUuid":"a","organizationUuid":"o"},"mcpOAuth":{"k":"v"}}
    """#.utf8)

    func testRenewalReplacesTokensAndKeepsEveryOtherField() throws {
        let reply = Data(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":28800,"scope":"user:inference user:profile"}"#.utf8)
        let now = Date(timeIntervalSince1970: 2_000_000)
        let updated = try XCTUnwrap(ClaudeTokenRefresh.updatedCredentials(stored, response: reply, now: now))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        let oauth = try XCTUnwrap(root["claudeAiOauth"] as? [String: Any])
        XCTAssertEqual(oauth["accessToken"] as? String, "new-access")
        XCTAssertEqual(oauth["refreshToken"] as? String, "new-refresh")
        XCTAssertEqual((oauth["expiresAt"] as? NSNumber)?.int64Value, 2_000_000_000 + 28_800_000)
        XCTAssertEqual((oauth["refreshTokenExpiresAt"] as? NSNumber)?.int64Value, 5000)
        XCTAssertEqual(oauth["subscriptionType"] as? String, "pro")
        XCTAssertEqual(oauth["accountUuid"] as? String, "a")
        XCTAssertEqual(root["mcpOAuth"] as? [String: String], ["k": "v"])
        XCTAssertNotNil(ClaudeQuotaCredential.decode(updated, now: now), "Fleet's own reader accepts the renewed item")
    }

    func testRenewalWithoutRotationKeepsTheRefreshTokenAndRejectsBadReplies() throws {
        let reply = Data(#"{"access_token":"new-access","expires_in":3600}"#.utf8)
        let updated = try XCTUnwrap(ClaudeTokenRefresh.updatedCredentials(stored, response: reply, now: Date()))
        XCTAssertEqual(ClaudeTokenRefresh.oauthObject(updated)?["refreshToken"] as? String, "old-refresh")
        XCTAssertNil(ClaudeTokenRefresh.updatedCredentials(stored, response: Data(#"{"expires_in":3600}"#.utf8), now: Date()))
        XCTAssertNil(ClaudeTokenRefresh.updatedCredentials(stored, response: Data(#"{"access_token":"x"}"#.utf8), now: Date()))
    }

    func testRequestMatchesClaudeCodesRefresh() throws {
        let body = try XCTUnwrap(ClaudeTokenRefresh.requestBody(XCTUnwrap(ClaudeTokenRefresh.oauthObject(stored))))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(object, ["grant_type": "refresh_token", "refresh_token": "old-refresh",
                                "client_id": ClaudeTokenRefresh.clientID, "scope": "user:inference user:profile"])
    }

    func testOnlyInvalidGrantRetiresTheRefreshToken() {
        XCTAssertTrue(ClaudeTokenRefresh.isRejection(status: 400, data: Data(#"{"error":"invalid_grant"}"#.utf8)))
        XCTAssertFalse(ClaudeTokenRefresh.isRejection(status: 400, data: Data(#"{"error":"invalid_request"}"#.utf8)))
        XCTAssertFalse(ClaudeTokenRefresh.isRejection(status: 503, data: Data()))
    }

    func testExpiryIncludesAOneMinuteMargin() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(ClaudeTokenRefresh.isExpired(["expiresAt": 1_030_000], now: now))
        XCTAssertFalse(ClaudeTokenRefresh.isExpired(["expiresAt": 1_120_000], now: now))
    }

    func testKeychainSecretTravelsHexEncodedOnStdin() throws {
        let line = try XCTUnwrap(ClaudeTokenRefresh.keychainCommand(account: "alex", service: "Claude Code-credentials-1", secret: Data("{}".utf8)))
        XCTAssertEqual(line, "add-generic-password -U -a \"alex\" -s \"Claude Code-credentials-1\" -X \"7b7d\"\n")
        XCTAssertNil(ClaudeTokenRefresh.keychainCommand(account: "a\"b", service: "s", secret: Data()))
        XCTAssertNil(ClaudeTokenRefresh.keychainCommand(account: "a", service: "s", secret: Data(count: 3000)),
                     "Too long for one interactive line: never fall back to argv")
    }

    func testLockIsSharedWithClaudeCodeAndNeverTakenOver() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ClaudeTokenRefresh.Store(directory: directory, keychainService: nil)

        let lease = try XCTUnwrap(ClaudeTokenRefresh.Lease(store))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".oauth_refresh.lock").path))
        XCTAssertNil(ClaudeTokenRefresh.Lease(store), "A held lock means someone else is renewing")
        XCTAssertTrue(lease.isOwned())
        lease.release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.legacyLock.path))

        try FileManager.default.createDirectory(at: store.legacyLock, withIntermediateDirectories: false)
        XCTAssertNil(ClaudeTokenRefresh.Lease(store), "An older Claude Code holding the legacy lock also blocks")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path), "The half-taken lock is given back")
    }

    func testAReclaimedLockIsNeitherWrittenUnderNorRemoved() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ClaudeTokenRefresh.Store(directory: root, keychainService: nil)
        let lease = try XCTUnwrap(ClaudeTokenRefresh.Lease(store))
        // Claude Code found it stale (say, after a sleep), removed it and took its own.
        try FileManager.default.removeItem(at: store.lock)
        try FileManager.default.createDirectory(at: store.lock, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: store.lock.path)
        XCTAssertFalse(lease.isOwned())
        lease.release()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.lock.path), "Claude Code's lock stays")
    }

    func testUnwritableDestinationsAreFoundBeforeAnyTokenIsSpent() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ClaudeTokenRefresh.Store(directory: directory, keychainService: nil)
        XCTAssertFalse(ClaudeTokenRefresh.canWrite(stored, to: store), "No file to update")
        let elsewhere = root.appendingPathComponent("real.json")
        try stored.write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: store.file, withDestinationURL: elsewhere)
        XCTAssertFalse(ClaudeTokenRefresh.canWrite(stored, to: store), "A redirected file is never written")
        try FileManager.default.removeItem(at: store.file)
        try stored.write(to: store.file)
        XCTAssertTrue(ClaudeTokenRefresh.canWrite(stored, to: store))
        XCTAssertNil(ClaudeTokenRefresh.keychainCommand(account: "a", service: "s",
                                                        secret: Data(count: 1100) + Data(count: ClaudeTokenRefresh.growthAllowance)),
                     "An item that would not fit one line after renewal is refused up front")
    }

    func testRejectedRefreshTokensStayRetiredAcrossRestarts() throws {
        let suite = TestDefaults.suite("claude-token-refresh")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        XCTAssertFalse(ClaudeTokenRefresh.isDead("refresh-1", defaults: defaults))
        ClaudeTokenRefresh.markDead("refresh-1", defaults: defaults)
        ClaudeTokenRefresh.markDead("refresh-2", defaults: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(ClaudeTokenRefresh.isDead("refresh-1", defaults: reopened))
        XCTAssertTrue(ClaudeTokenRefresh.isDead("refresh-2", defaults: reopened), "Each rejection keeps its own key")
        XCTAssertFalse(ClaudeTokenRefresh.isDead("refresh-3", defaults: reopened))
        XCTAssertFalse(reopened.dictionaryRepresentation().keys.contains { $0.contains("refresh-1") }, "Only fingerprints are stored")
    }

    func testKeychainAccountFollowsClaudeCode() {
        XCTAssertEqual(ClaudeTokenRefresh.keychainAccount(user: "alex"), "alex")
        XCTAssertEqual(ClaudeTokenRefresh.keychainAccount(user: "a b"), "claude-code-user")
        XCTAssertEqual(ClaudeTokenRefresh.keychainAccount(user: ""), ClaudeTokenRefresh.keychainAccount(user: NSUserName()))
    }

    private actor Calls {
        var count = 0
        func add() { count += 1 }
    }

    private func expiredStore() throws -> (ClaudeTokenRefresh.Store, URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ClaudeTokenRefresh.Store(directory: directory, keychainService: nil)
        try stored.write(to: store.file)
        return (store, root)
    }

    func testFullRenewalSavesTheReplyAndLeavesNoLock() async throws {
        let (store, root) = try expiredStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = TestDefaults.suite("claude-token-refresh")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let calls = Calls()
        let outcome = await ClaudeTokenRefresh.perform(store, defaults: defaults, now: Date()) { request in
            await calls.add()
            XCTAssertEqual(request.url, ClaudeTokenRefresh.tokenURL)
            let reply = Data(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":28800}"#.utf8)
            return (reply, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertEqual(outcome, .refreshed)
        let count = await calls.count
        XCTAssertEqual(count, 1)
        let saved = try XCTUnwrap(ClaudeTokenRefresh.oauthObject(Data(contentsOf: store.file)))
        XCTAssertEqual(saved["refreshToken"] as? String, "new-refresh")
        XCTAssertEqual(saved["subscriptionType"] as? String, "pro")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.legacyLock.path))
    }

    func testNoTokenIsSpentWhenTheSaveWouldFail() async throws {
        let (store, root) = try expiredStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = TestDefaults.suite("claude-token-refresh")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let calls = Calls()
        // The profile is reached through a link: the writer refuses redirected paths.
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: store.directory)
        let redirected = ClaudeTokenRefresh.Store(directory: linked, keychainService: nil)
        let outcome = await ClaudeTokenRefresh.perform(redirected, defaults: defaults, now: Date()) { _ in
            await calls.add(); return nil
        }
        XCTAssertEqual(outcome, .failed)
        let count = await calls.count
        XCTAssertEqual(count, 0, "Zero token requests when the destination cannot be written")
    }

    func testARejectedTokenIsNeverSentAgain() async throws {
        let (store, root) = try expiredStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = TestDefaults.suite("claude-token-refresh")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let calls = Calls()
        let reject: ClaudeTokenRefresh.Exchange = { request in
            await calls.add()
            return (Data(#"{"error":"invalid_grant"}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }
        let first = await ClaudeTokenRefresh.perform(store, defaults: defaults, now: Date(), exchange: reject)
        let second = await ClaudeTokenRefresh.perform(store, defaults: defaults, now: Date(), exchange: reject)
        XCTAssertEqual([first, second], [.rejected, .rejected])
        let count = await calls.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try Data(contentsOf: store.file), stored, "A rejection leaves the saved login untouched")
    }

    func testAnAbandonedLockIsRecoveredAfterItGoesStale() throws {
        let (store, root) = try expiredStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: store.lock, withIntermediateDirectories: false)
        XCTAssertNil(ClaudeTokenRefresh.Lease(store), "A fresh lock is live")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: store.lock.path)
        let lease = try XCTUnwrap(ClaudeTokenRefresh.Lease(store), "Two minutes without a heartbeat is stale")
        // Claude Code reclaims only the legacy lock; Fleet still removes the one it owns.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: store.legacyLock.path)
        lease.release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.legacyLock.path))
    }

    func testRenewalUsesTheStoreTheQuotaReaderUsed() {
        let profile = ClaudeProfile(id: "p", name: "p", configDirectory: "/tmp/fleet-profile")
        XCTAssertNil(ClaudeTokenRefresh.Store.of(profile, source: .file)?.keychainService)
        XCTAssertEqual(ClaudeTokenRefresh.Store.of(profile, source: .keychain)?.keychainService, profile.keychainService)
        XCTAssertNil(ClaudeTokenRefresh.Store.of(profile, source: nil))
    }
}
