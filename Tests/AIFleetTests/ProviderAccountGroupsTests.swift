import XCTest
@testable import AIFleet

final class ProviderAccountGroupsTests: XCTestCase {
    private func defaults(_ name: String = "folds") throws -> (UserDefaults, () -> Void) {
        let suite = TestDefaults.suite(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, { TestDefaults.remove(suite, from: defaults) })
    }

    func testAccountsComeInBadgeOrderWithTheirProvidersInsideAndUnassignedRowsLast() {
        let list = menuProviderList(ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts))
        XCTAssertEqual(list.accounts.map(\.account.badge), ["α", "β", "γ", "δ"])
        XCTAssertEqual(list.accounts.map(\.account.name), ["Personal", "Work", "Studio", "Lab"])
        XCTAssertEqual(list.accounts[0].rows.map(\.status.name), ["Claude", "Codex", "GLM", "Kimi", "Antigravity"],
                       "Working providers lead by name; the unavailable one sinks inside its own account")
        XCTAssertEqual(list.accounts[2].rows.map(\.status.name), ["Claude", "Qwen"])
        XCTAssertEqual(list.unassigned.map(\.status.name), ["Grok"])
        XCTAssertTrue(list.unassigned.allSatisfy(\.isSetup))
        XCTAssertEqual(list.accounts.flatMap(\.rows).count + list.unassigned.count, 11, "No row is lost or repeated")
    }

    func testAccountIsInUseWhileOneOfItsProvidersIsTheLaunchDefault() {
        let list = menuProviderList(ProviderMenuFixture.rows(ProviderMenuFixture.eightAccounts))
        XCTAssertEqual(list.accounts.filter(\.inUse).map(\.account.name), ["Personal", "Work", "Lab", "Nimbus"],
                       "Nimbus is the Kimi default although that login has expired")
    }

    func testInventedSwitchMovesTheLaunchDefaultInTheFixtureOnly() {
        let seeded = menuProviderList(ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts, idPrefix: "p-"))
        XCTAssertEqual(seeded.accounts.filter(\.inUse).map(\.id), ["p-account-0", "p-account-1", "p-account-3"])
        let switched = menuProviderList(ProviderMenuFixture.rows(
            ProviderMenuFixture.fourAccounts, idPrefix: "p-",
            launch: ["claude": "p-account-2", "codex": "p-account-0", "antigravity": "p-account-0"]))
        XCTAssertEqual(switched.accounts.filter(\.inUse).map(\.id), ["p-account-0", "p-account-2"])
        let claude = switched.accounts[2].rows.first { $0.connection.providerID == "claude" }
        XCTAssertEqual(claude?.isCurrentAccount, true)
    }

    func testHidingSignedOutAccountsDropsThoseRowsAndAccountsLeftEmpty() {
        typealias Fixture = ProviderMenuFixture
        let rows = Fixture.rows([
            ("First", [Fixture.live("claude", [("5h", 50, 1)]), Fixture.dead("qwen", .signInRequired)]),
            ("Second", [Fixture.dead("codex", .signInRequired, current: true)]),
            ("Third", [Fixture.dead("kimi", .credentialsExpired)]),
        ], setup: [])
        XCTAssertEqual(menuProviderList(rows).accounts.map(\.account.badge), ["α", "β", "γ"])
        let hidden = menuProviderList(rows, hideSignedOut: true)
        XCTAssertEqual(hidden.accounts.map(\.account.badge), ["α", "γ"], "Badges are not renumbered by hiding")
        XCTAssertEqual(hidden.accounts[0].rows.map(\.status.name), ["Claude"])
        XCTAssertEqual(hidden.accounts[1].rows.map(\.status.name), ["Kimi"], "Only signed-out rows are hidden")
        let all = menuProviderList(Fixture.rows([("Only", [Fixture.dead("codex", .signInRequired)])], setup: []),
                                   hideSignedOut: true)
        XCTAssertTrue(all.isEmpty)
    }

    func testFoldedAccountStillShowsLowQuotaExpiredLoginAndSignInRequired() {
        typealias Fixture = ProviderMenuFixture
        let rows = Fixture.rows([("Mixed", [
            Fixture.live("claude", [("5h", 64, 1)], current: true),
            Fixture.live("codex", [("5h", 88, 1), ("7d", 18, 60)]),
            Fixture.live("glm", [("5h", 9, 1)], current: true),
            Fixture.live("kimi", [("5h", 93, 4)]),
            Fixture.dead("antigravity", .credentialsExpired),
            Fixture.dead("qwen", .signInRequired),
        ])], setup: [])
        let group = menuProviderList(rows).accounts[0]
        let summary = menuAccountSummary(group.rows, lowestID: lowestCurrentQuotaConnectionID(in: rows))
        XCTAssertEqual(summary.map(\.name), ["Claude", "Codex", "GLM", "Kimi", "Antigravity", "Qwen"])
        XCTAssertEqual(summary.map(\.mark), ["→", "", "↓", "", "?", "×"])
        XCTAssertEqual(summary.map(\.tone), [.current, .low, .critical, .spare, .unavailable, .unavailable])
        for (row, item) in zip(group.rows, summary) {
            XCTAssertEqual(item.mark, menuConnectionMark(row, lowestID: lowestCurrentQuotaConnectionID(in: rows)),
                           "A folded account uses the mark of the provider's own row")
        }
    }

    func testQuotaLevelsKeepTheMenuThresholds() {
        XCTAssertEqual([100, 25.1, 25, 10.1, 10, 0].map { QuotaLevel(remainingPercent: $0) },
                       [.normal, .normal, .low, .low, .critical, .critical])
    }

    func testOnFirstStartAccountsInUseAreOpenAndNothingIsSaved() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        let folds = AccountFoldState(defaults: store)
        XCTAssertTrue(folds.isOpen("in-use", inUse: true))
        XCTAssertFalse(folds.isOpen("spare", inUse: false))
        XCTAssertNil(store.object(forKey: AccountFoldState.key), "The start rule is not a saved choice")
    }

    func testChoicesMadeByHandSurviveARestartAndAlwaysWin() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        let first = AccountFoldState(defaults: store)
        first.toggle("in-use", inUse: true)
        first.toggle("spare", inUse: false)
        XCTAssertFalse(first.isOpen("in-use", inUse: true))
        XCTAssertTrue(first.isOpen("spare", inUse: false))

        let restarted = AccountFoldState(defaults: store)
        XCTAssertFalse(restarted.isOpen("in-use", inUse: true), "Folded by hand stays folded while in use")
        XCTAssertTrue(restarted.isOpen("spare", inUse: false), "Opened by hand stays open while spare")
        XCTAssertTrue(restarted.isOpen("spare", inUse: true))
        XCTAssertFalse(restarted.isOpen("in-use", inUse: false))

        restarted.toggle("in-use", inUse: true)
        XCTAssertTrue(AccountFoldState(defaults: store).isOpen("in-use", inUse: false), "The latest choice is the saved one")
    }

    func testNewAccountFollowsTheStartRuleBesideSavedChoices() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        AccountFoldState(defaults: store).toggle("old", inUse: true)
        let folds = AccountFoldState(defaults: store)
        XCTAssertFalse(folds.isOpen("old", inUse: true))
        XCTAssertTrue(folds.isOpen("new-in-use", inUse: true))
        XCTAssertFalse(folds.isOpen("new-spare", inUse: false))
        XCTAssertEqual(store.dictionary(forKey: AccountFoldState.key)?.keys.sorted(), ["old"])
    }

    func testRemovedAccountIsForgottenWhileTheOthersKeepTheirChoice() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        let folds = AccountFoldState(defaults: store)
        folds.toggle("kept", inUse: true)
        folds.toggle("removed", inUse: false)
        // An account whose providers are all hidden still exists: its choice stays.
        folds.forget(except: ["kept", "removed", "untouched"])
        XCTAssertEqual(store.dictionary(forKey: AccountFoldState.key)?.keys.sorted(), ["kept", "removed"])

        folds.forget(except: ["kept", "untouched"])
        XCTAssertEqual(store.dictionary(forKey: AccountFoldState.key) as? [String: Bool], ["kept": false])
        let restarted = AccountFoldState(defaults: store)
        XCTAssertFalse(restarted.isOpen("kept", inUse: true))
        XCTAssertFalse(restarted.isOpen("removed", inUse: false), "A removed account's opened state is gone")
        XCTAssertTrue(AccountFoldState(defaults: store).isOpen("removed", inUse: true),
                      "The same ID would start by the rule again")
    }

    func testUntouchedAccountNeverFoldsInAnOpenMenuAndOpensOnceItIsInUse() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        let opening = AccountFoldState(defaults: store)
        XCTAssertTrue(opening.isOpen("was-in-use", inUse: true))
        XCTAssertFalse(opening.isOpen("late", inUse: false))
        // A Switch moves the launch default away while the menu stays open.
        XCTAssertTrue(opening.isOpen("was-in-use", inUse: false))
        // Limits that arrive after the menu opened show the account is in use.
        XCTAssertTrue(opening.isOpen("late", inUse: true))
        XCTAssertTrue(opening.isOpen("late", inUse: false))
        XCTAssertNil(store.object(forKey: AccountFoldState.key), "None of this is a choice made by hand")

        opening.toggle("late", inUse: true)
        XCTAssertFalse(opening.isOpen("late", inUse: true), "A click acts on what the account shows")

        let next = AccountFoldState(defaults: store)
        XCTAssertFalse(next.isOpen("was-in-use", inUse: false), "The next opening applies the rule again")
        XCTAssertEqual(store.dictionary(forKey: AccountFoldState.key) as? [String: Bool], ["late": false])
    }
}
