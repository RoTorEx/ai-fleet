import XCTest
@testable import AIFleet

final class AccountSignOutAlertsTests: XCTestCase {
    private func tracker() throws -> AccountSignOutAlerts {
        let suite = TestDefaults.suite("account-sign-out")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock {
            TestDefaults.remove(suite, from: defaults)
            try FileManager.default.removeItem(at: home)
        }
        return AccountSignOutAlerts(defaults: defaults, home: home)
    }

    private func status(_ auth: ProviderStatus.Authentication, failure: ProviderStatus.QuotaFailure? = nil) -> ProviderStatus {
        ProviderStatus(id: "claude", name: "Claude", state: .offline, detail: "Fixture", lastUpdated: nil,
                       authentication: auth, quotaFailure: failure)
    }

    func testOnlyConfirmedLossOfAnObservedLoginNotifiesAcrossRestartAndRearmsAfterSignIn() throws {
        let original = try tracker()
        let scope = AccountLoginScope(provider: "claude")
        let signedIn = status(.signedIn)
        let signedOut = status(.signInRequired)
        XCTAssertNil(original.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()))
        XCTAssertNil(original.observe(signedIn, scope: scope, accountID: "alpha", polledAt: Date()))
        XCTAssertNil(original.observe(signedIn, scope: scope, accountID: "beta", polledAt: Date()))
        for inconclusive in [status(.unknown, failure: .network), status(.signedIn, failure: .rateLimited),
                             status(.signInRequired, failure: .credentialsExpired), status(.accessDenied), status(.notInstalled)] {
            XCTAssertNil(original.observe(inconclusive, scope: scope, accountID: "beta", polledAt: Date()))
        }
        let restarted = AccountSignOutAlerts(defaults: original.defaults, home: original.home)
        XCTAssertEqual(restarted.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()), .init(accountID: "beta"))
        XCTAssertNil(restarted.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()))
        XCTAssertNil(restarted.observe(signedIn, scope: scope, accountID: "beta", polledAt: Date()))
        XCTAssertEqual(restarted.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()), .init(accountID: "beta"))
    }

    func testExplicitSignOutSuppressesOnlyThatCredentialSource() throws {
        let monitor = try tracker()
        let native = AccountLoginScope(provider: "claude")
        let privateLogin = AccountLoginScope(provider: "claude", directory: "/fixture/private")
        XCTAssertNil(monitor.observe(status(.signedIn), scope: native, accountID: "native", polledAt: Date()))
        XCTAssertNil(monitor.observe(status(.signedIn), scope: privateLogin, accountID: "saved", polledAt: Date()))
        monitor.suppress(privateLogin)
        XCTAssertNil(monitor.observe(status(.signInRequired), scope: privateLogin, accountID: nil, polledAt: Date()))
        XCTAssertEqual(monitor.observe(status(.signInRequired), scope: native, accountID: nil, polledAt: Date()), .init(accountID: "native"))
    }

    func testTerminalIntentSurvivesAnOlderPollAndIsConsumedOnce() throws {
        let monitor = try tracker()
        let scope = AccountLoginScope(provider: "claude", directory: "/fixture/private")
        let signedIn = status(.signedIn)
        let signedOut = status(.signInRequired)
        XCTAssertNil(monitor.observe(signedIn, scope: scope, accountID: "saved", polledAt: Date()))
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/sleep")
        command.arguments = ["15"]
        try command.run()
        defer { if command.isRunning { command.terminate(); command.waitUntilExit() } }
        TerminalSignOutIntent.record(for: scope, home: monitor.home, pid: command.processIdentifier)
        let intent = try XCTUnwrap(TerminalSignOutIntent.read(for: scope, home: monitor.home))
        XCTAssertNil(monitor.observe(signedOut, scope: scope, accountID: nil, polledAt: intent.date.addingTimeInterval(-1)))
        XCTAssertNil(monitor.observe(signedIn, scope: scope, accountID: "saved", polledAt: Date()))
        XCTAssertNil(monitor.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()))
        command.terminate()
        command.waitUntilExit()
        XCTAssertNil(monitor.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()))
        XCTAssertNil(monitor.observe(signedIn, scope: scope, accountID: "saved", polledAt: Date()))
        XCTAssertEqual(monitor.observe(signedOut, scope: scope, accountID: nil, polledAt: Date()), .init(accountID: "saved"))
    }
}
