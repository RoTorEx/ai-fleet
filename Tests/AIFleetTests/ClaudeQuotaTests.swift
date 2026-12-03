import XCTest
@testable import AIFleet

final class ClaudeQuotaTests: XCTestCase {
    @MainActor
    func testQuotaAuthorizationReusesOnlyTheVerifiedCredentialAndScope() async {
        final class Fixture: @unchecked Sendable {
            private let lock = NSLock()
            private var inspections = 0
            private var token = "initial"
            private var source = ClaudeQuotaCredential.Resolution.Source.file

            var count: Int { lock.withLock { inspections } }
            func change(token: String, source: ClaudeQuotaCredential.Resolution.Source) {
                lock.withLock { self.token = token; self.source = source }
            }
            func inspect() -> ClaudeAuthSnapshot {
                lock.withLock { inspections += 1 }
                return ClaudeAuthSnapshot(auth: .signedIn, authMethod: "claude.ai",
                    account: ProviderAccountIdentity(email: "fixture@example.test", organizationID: "org",
                                                     organizationName: nil, subscriptionType: nil))
            }
            func credential() -> ClaudeQuotaCredential.Resolution {
                lock.withLock { .init(credential: .init(accessToken: token, expiresAt: nil), detail: "", source: source) }
            }
        }
        let fixture = Fixture()
        let memo = ClaudeQuotaAuthorization(inspect: { _, _ in fixture.inspect() }, resolve: { _, _ in fixture.credential() })
        let named = ClaudeProfile(id: "named", name: "Named", configDirectory: "/fixture")
        let now = Date(timeIntervalSince1970: 1_000)
        let executable = URL(fileURLWithPath: "/fixture/claude")
        _ = await memo.check(.current, executable: executable, now: now)
        _ = await memo.check(.current, executable: executable, now: now.addingTimeInterval(60))
        XCTAssertEqual(fixture.count, 1)
        _ = await memo.check(named, executable: executable, now: now.addingTimeInterval(60))
        XCTAssertEqual(fixture.count, 2)
        fixture.change(token: "initial", source: .keychain)
        _ = await memo.check(.current, executable: executable, now: now.addingTimeInterval(120))
        fixture.change(token: "rotated", source: .keychain)
        let (_, resolved) = await memo.check(.current, executable: executable, now: now.addingTimeInterval(180))
        XCTAssertEqual(fixture.count, 4)
        memo.reject(.current, executable: executable, resolution: resolved)
        _ = await memo.check(.current, executable: executable, now: now.addingTimeInterval(240))
        _ = await memo.check(.current, executable: executable, now: now.addingTimeInterval(540))
        XCTAssertEqual(fixture.count, 6)
    }

