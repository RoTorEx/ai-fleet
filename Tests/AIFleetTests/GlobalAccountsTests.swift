import XCTest
@testable import AIFleet

final class GlobalAccountsTests: XCTestCase {
    @MainActor
    func testObservedGlobalLoginReplacesManualSelectionWithoutLeakingQuota() throws {
        let suite = TestDefaults.suite("global-accounts")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let store = AccountStore(defaults: defaults)
        store.update(FleetAccount.defaultID, name: "Personal", email: "personal@example.test")
        let work = store.add(name: "Work", email: "work@example.test")
        store.attachGlobal("codex", to: work.id)
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        func status(_ email: String, _ remaining: Double) -> ProviderStatus {
            ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Current", lastUpdated: Date(),
                remainingPercent: remaining, account: ProviderAccountIdentity(email: email, organizationID: "org",
                    organizationName: nil, subscriptionType: "business"), authentication: .signedIn)
        }
        // A historical manual choice cannot override the native login.
        store.select(work.id, for: "codex")
        service.applyGlobalStatuses([status("PERSONAL@example.test", 82)], accounts: store)
        XCTAssertEqual(service.globalAccountIDs["codex"], FleetAccount.defaultID)
        let workConnection = try XCTUnwrap(store.accounts.first { $0.id == work.id }?.connection(for: "codex"))
        let inactive = try XCTUnwrap(service.subscriptions.first { $0.id == workConnection.statusID })
        XCTAssertNil(inactive.remainingPercent)
        XCTAssertNil(inactive.account)
        XCTAssertEqual(inactive.authentication, .signInRequired)
        service.applyGlobalStatuses([status("work@example.test", 64)], accounts: store)
        XCTAssertEqual(service.globalAccountIDs["codex"], work.id)
        XCTAssertEqual(service.subscriptions.first { $0.id == workConnection.statusID }?.remainingPercent, 64)
        XCTAssertNil(service.subscriptions.first { $0.id == "codex" }?.remainingPercent)
        let restarted = AccountStore(defaults: defaults)
        XCTAssertEqual(restarted.accounts.first { $0.id == work.id }?.connection(for: "codex")?.id, workConnection.id)
        XCTAssertEqual(restarted.accounts.first { $0.id == work.id }?.connection(for: "codex")?.verifiedIdentity?.email, "work@example.test")
        XCTAssertTrue(workConnection.globalAssociation == true)
        XCTAssertNil(workConnection.configDirectory)
        XCTAssertEqual(restarted.accounts.flatMap(\.connections).filter { $0.providerID == "codex" && $0.isNativeDefault }.count, 1)
        restarted.detach("codex", from: work.id)
        XCTAssertNil(restarted.accounts.first { $0.id == work.id }?.connection(for: "codex"))
    }

    @MainActor
    func testNewNativeIdentityIsDiscoveredButDuplicateLabelsAreNotGuessed() throws {
        let suite = TestDefaults.suite("global-discovery")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let store = AccountStore(defaults: defaults)
        let status = ProviderStatus(id: "claude", name: "Claude", state: .ok, detail: "Signed in", lastUpdated: Date(),
            account: ProviderAccountIdentity(email: "new@example.test", organizationID: "team", organizationName: nil,
                subscriptionType: "team"), authentication: .signedIn)
        let owner = try XCTUnwrap(store.globalAccount(for: status))
        XCTAssertEqual(store.accounts.first { $0.id == owner }?.email, "new@example.test")
        XCTAssertEqual(store.globalAccount(for: status), owner)
        XCTAssertEqual(store.accounts.count, 2)
        let duplicate = store.add(email: "new@example.test")
        store.attachGlobal("claude", to: duplicate.id)
        XCTAssertNil(store.globalAccount(for: status), "Same email can represent different subscriptions")
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        service.applyGlobalStatuses([status], accounts: store)
        XCTAssertNil(service.globalAccountIDs["claude"])
        let ambiguous = service.subscriptions.filter { $0.providerID == "claude" && $0.detail == "Global identity ambiguous" }
        XCTAssertEqual(ambiguous.count, 2)
        XCTAssertTrue(ambiguous.allSatisfy { $0.authentication == .unknown && $0.remainingPercent == nil })
    }

    @MainActor
    func testExplicitQwenLinkUsesTheNativeLoginOnlyForAnUnambiguousScope() throws {
        let suite = TestDefaults.suite("qwen-scope")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let accounts = AccountStore(defaults: defaults)
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        let account = accounts.add(email: "plan@example.test")
        let other = accounts.add(email: "other@example.test")
        let status = ProviderStatus(id: "qwen", name: "Qwen", state: .ok, detail: "70% left", lastUpdated: .now,
                                    remainingPercent: 70, windowLabel: "1m")

        service.applyGlobalStatuses([status], accounts: accounts)
        XCTAssertEqual(service.globalAccountIDs["qwen"], FleetAccount.defaultID)

        accounts.attachGlobal("qwen", to: account.id)
        service.applyGlobalStatuses([status], accounts: accounts)
        let linked = try XCTUnwrap(accounts.visibleAccounts.first { $0.id == account.id })
        let connection = try XCTUnwrap(linked.connection(for: "qwen"))
        let launches = ProviderLaunchStore(defaults: defaults)
        XCTAssertTrue(try launches.terminalProfile(for: linked, providerID: "qwen").native)
        XCTAssertEqual(service.globalAccountIDs["qwen"], account.id)
        XCTAssertEqual(service.subscriptions.first { $0.id == connection.statusID }?.remainingPercent, 70)

        accounts.attachGlobal("qwen", to: other.id)
        service.applyGlobalStatuses([status], accounts: accounts)
        XCTAssertEqual(service.globalAccountIDs["qwen"], FleetAccount.defaultID)
        XCTAssertNil(service.subscriptions.first { $0.id == connection.statusID }?.remainingPercent)
    }

    @MainActor
    func testRemovedAntigravityLoginStaysDetachedUntilExplicitImport() throws {
        let suite = TestDefaults.suite("antigravity-import")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let store = AccountStore(defaults: defaults)
        let status = ProviderStatus(id: "antigravity", name: "Antigravity", state: .ok, detail: "Signed in", lastUpdated: .now,
            account: ProviderAccountIdentity(email: "agent@example.test", organizationID: nil, organizationName: nil, subscriptionType: nil))
        let owner = try XCTUnwrap(store.globalAccount(for: status))
        store.detach("antigravity", from: owner)
        XCTAssertNil(store.globalAccount(for: status))
        let restarted = AccountStore(defaults: defaults)
        XCTAssertNil(restarted.globalAccount(for: status))
        restarted.importNative(status)
        XCTAssertEqual(restarted.globalAccount(for: status), owner)
    }

    @MainActor
    func testGlobalStatusDoesNotReadOrRemoveLegacyIsolatedFiles() throws {
        let suite = TestDefaults.suite("global-legacy")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let auth = folder.appendingPathComponent("auth.json")
        try Data("legacy fixture".utf8).write(to: auth)
        let store = AccountStore(defaults: defaults)
        let legacy = store.add(email: "work@example.test")
        store.attach("codex", to: legacy.id, configDirectory: folder.path)
        let connection = try XCTUnwrap(store.accounts.first { $0.id == legacy.id }?.connection(for: "codex"))
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        service.applyGlobalStatuses([ProviderStatus(id: "codex", name: "Codex", state: .noKey,
            detail: "Sign in required", lastUpdated: Date())], accounts: store)
        XCTAssertNil(service.subscriptions.first { $0.id == connection.statusID }?.remainingPercent)
        XCTAssertEqual(store.accounts.first { $0.id == legacy.id }?.connection(for: "codex")?.configDirectory, folder.path)
        XCTAssertEqual(try Data(contentsOf: auth), Data("legacy fixture".utf8))
        store.remove(legacy.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: auth.path))
    }

    @MainActor
    func testUpgradeIgnoresGeminiConnectionsAndKeepsAntigravitySelections() throws {
        let suite = TestDefaults.suite("gemini-retirement")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let accountID = UUID().uuidString
        let email = "agent@example.test"
        let gemini = ProviderConnection(id: "gemini-profile", providerID: "gemini", configDirectory: "/profiles/gemini/.gemini")
        let antigravity = ProviderConnection(id: "agy-profile", providerID: "antigravity", configDirectory: "/profiles/agy/antigravity-cli")
        let account = FleetAccount(id: accountID, badgeIndex: 0, name: "Personal", email: email, connections: [gemini, antigravity])
        let selections = ["gemini": accountID, "antigravity": accountID]
        let profiles = [gemini, antigravity].map {
            ProviderLaunchProfile(providerID: $0.providerID, accountID: accountID, email: email, native: false)
        }
        defaults.set(try JSONEncoder().encode([account]), forKey: "fleet.accounts")
        defaults.set(selections, forKey: "fleet.selections")
        defaults.set(try JSONEncoder().encode(profiles), forKey: ProviderTerminalLaunch.defaultsKey)
        defaults.set(selections, forKey: "terminal.providerSelections")

        let accounts = AccountStore(defaults: defaults)
        let launches = ProviderLaunchStore(defaults: defaults)
        let restored = try XCTUnwrap(accounts.visibleAccounts.first)
        XCTAssertEqual(restored.id, accountID)
        XCTAssertEqual(restored.email, email)
        XCTAssertEqual(restored.badge, "α")
        XCTAssertEqual(restored.connections, [antigravity])
        XCTAssertNil(accounts.selected(for: "gemini"))
        XCTAssertFalse(AccountTerminalLaunch.supports("gemini"))
        XCTAssertEqual(accounts.selected(for: "antigravity")?.id, accountID)
        XCTAssertEqual(launches.selected, ["antigravity": accountID])
        XCTAssertEqual(launches.profiles, [profiles[1]])
    }
}
