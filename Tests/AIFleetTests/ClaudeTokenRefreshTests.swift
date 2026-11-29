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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(ClaudeTokenRefresh.isDead("refresh-1", defaults: reopened))
        XCTAssertFalse(ClaudeTokenRefresh.isDead("refresh-2", defaults: reopened))
        XCTAssertFalse((reopened.stringArray(forKey: ClaudeTokenRefresh.deadTokensKey) ?? []).contains("refresh-1"),
                       "Only fingerprints are stored")
    }

    func testRenewalUsesTheStoreTheQuotaReaderUsed() {
        let profile = ClaudeProfile(id: "p", name: "p", configDirectory: "/tmp/fleet-profile")
        XCTAssertNil(ClaudeTokenRefresh.Store.of(profile, source: .file)?.keychainService)
        XCTAssertEqual(ClaudeTokenRefresh.Store.of(profile, source: .keychain)?.keychainService, profile.keychainService)
        XCTAssertNil(ClaudeTokenRefresh.Store.of(profile, source: nil))
    }
}
