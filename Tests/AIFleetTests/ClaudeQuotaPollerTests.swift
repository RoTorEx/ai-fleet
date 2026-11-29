import XCTest
@testable import AIFleet

final class ClaudeQuotaPollerTests: XCTestCase {
    func testExhaustedAccountsKeepTwentyMinuteScheduleAfterRestartAndResetTime() async throws {
        let suite = "quota-schedule-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1000)
        let providers = [ProviderCatalog.claude, ProviderCatalog.codex, ProviderCatalog.kimi,
                         ProviderCatalog.gemini, ProviderCatalog.antigravity, ProviderCatalog.glm]
        for provider in providers {
            let poller = QuotaRequestPoller(defaults: defaults, provider: provider)
            let zero = ProviderStatus(id: provider.id, name: provider.name, state: .limited,
                                      detail: "0% left", lastUpdated: start, remainingPercent: 0,
                                      resetAt: start.addingTimeInterval(60))
            let recoveredAt = start.addingTimeInterval(1200)
            let recovered = ProviderStatus(id: provider.id, name: provider.name, state: .ok,
                                           detail: "100% left", lastUpdated: recoveredAt, remainingPercent: 100)
            _ = await poller.status(key: "exhausted", now: start) { .init(status: zero) }
            let restarted = QuotaRequestPoller(defaults: defaults, provider: provider)
            let cached = await restarted.status(key: "exhausted", now: recoveredAt.addingTimeInterval(-1)) {
                XCTFail("Early automatic request to \(provider.name)")
                return .init(status: recovered)
            }
            XCTAssertEqual(cached, zero)
            let fresh = await restarted.status(key: "exhausted", now: recoveredAt) { .init(status: recovered) }
            XCTAssertEqual(fresh, recovered)
            let ordinary = await restarted.status(key: "exhausted", now: recoveredAt.addingTimeInterval(300)) { .init(status: zero) }
            XCTAssertEqual(ordinary, zero)
        }
    }