    func testExpiredCredentialExplainsMissingLimitsWithoutPretendingTheCLIIsSignedOut() {
        let now = Date(timeIntervalSince1970: 100)
        let expired = ClaudeQuotaCredential.decodeResolution(
            Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":99000,"scopes":["user:profile"]}}"#.utf8), now: now)
        XCTAssertNil(expired.credential)
        XCTAssertEqual(expired.detail, "Limits access expired")
        let valid = ClaudeQuotaCredential.decodeResolution(
            Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":101000,"scopes":["user:profile"]}}"#.utf8), now: now)
        XCTAssertNotNil(valid.credential)
        XCTAssertEqual(valid.detail, "")
        XCTAssertNil(ClaudeQuotaCredential.decodeResolution(Data("{}".utf8), now: now).credential)
    }

    func testMainWindowsShowRemainingQuotaAndFractionalResetTimes() throws {
        let status = try ClaudeQuota.decode(Data(#"{"five_hour":{"utilization":24.5,"resets_at":"2026-10-06T19:39:59.920314+00:00"},"seven_day":{"utilization":90,"resets_at":"2026-10-08T14:59:59Z"},"seven_day_sonnet":{"utilization":99}}"#.utf8))
        XCTAssertEqual(status.limitWindows.map(\.remainingPercent), [75.5, 10])
        XCTAssertEqual(status.limitWindows.map(\.label), ["5h", "7d"])
        XCTAssertNotNil(status.limitWindows[0].resetAt)
        XCTAssertNotNil(status.limitWindows[1].resetAt)
        XCTAssertEqual(status.remainingPercent, 10)
        XCTAssertEqual(status.windowLabel, "7d")
        XCTAssertEqual(status.state, .limited)
    }

    func testMissingAndInvalidWindowsNeverBecomeFullQuota() throws {
        let weekly = try ClaudeQuota.decode(Data(#"{"five_hour":null,"seven_day":{"utilization":12.0}}"#.utf8))
        XCTAssertEqual(weekly.limitWindows.map(\.label), ["7d"])
        XCTAssertEqual(weekly.remainingPercent, 88)
        for json in ["{}", #"{"five_hour":{"utilization":null}}"#,
                     #"{"five_hour":{"utilization":-1},"seven_day":{"utilization":101}}"#] {
            let status = try ClaudeQuota.decode(Data(json.utf8))
            XCTAssertNil(status.remainingPercent)
            XCTAssertTrue(status.limitWindows.isEmpty)
        }
        XCTAssertThrowsError(try ClaudeQuota.decode(Data("broken".utf8)))
    }

    func testOAuthRequiresRealTokenAndUsableUsageScope() {
        let now = Date(timeIntervalSince1970: 100)
        for json in ["{}", #"{"mcpOAuth":{}}"#,
                     #"{"claudeAiOauth":{"accessToken":" "}}"#,
                     #"{"claudeAiOauth":{"accessToken":"test-token","expiresAt":99000}}"#,
                     #"{"claudeAiOauth":{"accessToken":"test-token","scopes":["user:inference"]}}"#] {
            XCTAssertNil(ClaudeQuotaCredential.decode(Data(json.utf8), now: now))
        }
        XCTAssertNotNil(ClaudeQuotaCredential.decode(Data(#"{"claudeAiOauth":{"accessToken":"test-token","expiresAt":101000,"scopes":["user:profile"]}}"#.utf8), now: now))
    }

    func testActiveProfileAndAuthMethodPreventDefaultAccountFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = ClaudeAuthSnapshot(auth: .signedIn, authMethod: "claude.ai", configDirectory: directory.path)
        XCTAssertNil(ClaudeQuotaCredential.read(snapshot: snapshot))
        let file = directory.appendingPathComponent(".credentials.json")
        try #"{"claudeAiOauth":{"accessToken":"test-token","scopes":["user:profile"]}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNotNil(ClaudeQuotaCredential.read(snapshot: snapshot))
        XCTAssertNil(ClaudeQuotaCredential.read(snapshot: ClaudeAuthSnapshot(auth: .signedOut,
                         authMethod: "none", configDirectory: directory.path)))
        XCTAssertNil(ClaudeQuotaCredential.read(snapshot: ClaudeAuthSnapshot(auth: .signedIn,
                         authMethod: "api_key", configDirectory: directory.path)))
        let decoded = ClaudeAuthReader.decodeSnapshot(Data(#"{"loggedIn":true,"authMethod":"claude.ai","configDirectory":"/custom/profile"}"#.utf8), exitCode: 0)
        XCTAssertEqual(decoded.configDirectory, "/custom/profile")
        XCTAssertEqual(decoded.authMethod, "claude.ai")
    }

    func testQuotaRequestAndFailureStates() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ClaudeQuotaURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); ClaudeQuotaURLProtocol.handler = nil }
        let credential = ClaudeQuotaCredential(accessToken: "test-token", expiresAt: nil)
        ClaudeQuotaURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/api/oauth/usage")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            XCTAssertNil(request.httpBody)
            return (200, Data(#"{"five_hour":{"utilization":0},"seven_day":{"utilization":15}}"#.utf8))
        }
        let success = await ClaudeQuota.fetch(credential: credential, session: session)
        XCTAssertEqual(success.remainingPercent, 85)
        XCTAssertEqual(success.state, .ok)
        for (code, expected) in [(401, ProviderStatus.State.noKey), (403, .offline), (429, .ok), (500, .offline)] {
            ClaudeQuotaURLProtocol.handler = { _ in (code, Data()) }
            let status = await ClaudeQuota.fetch(credential: credential, session: session)
            XCTAssertEqual(status.state, expected)
            XCTAssertNil(status.remainingPercent)
        }
        ClaudeQuotaURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await ClaudeQuota.fetch(credential: credential, session: session)
        XCTAssertEqual(offline.state, .offline)
        XCTAssertNil(offline.remainingPercent)
    }

    func testOneTimeResetsUseTheGrantBalanceAndKeepModelScope() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = Data(#"""
        {"five_hour":{"utilization":10},"cedar_ember":{"eligible":true,"grants":[
          {"id":"a","resets_left":2,"type":"full","ends_at":"2099-12-10T22:00:00Z"},
          {"id":"a","resets_left":2,"type":"full","ends_at":"2099-12-10T22:00:00Z"},
          {"id":"b","resets_left":1,"type":"full","gives_back_weekly":true,"usable_now":false},
          {"id":"expired","resets_left":1,"ends_at":"2025-01-01T12:00:00Z"},
          {"id":"paused","resets_left":1,"paused":true},
          {"id":"future","resets_left":1,"starts_at":"2099-01-01T12:00:00Z"},
          {"id":"spent","resets_left":0}
        ]}}
        """#.utf8)
        let status = try ClaudeQuota.decode(data, now: now)
        let profileStatus = ClaudeProfile.current.status(from: status, account: nil)
        let credits = try XCTUnwrap(ProviderConnection.global("claude").status(from: profileStatus).resetCredits)
        XCTAssertEqual(credits.availableCount, 3)
        XCTAssertEqual(credits.grants.map(\.kind), [.full, .fable])
        XCTAssertEqual(credits.expirations, [ISO8601DateFormatter().date(from: "2099-12-10T22:00:00Z")!])
        XCTAssertEqual(status.remainingPercent, 90)
        XCTAssertFalse(credits.hasAllExpirations)
        XCTAssertEqual(ResetCreditText(credits, now: now).count, "3")
        XCTAssertTrue(ResetCreditText(credits, now: now).hint.contains("Fable reset"))
        XCTAssertTrue(ResetCreditText(credits, now: now).hint.contains("2 × Full reset"))
        XCTAssertNil(status.withAuthentication(.signInRequired).resetCredits)
        XCTAssertNil(status.withQuotaNotice("Last known").resetCredits)

        for inventory in [#"null"#, #"{"eligible":false,"grants":[]}"#, #"{"eligible":true,"grants":null}"#, #"{"eligible":true,"grants":[{"id":"bad","resets_left":-1}]}"#] {
            let result = try ClaudeQuota.decode(Data("{\"five_hour\":{\"utilization\":10},\"cedar_ember\":\(inventory)}".utf8), now: now)
            XCTAssertNil(result.resetCredits)
            XCTAssertEqual(result.remainingPercent, 90)
        }
        let empty = try ClaudeQuota.decode(Data(#"{"cedar_ember":{"eligible":true,"grants":[]}}"#.utf8), now: now)
        XCTAssertEqual(empty.resetCredits?.availableCount, 0)
    }

    func testResetRequestFallsBackForUnsupportedClientsButHonorsRateLimits() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ClaudeQuotaURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); ClaudeQuotaURLProtocol.handler = nil }
        let credential = ClaudeQuotaCredential(accessToken: "fixture-token", expiresAt: nil)
        ClaudeQuotaURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
            if request.url?.query == "cedar_ember=1" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "claude-cli/2.1.335 (external, cli)")
                return (403, Data())
            }
            XCTAssertNil(request.url?.query)
            return (200, Data(#"{"five_hour":{"utilization":23}}"#.utf8))
        }
        let fallback = await ClaudeQuota.request(credential: credential, cliVersion: "2.1.335", session: session)
        XCTAssertEqual(fallback.status.remainingPercent, 77)
        XCTAssertNil(fallback.status.resetCredits)

        ClaudeQuotaURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.query, "cedar_ember=1", "HTTP 429 must not retry the quota request")
            return (429, Data())
        }
        let limited = await ClaudeQuota.request(credential: credential, cliVersion: "2.1.335", session: session)
        XCTAssertTrue(limited.rateLimited)
    }

    func testLiveClaudeResetInventoryForSpecifiedOrganization() async throws {
        guard let expected = ProcessInfo.processInfo.environment["FLEET_TEST_LIVE_CLAUDE_RESET_ORG"], !expected.isEmpty else {
            throw XCTSkip("Set FLEET_TEST_LIVE_CLAUDE_RESET_ORG to opt in.")
        }
        let profile = ClaudeProfile.current
        let executable = ProviderCatalog.executableURL(for: ProviderCatalog.claude)
        let snapshot = ClaudeAuthReader(executableURL: executable, environment: profile.environment()).readSnapshot()
        guard snapshot.auth == .signedIn,
              snapshot.account?.organizationName?.localizedCaseInsensitiveContains(expected) == true else {
            XCTFail("The native CLI login did not match the specified organization. No usage request was made.")
            return
        }
        let credential = try XCTUnwrap(ClaudeQuotaCredential.read(snapshot: snapshot, profile: profile))
        let version = await ClaudeQuota.installedVersion(executable)
        let response = await ClaudeQuota.request(credential: credential, cliVersion: try XCTUnwrap(version))
        try XCTSkipIf(response.rateLimited, "Claude paused usage requests.")
        let inventory = try XCTUnwrap(response.status.resetCredits, "Claude did not report reset inventory for this client.")
        print("Claude reported \(inventory.availableCount) one-time resets with \(inventory.grants.count) grants.")
    }

    func testRetryAfterAcceptsDelayOrHTTPDateAndRejectsInvalidValues() throws {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(QuotaFetchResult.retryDate("600", now: now), now.addingTimeInterval(600))
        XCTAssertEqual(QuotaFetchResult.retryDate("0", now: now), now)
        XCTAssertEqual(QuotaFetchResult.retryDate("Tue, 06 Oct 2026 16:00:00 GMT", now: now), Date(timeIntervalSince1970: 1791302400))
        for value in ["bad", "-1", "nan", "inf"] { XCTAssertNil(QuotaFetchResult.retryDate(value, now: now)) }
    }

    func testFableDoesNotDriveTheAccountStatusOrLowestQuotaMark() throws {
        func row(_ status: ProviderStatus) -> MenuAccountConnection {
            let connection = ProviderConnection.global(status.providerID)
            let account = FleetAccount(id: status.providerID, badgeIndex: 0, name: status.name, email: "", connections: [connection])
            return MenuAccountConnection(account: account, connection: connection, status: status,
                                         isSelected: true, isCurrentCLI: true)
        }
        let codex = row(ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Current",
                                      lastUpdated: Date(), remainingPercent: 20))
        for used: Double in [91.5, 100] {
            let payload = #"{"five_hour":{"utilization":2},"seven_day":{"utilization":74},"limits":[{"kind":"weekly_scoped","percent":\#(used),"scope":{"model":{"display_name":"Fable"}}}]}"#
            let status = try ClaudeQuota.decode(Data(payload.utf8))
            XCTAssertEqual(status.limitWindows.map(\.label), ["5h", "7d", "7d (Fable)"])
            XCTAssertEqual(status.limitWindows.map(\.remainingPercent), [98, 26, 100 - used])
            XCTAssertEqual(status.remainingPercent, 26)
            XCTAssertEqual(status.windowLabel, "7d")
            XCTAssertEqual(status.state, .ok)
            XCTAssertEqual(status.quotaState, .available)

            let claude = row(status)
            let lowest = lowestCurrentQuotaConnectionID(in: [claude, codex])
            XCTAssertEqual(menuConnectionMark(claude, lowestID: lowest), "→")
            XCTAssertEqual(menuConnectionMark(codex, lowestID: lowest), "↓")
        }

        let changedShape = try ClaudeQuota.decode(Data(#"{"seven_day":{"utilization":49},"limits":"unexpected"}"#.utf8))
        XCTAssertEqual(changedShape.limitWindows.map(\.label), ["7d"])
    }

    func testScopedLimitRemainsVisibleWithoutAccountQuota() throws {
        let status = try ClaudeQuota.decode(Data(#"{"limits":[{"kind":"weekly_scoped","percent":100,"scope":{"model":{"display_name":"Fable"}}}]}"#.utf8))
        XCTAssertNil(status.remainingPercent)
        XCTAssertFalse(status.hasCurrentQuota)
        XCTAssertTrue(status.hasCurrentQuotaMeasurement)
        XCTAssertEqual(status.limitWindows.first?.weeklyModel, "Fable")
        XCTAssertEqual(status.limitWindows.first?.remainingPercent, 0)
    }
}

private final class ClaudeQuotaURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, data) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
