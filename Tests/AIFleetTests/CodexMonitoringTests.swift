import AppKit
import SwiftUI
import XCTest
@testable import AIFleet

final class CodexMonitoringTests: XCTestCase {
    @MainActor
    func testAccountReportsWaitForTheirOwnRequestAndSurviveAnOrdinaryQuotaRefresh() async throws {
        let directory = try root()
        let suite = TestDefaults.suite("codex-report-cadence")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        var requests: [Bool] = []
        let email = "fixture@example.test"
        let owner = CodexCredentialSwitch.Identity(email: email, accountID: "fixture-workspace")
        let expected = usage(110)
        let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Fixture", lastUpdated: Date())
        let store = CodexMonitoringStore(defaults: defaults, root: directory, measure: { _, includeReports in
            requests.append(includeReports)
            return CodexMonitoringResult(status: status, usage: includeReports ? expected : nil, usageError: nil,
                usageIdentity: includeReports ? owner : nil)
        })
        let profile = store.add(label: "Fixture")
        let home = try store.directory(for: profile)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let claims = try JSONSerialization.data(withJSONObject: ["email": email]).base64EncodedString()
        let auth = try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": "fixture",
            "id_token": "x.\(claims).y", "account_id": owner.accountID]])
        try auth.write(to: home.appendingPathComponent("auth.json"))

        store.refresh(force: true)
        store.refreshReports()
        for _ in 0..<100 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(requests, [false, true])
        XCTAssertEqual(store.results[profile.id]?.usage, expected)

        store.refresh(force: true)
        for _ in 0..<100 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(requests, [false, true, false])
        XCTAssertEqual(store.results[profile.id]?.usage, expected)
    }

    @MainActor
    func testStandardHomeHoldingTheAccountOwnsRefreshAndAnUnreadableOneDefersMeasurement() async throws {
        let directory = try root()
        let home = directory.appendingPathComponent("home")
        let standard = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: standard, withIntermediateDirectories: true)
        let suite = TestDefaults.suite("codex-refresh-owner")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let profile = CodexMonitoringProfile(id: UUID().uuidString, label: "Main", accountID: UUID().uuidString)
        defaults.set(try JSONEncoder().encode([profile]), forKey: "codex.monitoringProfiles")
        var measured: [URL] = []
        let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Fixture", lastUpdated: Date())
        let store = CodexMonitoringStore(defaults: defaults, root: directory.appendingPathComponent("profiles"), home: home,
            measure: { directory, _ in
                measured.append(directory)
                return CodexMonitoringResult(status: status, usage: nil, usageError: nil)
            })
        let claims = try JSONSerialization.data(withJSONObject: ["email": "main@example.test"]).base64EncodedString()
        func auth(_ token: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": token,
                "id_token": "x.\(claims).y", "account_id": "main-workspace"]])
        }
        let saved = try store.directory(for: profile)
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        try auth("spent").write(to: saved.appendingPathComponent("auth.json"))
        try auth("current").write(to: standard.appendingPathComponent("auth.json"))
        XCTAssertNil(store.activeAccountID, "A lost marker must not route the account to its saved copy")

        store.refresh(force: true)
        for _ in 0..<200 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(measured.map(\.path), [standard.path])
        XCTAssertEqual(store.activeAccountID, profile.accountID)
        XCTAssertNil(store.error)
        XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent("auth.json")),
                       try Data(contentsOf: standard.appendingPathComponent("auth.json")),
                       "The saved copy follows the standard home instead of keeping a spent token")

        try Data("{\"tokens\":".utf8).write(to: standard.appendingPathComponent("auth.json"))
        store.refresh(force: true)
        for _ in 0..<200 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(measured.map(\.path), [standard.path], "A login Codex is rewriting is never replaced by the saved copy")
        XCTAssertEqual(store.activeAccountID, profile.accountID)
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.results[profile.id])
    }

    @MainActor
    func testCodexReadsAtMostTwoHomesAndMeasuresAliasesOnce() async throws {
        let directory = try root()
        let suite = TestDefaults.suite("codex-parallel")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let homes = (0..<3).map { _ in UUID().uuidString }
        let profiles = (homes + [homes[0]]).map { home in
            CodexMonitoringProfile(id: UUID().uuidString, label: "Fixture", credentialHomeID: home)
        }
        defaults.set(try JSONEncoder().encode(profiles), forKey: "codex.monitoringProfiles")
        for home in homes {
            let folder = directory.appendingPathComponent(home)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: folder.appendingPathComponent("auth.json"))
        }
        var started: [String] = []
        var running = 0
        var peak = 0
        let store = CodexMonitoringStore(defaults: defaults, root: directory, measure: { folder, _ in
            let home = folder.lastPathComponent
            started.append(home)
            running += 1
            peak = max(peak, running)
            try? await Task.sleep(nanoseconds: 30_000_000)
            running -= 1
            let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Fixture", lastUpdated: Date(), remainingPercent: 50)
            return CodexMonitoringResult(status: status, usage: nil, usageError: nil)
        })
        store.refresh(force: true)
        for _ in 0..<100 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(started.sorted(), homes.sorted())
        XCTAssertEqual(Set(store.results.keys), Set(profiles.map(\.id)))
    }

    @MainActor
    func testBlockedSwitchPreservesCredentialsAndScopesCompactNoticeToTargetAccount() throws {
        let root = try root()
        let suite = TestDefaults.suite("blocked-switch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let accounts = AccountStore(defaults: defaults, homeDirectory: root)
        let work = accounts.add(name: "Work", email: "work@example.test")
        let personal = accounts.add(name: "Personal", email: "personal@example.test")
        defaults.set(work.id, forKey: "codex.activeAccountID")
        let store = CodexMonitoringStore(defaults: defaults, root: root.appendingPathComponent("profiles"))
        let profile = store.ensureProfile(for: personal)
        let saved = try store.directory(for: profile)
        let shared = root.appendingPathComponent("shared")
        func auth(_ email: String) throws -> Data {
            let claims = try JSONSerialization.data(withJSONObject: ["email": email]).base64EncodedString()
            return try JSONSerialization.data(withJSONObject: ["tokens": ["account_id": email,
                "access_token": "fixture", "id_token": "x.\(claims).y"]])
        }
        let current = try auth(work.email), incoming = try auth(personal.email)
        for (directory, data) in [(shared, current), (saved, incoming)] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("auth.json"))
        }
        store.replaceSharedLogin(personal, sharedDirectory: shared, inventory: { [42, 73] })
        XCTAssertEqual(store.switchBlockedProcessIDs, [42, 73])
        XCTAssertEqual(store.errorProfileID, profile.id)
        XCTAssertEqual(store.activeAccountID, work.id)
        XCTAssertEqual(defaults.string(forKey: "codex.activeAccountID"), work.id)
        XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent("auth.json")), current)
        XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent("auth.json")), incoming)
        func height(for account: FleetAccount) -> CGFloat {
            let host = NSHostingController(rootView:
                CodexAccountAuthenticationStatus(store: store, accounts: accounts, accountID: account.id)
                    .frame(width: 260))
            host.view.layoutSubtreeIfNeeded()
            return host.view.fittingSize.height
        }
        XCTAssertEqual(height(for: work), 0, accuracy: 1)
        XCTAssertGreaterThan(height(for: personal), 20)
        XCTAssertLessThan(height(for: personal), 90, "Process details must be collapsed initially")

        // A subsequent failure must not keep the previous process-block classification.
        let unsaved = accounts.add(email: "unsaved@example.test")
        store.replaceSharedLogin(unsaved, sharedDirectory: shared, inventory: { [] })
        XCTAssertNil(store.switchBlockedProcessIDs)
        XCTAssertNotNil(store.error)
    }

    @MainActor
    func testAuthenticationProgressAndFailureStayWithTheirAccount() async throws {
        let root = try root()
        let suite = TestDefaults.suite("auth-row")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let accounts = AccountStore(defaults: defaults, homeDirectory: root)
        let personal = accounts.add(name: "Personal", email: "personal@example.test")
        let work = accounts.add(name: "Work", email: "work@example.test")
        let finish = DispatchSemaphore(value: 0)
        let store = CodexMonitoringStore(defaults: defaults, root: root, authenticate: { _, _, _ in
            _ = finish.wait(timeout: .now() + 5)
            throw CodexAuthenticationError.failed
        })
        let profile = store.ensureProfile(for: work)
        store.signIn(profile)
        XCTAssertEqual(store.authenticatingID, profile.id)
        XCTAssertEqual(store.authenticationAction, .login)
        func height(_ account: FleetAccount) -> CGFloat {
            let host = NSHostingController(rootView:
                CodexAccountAuthenticationStatus(store: store, accounts: accounts, accountID: account.id).frame(width: 260))
            host.view.layoutSubtreeIfNeeded()
            return host.view.fittingSize.height
        }
        XCTAssertEqual(height(personal), 0, accuracy: 1)
        XCTAssertGreaterThan(height(work), 20)
        finish.signal()
        for _ in 0..<200 where store.authenticatingID != nil || store.refreshing {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(store.authenticatingID)
        XCTAssertNil(store.authenticationAction)
        XCTAssertEqual(store.errorProfileID, profile.id)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(height(personal), 0, accuracy: 1)
        XCTAssertGreaterThan(height(work), 20)
    }

    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func executable(root: URL, script: String) throws -> URL {
        let path = root.appendingPathComponent("native-fixture")
        try ("#!/bin/sh\n" + script).write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return path
    }

    private func usage(_ tokens: Int) -> CodexAccountUsage {
        CodexAccountUsage(lifetimeTokens: tokens, peakDailyTokens: nil, longestRunningTurnSeconds: nil,
                          currentStreakDays: nil, longestStreakDays: nil, daily: [], fetchedAt: Date())
    }

    func testNativeProfileLoginAndLogoutPreserveOtherProfilesAndGlobalAuth() throws {
        let root = try root()
        let native = root.appendingPathComponent("native")
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        for directory in [native, first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(directory.lastPathComponent.utf8).write(to: directory.appendingPathComponent("auth.json"))
            try Data("saved history".utf8).write(to: directory.appendingPathComponent("history.jsonl"))
        }
        let cli = try executable(root: root, script: """
        test "$1" = '-c' || exit 11
        test "$2" = 'cli_auth_credentials_store="file"' || exit 12
        test -z "${OPENAI_API_KEY+x}" || exit 13
        test -z "${CODEX_SQLITE_HOME+x}" || exit 14
        shift 2
        case "$1" in
          login) printf 'independent login' > "$CODEX_HOME/auth.json" ;;
          logout) /bin/rm "$CODEX_HOME/auth.json" ;;
          *) exit 15 ;;
        esac
        """)
        let environment = ["CODEX_HOME": native.path, "CODEX_SQLITE_HOME": native.path, "OPENAI_API_KEY": "fixture"]
        try CodexAuthenticationOperation().run(.login, executable: cli, environment: environment,
            inventory: { XCTFail("Other active Codex sessions must not block an independent monitoring login"); return [123] },
            profileDirectory: first)
        XCTAssertEqual(try String(contentsOf: first.appendingPathComponent("auth.json")), "independent login")
        try CodexAuthenticationOperation().run(.logout, executable: cli, environment: environment, profileDirectory: first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.appendingPathComponent("auth.json").path))
        XCTAssertEqual(try String(contentsOf: native.appendingPathComponent("auth.json")), "native")
        XCTAssertEqual(try String(contentsOf: second.appendingPathComponent("auth.json")), "second")
        XCTAssertEqual(try String(contentsOf: first.appendingPathComponent("history.jsonl")), "saved history")
    }

    func testAccountUsageReaderUsesRequestedHomeAndOnlyBlocksTheSameProfile() throws {
        let root = try root()
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let cli = try executable(root: root, script: """
        test "$1" = '-c' || exit 11
        test "$2" = 'cli_auth_credentials_store="file"' || exit 12
        test "$3" = 'app-server' || exit 13
        IFS= read -r initialize
        IFS= read -r initialized
        IFS= read -r request
        case "$CODEX_HOME" in
          */first) tokens=111 ;;
          */second) tokens=222 ;;
          *) exit 14 ;;
        esac
        printf '{"id":1,"result":{"summary":{"lifetimeTokens":%s},"dailyUsageBuckets":[]}}\\n' "$tokens"
        while IFS= read -r rest; do :; done
        """)
        try CodexCredentialAccess.perform(scope: first.path) {
            XCTAssertThrowsError(try CodexAccountUsageReader(executableURL: cli, timeout: 2, profileDirectory: first).read())
            let read = try CodexAccountUsageReader(executableURL: cli, timeout: 2, profileDirectory: second).read()
            XCTAssertEqual(read.lifetimeTokens, 222)
        }
        XCTAssertEqual(try CodexAccountUsageReader(executableURL: cli, timeout: 2, profileDirectory: first).read().lifetimeTokens, 111)
    }

    @MainActor
    func testProfilesPersistIndependentlyAndRefreshKeepsQuotaAndTokensScoped() async throws {
        let root = try root()
        let suite = TestDefaults.suite("monitoring")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        var measured: [String] = []
        let store = CodexMonitoringStore(defaults: defaults, root: root, measure: { directory, _ in
            measured.append(directory.lastPathComponent)
            let marker = try! String(contentsOf: directory.appendingPathComponent("auth.json"))
            let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Measured", lastUpdated: Date(),
                remainingPercent: marker == "first" ? 80 : 20,
                account: ProviderAccountIdentity(email: marker + "@example.test", organizationID: marker,
                                                  organizationName: nil, subscriptionType: "pro"))
            return CodexMonitoringResult(status: status, usage: self.usage(marker == "first" ? 111 : 222), usageError: nil)
        }, authenticate: { _, action, directory in
            if action == .logout { try FileManager.default.removeItem(at: directory.appendingPathComponent("auth.json")) }
        })
        let first = store.add(label: "Personal")
        let second = store.add(label: "Work")
        let empty = store.add(label: "Not connected")
        for (profile, marker) in [(first, "first"), (second, "second")] {
            let directory = try store.directory(for: profile)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: directory.appendingPathComponent("auth.json"))
        }
        store.refresh(force: true)
        for _ in 0..<200 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(Set(measured), Set([first.id, second.id]))
        XCTAssertEqual(store.results[first.id]?.status.remainingPercent, 80)
        XCTAssertEqual(store.results[first.id]?.usage?.lifetimeTokens, 111)
        XCTAssertEqual(store.results[second.id]?.status.account?.email, "second@example.test")
        XCTAssertEqual(store.results[second.id]?.usage?.lifetimeTokens, 222)
        XCTAssertEqual(store.results[empty.id]?.status.authentication, .signInRequired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try store.directory(for: empty).path))
        let restarted = CodexMonitoringStore(defaults: defaults, root: root)
        XCTAssertEqual(restarted.profiles, store.profiles)
        XCTAssertTrue(restarted.results.isEmpty, "Old measurements must not be reported as fresh after restart")
        store.signOut(first)
        for _ in 0..<200 where store.authenticatingID != nil || store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.results[first.id]?.status.authentication, .signInRequired)
        XCTAssertNil(store.results[first.id]?.usage)
        XCTAssertEqual(store.results[second.id]?.usage?.lifetimeTokens, 222)
        store.signIn(first)
        for _ in 0..<200 where store.authenticatingID != nil || store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.error?.contains("did not save") == true)
        XCTAssertEqual(store.results[first.id]?.status.authentication, .signInRequired)
        store.signIn(second)
        for _ in 0..<200 where store.authenticatingID != nil || store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(store.error)
        let permissions = try FileManager.default.attributesOfItem(atPath:
            store.directory(for: second).appendingPathComponent("auth.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        store.remove(second)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try store.directory(for: second).appendingPathComponent("auth.json").path))
        XCTAssertFalse(store.profiles.contains(second))
    }

    @MainActor
    func testRedirectedProfileCannotAuthenticateOrBeMeasured() async throws {
        let root = try root()
        let outside = try self.root()
        let suite = TestDefaults.suite("monitor-redirect")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let store = CodexMonitoringStore(defaults: defaults, root: root,
            measure: { _, _ in XCTFail("Must not read redirected credentials"); fatalError() },
            authenticate: { _, _, _ in XCTFail("Must not launch native auth") })
        let profile = store.add(label: "Redirected")
        let directory = try store.directory(for: profile)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: outside)
        store.signIn(profile)
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.authenticatingID)
        store.refresh(force: true)
        for _ in 0..<200 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(store.results[profile.id])
    }

    func testProviderDateTotalsNeverUseLocalOrOtherAccountHistory() throws {
        let first = Date(timeIntervalSince1970: 1000)
        let second = first.addingTimeInterval(86400)
        let usage = CodexAccountUsage(lifetimeTokens: 9000, peakDailyTokens: nil, longestRunningTurnSeconds: nil,
            currentStreakDays: nil, longestStreakDays: nil,
            daily: [CodexAccountDailyUsage(day: first, tokens: 100), CodexAccountDailyUsage(day: second, tokens: 200)], fetchedAt: second)
        XCTAssertEqual(codexMonitoringTokens(usage, start: nil, end: nil), 9000)
        XCTAssertEqual(codexMonitoringTokens(usage, start: second, end: second), 200)
        XCTAssertNil(codexMonitoringTokens(nil, start: nil, end: nil))
        XCTAssertNil(codexMonitoringTokens(self.usage(500), start: first, end: second))
    }

    @MainActor
    func testProfileBrowserCancellationAndRedirectedCredentialFile() async throws {
        let root = try root()
        let outside = try self.root()
        let suite = TestDefaults.suite("monitor-cancel")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let cli = try executable(root: root, script: "exec /bin/sleep 10\n")
        let store = CodexMonitoringStore(defaults: defaults, root: root, authenticate: { operation, action, directory in
            try operation.run(action, executable: cli, timeout: 2, profileDirectory: directory)
        })
        let profile = store.add(label: "Independent")
        store.signIn(profile)
        XCTAssertEqual(store.authenticatingID, profile.id)
        store.cancelAuthentication()
        for _ in 0..<200 where store.authenticatingID != nil || store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(store.authenticatingID)
        XCTAssertNotNil(store.error)
        let directory = try store.directory(for: profile)
        let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700)
        let auth = outside.appendingPathComponent("auth.json")
        try Data("untouched native credential fixture".utf8).write(to: auth)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("auth.json"), withDestinationURL: auth)
        XCTAssertThrowsError(try store.directory(for: profile))
        store.signIn(profile)
        XCTAssertNil(store.authenticatingID)
        XCTAssertEqual(try String(contentsOf: auth), "untouched native credential fixture")
    }

    @MainActor
    func testAccountsPanelFitsSettingsAndStatisticsInBothAppearances() async throws {
        let root = try root()
        let suite = TestDefaults.suite("monitor-ui")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let store = CodexMonitoringStore(defaults: defaults, root: root, measure: { _, _ in
            CodexMonitoringResult(status: ProviderStatus(id: "codex", name: "Codex", state: .ok,
                detail: "Measured", lastUpdated: Date(), remainingPercent: 25,
                limitWindows: [ProviderLimitWindow(id: "primary", label: "5h", remainingPercent: 90, resetAt: Date()),
                               ProviderLimitWindow(id: "secondary", label: "7d", remainingPercent: 25, resetAt: Date())],
                account: ProviderAccountIdentity(email: "developer@example.test", organizationID: "fixture",
                    organizationName: nil, subscriptionType: "pro")), usage: self.usage(11_803_044_372), usageError: nil)
        })
        for name in ["Personal", "Work", "Secondary"] {
            let profile = store.add(label: name)
            if name != "Secondary" {
                let directory = try store.directory(for: profile)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data("fixture".utf8).write(to: directory.appendingPathComponent("auth.json"))
            }
        }
        store.refresh(force: true)
        for _ in 0..<200 where store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for width: CGFloat in [460, 860] {
                let host = NSHostingController(rootView: ScrollView {
                    CodexProfilesView(store: store, managesProfiles: true,
                                      accounts: AccountStore(defaults: defaults, homeDirectory: root))
                }.frame(width: width, height: 550)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 550),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentViewController = host
                window.orderFrontRegardless()
                host.view.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(nanoseconds: 100_000_000)
                XCTAssertEqual(host.view.fittingSize.width, width, accuracy: 1)
                XCTAssertEqual(host.view.fittingSize.height, 550, accuracy: 1)
                if let capture = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"],
                   let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                    host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to:
                        URL(fileURLWithPath: capture).appendingPathComponent("profiles-\(Int(width))-\(appearance.rawValue).png"))
                }
                window.orderOut(nil)
                window.contentViewController = nil
            }
        }
    }
}