    func testManualRefreshBypassesNormalAndExhaustedCadenceButHonorsServerCooldown() async throws {
        let suite = "manual-quota-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude)
        let start = Date(timeIntervalSince1970: 1000)
        let zero = try ClaudeQuota.decode(Data(#"{"seven_day":{"utilization":100}}"#.utf8), now: start)
        let healthy = try ClaudeQuota.decode(Data(#"{"seven_day":{"utilization":25}}"#.utf8), now: start.addingTimeInterval(60))
        _ = await poller.status(key: "work", now: start) { .init(status: zero) }
        let firstClick = UUID()
        let afterReset = await poller.status(key: "work", now: start.addingTimeInterval(60), manualRequestID: firstClick) {
            .init(status: healthy)
        }
        XCTAssertEqual(afterReset, healthy)
        let sharedClick = await poller.status(key: "work", now: start.addingTimeInterval(75), manualRequestID: firstClick) {
            XCTFail("Another view of the same login must join this refresh")
            return .init(status: zero)
        }
        XCTAssertEqual(sharedClick, healthy)
        let serverRetryAt = start.addingTimeInterval(900)
        let paused = await poller.status(key: "work", now: start.addingTimeInterval(90), manualRequestID: UUID()) {
            .init(status: ClaudeQuota.unavailable("429"), rateLimited: true, retryAt: serverRetryAt)
        }
        XCTAssertEqual(paused.quotaState, .stale)
        let restarted = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude)
        let stillPaused = await restarted.status(key: "work", now: serverRetryAt.addingTimeInterval(-1), manualRequestID: UUID()) {
            XCTFail("Manual refresh must honor Retry-After even after restart")
            return .init(status: healthy)
        }
        XCTAssertEqual(stillPaused, paused)
        let fresh = await restarted.status(key: "work", now: serverRetryAt, manualRequestID: UUID()) { .init(status: healthy) }
        XCTAssertEqual(fresh, healthy)
    }

    func testCodexCoalescesNearbyReadsAndBacksOffOnlyTheLimitedCredential() async throws {
        let suite = "codex-poller-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.codex,
                                        reuseInterval: QuotaRequestPoller.codexReuseInterval)
        let start = Date(timeIntervalSince1970: 1000)
        let good = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Fixture", lastUpdated: start,
            remainingPercent: 75, limitWindows: [ProviderLimitWindow(id: "primary", label: "7d", remainingPercent: 75, resetAt: nil)])
        let ok = QuotaFetchResult(status: good)
        _ = await poller.status(key: "native-or-saved", now: start) { ok }
        let reused = await poller.status(key: "native-or-saved", now: start.addingTimeInterval(5)) {
            XCTFail("A second reader must reuse the same credential's recent measurement")
            return ok
        }
        XCTAssertEqual(reused.lastUpdated, start)
        let limited = QuotaFetchResult(status: good, rateLimited: true, retryAt: start.addingTimeInterval(900))
        let stale = await poller.status(key: "native-or-saved", now: start.addingTimeInterval(20)) { limited }
        XCTAssertEqual(stale.quotaState, .stale)
        XCTAssertEqual(stale.quotaFailure, .rateLimited)
        XCTAssertEqual(stale.lastUpdated, start)
        let other = await poller.status(key: "other-credential", now: start.addingTimeInterval(21)) { ok }
        XCTAssertTrue(other.hasCurrentQuotaMeasurement)
        let paused = await poller.status(key: "native-or-saved", now: start.addingTimeInterval(899)) {
            XCTFail("The server's later retry deadline must be respected")
            return ok
        }
        XCTAssertEqual(paused, stale)
    }

    func testRepeatedMenuRefreshesUseCacheAndCooldownKeepsLastGoodMeasurement() async throws {
        let suite = "claude-poller-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude, reuseInterval: 300)
        let counts = RequestCount()
        let start = Date(timeIntervalSince1970: 1000)
        let good = try ClaudeQuota.decode(Data(#"{"five_hour":{"utilization":25}}"#.utf8), now: start)
        let first = await poller.status(key: "work", now: start) { await counts.increment(); return ClaudeQuota.Result(status: good) }
        let second = await poller.status(key: "work", now: start.addingTimeInterval(60)) {
            await counts.increment(); return ClaudeQuota.Result(status: ClaudeQuota.unavailable("Should not request"))
        }
        XCTAssertEqual(first, second)
        let rateLimit = ClaudeQuota.Result(status: ClaudeQuota.unavailable("429"), rateLimited: true, retryAt: start.addingTimeInterval(300))
        let paused = await poller.status(key: "work", now: start.addingTimeInterval(300)) { await counts.increment(); return rateLimit }
        XCTAssertEqual(paused.remainingPercent, 75)
        XCTAssertEqual(paused.lastUpdated, start)
        XCTAssertEqual(paused.state, .ok)
        XCTAssertNotNil(paused.quotaNotice)
        let cooldown = await poller.status(key: "work", now: start.addingTimeInterval(301)) {
            await counts.increment(); return ClaudeQuota.Result(status: good)
        }
        XCTAssertEqual(cooldown, paused)
        let count = await counts.value
        XCTAssertEqual(count, 2)
        let recovered = await poller.status(key: "work", now: start.addingTimeInterval(600)) {
            await counts.increment(); return ClaudeQuota.Result(status: good)
        }
        XCTAssertNil(recovered.quotaNotice)
    }

    func testBackoffDoublesSurvivesRestartAndHonorsLongServerDelay() async throws {
        let suite = "claude-poller-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude, reuseInterval: 300)
        let counts = RequestCount()
        let start = Date(timeIntervalSince1970: 1000)
        let rateLimit = ClaudeQuota.Result(status: ClaudeQuota.unavailable("429"), rateLimited: true)
        let empty = await poller.status(key: "work", now: start) { await counts.increment(); return rateLimit }
        XCTAssertNil(empty.remainingPercent)
        XCTAssertEqual(empty.state, .ok)
        XCTAssertNotNil(empty.quotaNotice)
        let restarted = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude, reuseInterval: 300)
        _ = await restarted.status(key: "work", now: start.addingTimeInterval(60)) { await counts.increment(); return rateLimit }
        _ = await restarted.status(key: "work", now: start.addingTimeInterval(300)) { await counts.increment(); return rateLimit }
        _ = await restarted.status(key: "work", now: start.addingTimeInterval(899)) { await counts.increment(); return rateLimit }
        let count = await counts.value
        XCTAssertEqual(count, 2)
        let later = ClaudeQuota.Result(status: ClaudeQuota.unavailable("429"), rateLimited: true,
                                      retryAt: start.addingTimeInterval(10_000))
        _ = await restarted.status(key: "work", now: start.addingTimeInterval(900)) { await counts.increment(); return later }
        _ = await restarted.status(key: "work", now: start.addingTimeInterval(9999)) { await counts.increment(); return rateLimit }
        let delayed = await counts.value
        XCTAssertEqual(delayed, 3)
        // A different subscription is never delayed by this one's cooldown.
        _ = await restarted.status(key: "other", now: start.addingTimeInterval(1000)) { await counts.increment(); return rateLimit }
        let independent = await counts.value
        XCTAssertEqual(independent, 4)

        defaults.set(start.addingTimeInterval(1500).timeIntervalSince1970, forKey: "claude.quota.retry.old.at")
        let updated = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude)
        let legacy = await updated.status(key: "old", now: start, manualRequestID: UUID()) {
            XCTFail("Updates must carry forward an active cooldown saved by the old app")
            return rateLimit
        }
        XCTAssertEqual(legacy.quotaFailureReason, .rateLimited)
    }

    func testConcurrentAndCancelledRefreshesJoinSingleRequest() async throws {
        let suite = "claude-poller-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.claude, reuseInterval: 300)
        let gate = FetchGate()
        let good = try ClaudeQuota.decode(Data(#"{"five_hour":{"utilization":30}}"#.utf8))
        let first = Task { await poller.status(key: "work") { await gate.wait(); return ClaudeQuota.Result(status: good) } }
        await gate.waitUntilStarted()
        first.cancel()
        let second = Task { await poller.status(key: "work") { XCTFail("Duplicate request"); return ClaudeQuota.Result(status: good) } }
        await gate.release()
        let results = await (first.value, second.value)
        XCTAssertEqual(results.0.remainingPercent, 70)
        XCTAssertEqual(results.1, results.0)
    }

    func testAccountOrganizationAndCredentialChangesDoNotReuseCachedQuota() {
        let profile = ClaudeProfile(id: "work", name: "Work", configDirectory: "/work")
        let one = ProviderAccountIdentity(email: "person@example.test", organizationID: "one", organizationName: nil, subscriptionType: "team")
        let two = ProviderAccountIdentity(email: "person@example.test", organizationID: "two", organizationName: nil, subscriptionType: "team")
        let credential = ClaudeQuotaCredential(accessToken: "test-first", expiresAt: nil)
        let key = ClaudeQuota.requestKey(profile: profile, identity: one, credential: credential)
        XCTAssertNotEqual(key, ClaudeQuota.requestKey(profile: profile, identity: two, credential: credential))
        XCTAssertNotEqual(key, ClaudeQuota.requestKey(profile: profile, identity: one, credential: ClaudeQuotaCredential(accessToken: "test-next", expiresAt: nil)))
        XCTAssertFalse(key.contains("test-first"))
        XCTAssertFalse(key.contains("person@example.test"))
    }
}

private actor RequestCount {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor FetchGate {
    private var request: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation { continuation in
            request = continuation
            observer?.resume()
            observer = nil
        }
    }
    func waitUntilStarted() async {
        if request != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func release() {
        request?.resume()
        request = nil
    }
}
