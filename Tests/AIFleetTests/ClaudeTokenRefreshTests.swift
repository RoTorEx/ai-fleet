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

        let release = try XCTUnwrap(ClaudeTokenRefresh.acquireLock(store))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".oauth_refresh.lock").path))
        XCTAssertNil(ClaudeTokenRefresh.acquireLock(store), "A held lock means someone else is renewing")
        release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.legacyLock.path))

        try FileManager.default.createDirectory(at: store.legacyLock, withIntermediateDirectories: false)
        XCTAssertNil(ClaudeTokenRefresh.acquireLock(store), "An older Claude Code holding the legacy lock also blocks")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lock.path), "The half-taken lock is given back")
    }
}
