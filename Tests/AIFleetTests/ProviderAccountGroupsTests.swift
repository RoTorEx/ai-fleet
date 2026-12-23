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

    func testAFoldedLineKeepsProvidersInUseAndQuotaWarningsFirstAndCountsTheRest() {
        typealias Fixture = ProviderMenuFixture
        let rows = Fixture.rows(Fixture.warningsLast, setup: [])
        let group = menuProviderList(rows).accounts[0]
        let summary = menuAccountSummary(group.rows, lowestID: lowestCurrentQuotaConnectionID(in: rows))
        let order = summary.map(\.name)
        XCTAssertEqual(order.count, 8)
        // One unit for each character.
        let lines = menuFoldedSummaries(summary) { CGFloat($0.count) }
        func width(_ line: MenuFoldedSummary) -> Int { line.labels.joined(separator: MenuFoldedSummary.separator).count }

        XCTAssertEqual(lines.first?.shown.map(\.name), order, "With room for all, nothing is left out")
        XCTAssertEqual(lines.first?.more, "")
        XCTAssertEqual(lines.last, MenuFoldedSummary(shown: [], hidden: summary), "The narrowest line is the count alone")
        XCTAssertEqual(lines.last?.more, "8 providers")
        XCTAssertEqual(lines.last?.moreTone, .critical, "A hidden quota warning colours the count")
        let named = lines.dropLast()
        for (wider, narrower) in zip(named, named.dropFirst()) {
            XCTAssertLessThan(width(narrower), width(wider), "Each line is narrower than the one before")
        }
        for line in lines {
            XCTAssertEqual(line.shown.map(\.name), order.filter(line.shown.map(\.name).contains), "Shown providers keep their order")
            XCTAssertEqual(line.shown.count + line.hidden.count, 8, "Every provider is shown or counted")
            XCTAssertEqual(line.more, line.hidden.isEmpty ? "" : line.shown.isEmpty ? "8 providers" : "+\(line.hidden.count)")
        }
        // The line a given room gets: the first that fits, as the row chooses it.
        func names(room: Int) -> [String] { lines.first { width($0) <= room }?.shown.map(\.name) ?? [] }
        XCTAssertEqual(names(room: 11), ["Grok"], "The provider in use is the last to go")
        XCTAssertEqual(names(room: 19), ["Codex", "Grok"], "Then the critical quota")
        XCTAssertEqual(names(room: 25), ["Codex", "GLM", "Grok"], "Then the low quota")
        XCTAssertEqual(names(room: 34), ["Claude", "Codex", "GLM", "Grok"],
                       "Antigravity comes first but is too long for the room left; the shorter Claude after it stays")
        XCTAssertEqual(names(room: 39), ["Antigravity", "Codex", "GLM", "Grok"], "With room, the rest come from the start")
        XCTAssertEqual(menuFoldedSummaries([]) { CGFloat($0.count) }, [MenuFoldedSummary(shown: [], hidden: [])])
    }

    func testOpeningOrFoldingAllAccountsIsSavedAsAChoiceForEach() throws {
        let (store, cleanup) = try defaults()
        defer { cleanup() }
        let folds = AccountFoldState(defaults: store)
        let ids = ["a", "b", "c"]
        folds.toggle("b", inUse: false)
        XCTAssertEqual(ids.map { folds.isOpen($0, inUse: $0 == "a") }, [true, true, false])

        folds.setAll(ids, open: true)
        XCTAssertEqual(ids.map { folds.isOpen($0, inUse: false) }, [true, true, true])
        XCTAssertEqual(store.dictionary(forKey: AccountFoldState.key) as? [String: Bool], ["a": true, "b": true, "c": true])

        folds.setAll(ids, open: false)
        XCTAssertEqual(ids.map { folds.isOpen($0, inUse: true) }, [false, false, false], "Folding all also folds accounts in use")
        let reopened = AccountFoldState(defaults: store)
        XCTAssertEqual(ids.map { reopened.isOpen($0, inUse: true) }, [false, false, false], "The choice survives the next opening")

        reopened.toggle("c", inUse: true)
        XCTAssertEqual(ids.map { reopened.isOpen($0, inUse: true) }, [false, false, true], "Single folds still work afterwards")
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
