import Darwin
import Foundation
import XCTest
@testable import AIFleet

final class ProviderTerminalLaunchTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    private func fixtureStatusService() -> StatusService {
        StatusService(session: URLSession(configuration: .ephemeral)) { connection in
            LocalProviderAuth.unknown.status(for: ProviderCatalog.definition(for: connection.providerID)!)
        }
    }

    @MainActor
    func testKimiSignInForMigratedDefaultAccountLaunchesAndPreservesNativeCredentials() async throws {
        let root = try root(), suite = TestDefaults.suite("legacy-kimi-login")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let native = root.appendingPathComponent(".kimi-code/credentials")
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
        let credentials = native.appendingPathComponent("kimi-code.json")
        try Data("existing native login".utf8).write(to: credentials)
        let executable = root.appendingPathComponent("fixture-kimi")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" \"$KIMI_CODE_HOME\" > \"$KIMI_CODE_HOME/login-observed\"\n"
            .write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let account = FleetAccount(id: FleetAccount.defaultID, badgeIndex: 0, name: "Migrated",
                                   email: "fixture@example.test", connections: [.global("kimi")])
        let store = ProviderLaunchStore(defaults: defaults, home: root)
        store.signIn(account, providerID: "kimi", executable: executable, statusService: fixtureStatusService())
        XCTAssertTrue(store.busy, "Sign in must reach the CLI instead of rejecting the legacy account ID")
        let deadline = Date().addingTimeInterval(5)
        while store.busy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.messageIsError)
        let profile = try XCTUnwrap(store.profile("kimi", accountID: account.id))
        let directory = try ProviderTerminalLaunch.directory(profile, home: root)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("login-observed")), "login\n--region\nglobal\n\(directory.path)\n")
        XCTAssertEqual(try String(contentsOf: credentials), "existing native login")
        XCTAssertTrue(store.selected.isEmpty, "Sign in must not select the account for new commands")
        XCTAssertEqual(ProviderLaunchStore(defaults: defaults, home: root).profile("kimi", accountID: account.id), profile)
    }

    @MainActor
    func testCancellingClaudeSignInReapsItsProcessAndKeepsTheSavedProfile() async throws {
        let root = try root(), suite = TestDefaults.suite("cancel-claude-login")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 0, name: "Saved",
                                   email: "fixture@example.test", connections: [.global("claude")])
        let saved = ProviderLaunchProfile(providerID: "claude", accountID: account.id, email: account.email,
                                          native: false, credentialHomeID: UUID().uuidString)
        defaults.set(try JSONEncoder().encode([saved]), forKey: ProviderTerminalLaunch.defaultsKey)
        defaults.set(["claude": account.id], forKey: "terminal.providerSelections")
        let store = ProviderLaunchStore(defaults: defaults, home: root)
        defer { store.cancelSignIn() }
        let statusService = fixtureStatusService()
        let executable = root.appendingPathComponent("fixture-claude")
        try """
        #!/bin/sh
        test "$1 $2" = 'auth login' || exit 2
        trap '' TERM
        printf '%s\\n' "$$" > "$CLAUDE_CONFIG_DIR/login-pid"
        exec /bin/sleep 30

        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        store.signIn(account, providerID: "claude", executable: executable, statusService: statusService)
        XCTAssertEqual(store.signingIn, .init(accountID: account.id, providerID: "claude"))
        var pending = saved
        pending.credentialHomeID = try XCTUnwrap(defaults.string(forKey: "accounts.pendingClaude.\(account.id)"))
        let pidFile = try ProviderTerminalLaunch.directory(pending, home: root).appendingPathComponent("login-pid")
        let startDeadline = Date().addingTimeInterval(5)
        var observedPID: Int32?
        while observedPID == nil, Date() < startDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
            observedPID = (try? String(contentsOf: pidFile)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let pid = try XCTUnwrap(observedPID)
        store.cancelSignIn()
        let cancelDeadline = Date().addingTimeInterval(3)
        while store.busy, Date() < cancelDeadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.signingIn)
        XCTAssertFalse(store.messageIsError)
        XCTAssertEqual(kill(pid, 0), -1, "The owned CLI must exit even when it ignores SIGTERM")
        XCTAssertEqual(store.profile("claude", accountID: account.id), saved)
        XCTAssertEqual(store.selected["claude"], account.id)

        store.signIn(account, providerID: "claude", executable: executable, statusService: statusService)
        XCTAssertEqual(store.signingIn, .init(accountID: account.id, providerID: "claude"))
        store.cancelSignIn()
        let retryDeadline = Date().addingTimeInterval(3)
        while store.busy, Date() < retryDeadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.busy)
        XCTAssertEqual(try String(contentsOf: pidFile).trimmingCharacters(in: .whitespacesAndNewlines), String(pid),
                       "Cancelling before the retry starts must skip the native command")
    }

    @MainActor
    func testClaudeBrowserSignInHintsTheAccountAndRejectsADifferentLogin() async throws {
        let root = try root(), suite = TestDefaults.suite("claude-browser-identity")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 1, name: "Saved",
                                   email: "Target@example.test", connections: [.global("claude")])
        let saved = ProviderLaunchProfile(providerID: "claude", accountID: account.id, email: account.email,
                                          native: false, credentialHomeID: UUID().uuidString)
        let defaultAccount = UUID().uuidString
        defaults.set(try JSONEncoder().encode([saved]), forKey: ProviderTerminalLaunch.defaultsKey)
        defaults.set(["claude": defaultAccount], forKey: "terminal.providerSelections")
        let store = ProviderLaunchStore(defaults: defaults, home: root)
        defer { store.cancelSignIn() }
        let executable = root.appendingPathComponent("fixture-claude")
        try """
        #!/bin/sh
        if [ "$1 $2" = 'auth login' ]; then
            test "$3 $4" = '--email target@example.test'
            exit $?
        fi
        if [ "$1 $2" = 'auth status' ]; then
            printf '%s\n' '{"loggedIn":true,"email":"other@example.test"}'
            exit 0
        fi
        exit 2
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        store.signIn(account, providerID: "claude", executable: executable, statusService: fixtureStatusService())
        let deadline = Date().addingTimeInterval(5)
        while store.busy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.busy)
        XCTAssertTrue(store.messageIsError)
        XCTAssertEqual(store.message, "The browser signed in to a different Claude account. Select the email shown for this account.")
        XCTAssertEqual(store.profile("claude", accountID: account.id), saved)
        XCTAssertEqual(store.selected["claude"], defaultAccount)
    }

    func testReservedDefaultProfilesCanLaunchButArbitraryIdentifiersRemainRejected() throws {
        let root = try root()
        for provider in ProviderTerminalLaunch.providers {
            for native in [true, false] {
                let profile = ProviderLaunchProfile(providerID: provider, accountID: FleetAccount.defaultID,
                                                    email: "fixture@example.test", native: native)
                try ProviderTerminalLaunch.prepare(profile, home: root)
                let directory = try ProviderTerminalLaunch.directory(profile, home: root)
                XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
                let environment = try ProviderTerminalLaunch.environment(profile, home: root, inheriting: [:])
                if provider == AntigravityProfile.providerID {
                    XCTAssertEqual(environment[AntigravityProfile.fileStorageKey], native ? nil : "1")
                } else if !(native && provider == "claude") {
                    XCTAssertNotNil(environment[ProviderConnection.global(provider).selector])
                }
            }
        }
        for id in ["../default", "/tmp/elsewhere", "named-account", ""] {
            let profile = ProviderLaunchProfile(providerID: "kimi", accountID: id, email: "", native: false)
            XCTAssertThrowsError(try ProviderTerminalLaunch.prepare(profile, home: root))
        }
        let badHome = ProviderLaunchProfile(providerID: "kimi", accountID: FleetAccount.defaultID,
                                           email: "", native: false, credentialHomeID: "../elsewhere")
        XCTAssertThrowsError(try ProviderTerminalLaunch.prepare(badHome, home: root))
    }

    @MainActor
    func testExplicitClaudeLaunchChecksTheChosenAccountWhileKeepingTheNativeDefault() throws {
        let home = try root(), suite = TestDefaults.suite("explicit-claude-launch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let native = ProviderLaunchProfile(providerID: "claude", accountID: UUID().uuidString,
                                           email: "native@example.test", native: true)
        let saved = ProviderLaunchProfile(providerID: "claude", accountID: UUID().uuidString,
            email: "saved@example.test", native: false, credentialHomeID: UUID().uuidString)
        defaults.set(try JSONEncoder().encode([saved]), forKey: ProviderTerminalLaunch.defaultsKey)
        let store = ProviderLaunchStore(defaults: defaults, home: home)
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("claude")
        try """
        #!/bin/sh
        [ "$1 $2" = "auth status" ] || exit 1
        if [ -z "$CLAUDE_CONFIG_DIR" ]; then
            printf '%s\\n' '{"loggedIn":true,"email":"native@example.test"}'
        else
            printf '%s\\n' '{"loggedIn":true,"email":"saved@example.test","orgId":"saved-org"}'
        fi
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let shell = ["PATH": bin.path + ":/usr/bin:/bin"]
        try ProviderTerminalLaunch.choose(native, home: home, environment: shell)
        let account = FleetAccount(id: saved.accountID, badgeIndex: 1, name: "Saved", email: saved.email, connections: [.global("claude")])
        let target = try store.terminalProfile(for: account, providerID: "claude")
        let overrides = shell.merging(["CLAUDE_CONFIG_DIR": "/other/home", "ANTHROPIC_API_KEY": "other-login"]) { _, override in override }
        let plan = try ProviderTerminalLaunch.plan("claude", arguments: [], home: home, environment: overrides,
                                                   explicitProfile: target)
        XCTAssertEqual(plan.environment["CLAUDE_CONFIG_DIR"], try ProviderTerminalLaunch.directory(saved, home: home).path)
        XCTAssertNil(plan.environment["ANTHROPIC_API_KEY"])
        try ProviderTerminalLaunch.validateClaudeLogin(plan, expected: .init(email: saved.email, organizationID: "saved-org"))
        XCTAssertThrowsError(try ProviderTerminalLaunch.validateClaudeLogin(plan,
            expected: .init(email: saved.email, organizationID: "other-org")))
        XCTAssertEqual(try ProviderTerminalLaunch.read("claude", home: home), native)
        XCTAssertTrue(store.selected.isEmpty)

        let nativeAccount = FleetAccount(id: native.accountID, badgeIndex: 0, name: "Native", email: native.email,
                                        connections: [.global("claude")])
        let nativeTarget = try store.terminalProfile(for: nativeAccount, providerID: "claude")
        let nativePlan = try ProviderTerminalLaunch.plan("claude", arguments: [], home: home, environment: overrides,
                                                         explicitProfile: nativeTarget)
        XCTAssertNil(nativePlan.environment["CLAUDE_CONFIG_DIR"])
        try ProviderTerminalLaunch.validateClaudeLogin(nativePlan, expected: nil)
    }

    @MainActor
    func testNativeClaudeCommandSymlinkStaysTheCommandAndSwitchOnlyChangesTheEnvironment() throws {
        let home = try root()
        let bin = home.appendingPathComponent(".local/bin")
        let executable = home.appendingPathComponent(".local/share/claude/versions/2.1.0")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        [ "$1 $2" = "auth status" ] || exit 1
        if [ -n "$CLAUDE_CONFIG_DIR" ]; then
            printf '%s\\n' '{"loggedIn":true,"email":"saved@example.test","orgId":"saved-org"}'
        else
            printf '%s\\n' '{"loggedIn":true,"email":"native@example.test"}'
        fi
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let command = bin.appendingPathComponent("claude")
        try FileManager.default.createSymbolicLink(at: command, withDestinationURL: executable)
        let profile = ProviderLaunchProfile(providerID: "claude", accountID: UUID().uuidString,
                                            email: "saved@example.test", native: false)
        let environment = ["PATH": bin.path + ":/usr/bin:/bin", "SHELL": "/bin/zsh"]

        try ProviderTerminalLaunch.choose(profile, home: home, environment: environment)
        try ShellLaunchEnvironment.install(home: home)
        let directory = try ProviderTerminalLaunch.directory(profile, home: home)
        XCTAssertEqual(ShellLaunchEnvironment.values(home: home), ["CLAUDE_CONFIG_DIR": directory.path])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: command.path), executable.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".zlogin").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/share/ai-fleet").path))

        let ordinary = try ProviderTerminalLaunch.plan("claude", arguments: [], home: home, environment: environment)
        XCTAssertNil(ordinary.profile, "Ordinary commands are never rerouted by Fleet")
        XCTAssertEqual(ordinary.environment, environment)
        let oneOff = try ProviderTerminalLaunch.plan("claude", arguments: [], home: home, environment: environment,
                                                    explicitProfile: profile)
        try ProviderTerminalLaunch.validateClaudeLogin(oneOff, expected: .init(email: profile.email, organizationID: "saved-org"))
        XCTAssertEqual(oneOff.executable.resolvingSymlinksInPath(), executable)
        XCTAssertEqual(oneOff.environment["CLAUDE_CONFIG_DIR"], directory.path)

        let native = ProviderLaunchProfile(providerID: "claude", accountID: UUID().uuidString,
                                           email: "native@example.test", native: true)
        try ProviderTerminalLaunch.choose(native, home: home, environment: environment)
        XCTAssertEqual(ShellLaunchEnvironment.values(home: home), [:],
                       "The native Claude default keeps CLAUDE_CONFIG_DIR unset and its Keychain item")
        XCTAssertEqual(try ProviderTerminalLaunch.read("claude", home: home), native)
    }

    func testShellSwitchAffectsOnlyNextInvocationAndPreservesExistingProcess() throws {
        let root = try root()
        let bin = root.appendingPathComponent("native-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let environment = ["PATH": bin.path + ":/usr/bin:/bin"]
        for provider in ProviderTerminalLaunch.shellSwitchProviders {
            let selector = ProviderConnection.global(provider).selector
            let executable = bin.appendingPathComponent(provider)
            try "#!/bin/sh\nprintf '%s\\n' \"$\(selector)\"\nIFS= read -r next\nprintf '%s\\n' \"$\(selector)\"\n"
                .write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            let first = ProviderLaunchProfile(providerID: provider, accountID: UUID().uuidString, email: "old@example.test", native: true)
            let next = ProviderLaunchProfile(providerID: provider, accountID: UUID().uuidString, email: "new@example.test", native: false)
            try ProviderTerminalLaunch.choose(first, home: root, environment: environment)
            XCTAssertNil(ShellLaunchEnvironment.values(home: root)[selector], "A native default exports nothing")
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = executable
            process.environment = environment.merging(ShellLaunchEnvironment.values(home: root)) { _, new in new }
            process.standardInput = input; process.standardOutput = output
            try process.run()
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            try ProviderTerminalLaunch.choose(next, home: root, environment: environment)
            XCTAssertTrue(process.isRunning)
            let directory = try ProviderTerminalLaunch.directory(next, home: root)
            XCTAssertEqual(ShellLaunchEnvironment.values(home: root)[selector], directory.path)
            try input.fileHandleForWriting.write(contentsOf: Data("continue\n".utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            let observed = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
            XCTAssertEqual(observed, "\n\n", "A running process keeps the environment it started with")
            XCTAssertEqual(process.terminationStatus, 0)
        }
    }

    func testStoredQwenSelectionExportsNothingBecauseQwenHasNoSwitch() throws {
        let root = try root()
        let profile = ProviderLaunchProfile(providerID: "qwen", accountID: UUID().uuidString, email: "q@example.test", native: false)
        // A selection left by an older version; written directly so the test needs no installed Qwen.
        try ProviderTerminalLaunch.prepare(profile, home: root)
        try CodexTerminalLaunch.atomicWrite(JSONEncoder().encode(profile),
                                            to: ProviderTerminalLaunch.selectionURL("qwen", home: root), mode: 0o600)
        XCTAssertEqual(try ProviderTerminalLaunch.read("qwen", home: root)?.accountID, profile.accountID)
        XCTAssertFalse(ProviderTerminalLaunch.switchProviders.contains("qwen"))
        XCTAssertNil(ShellLaunchEnvironment.values(home: root)["QWEN_HOME"])
    }

    func testCredentialHomesStaySeparateAndExistingSettingsAreNeverOverwritten() throws {
        let root = try root()
        let native = root.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: native.appendingPathComponent("projects"), withIntermediateDirectories: true)
        try Data("saved conversation".utf8).write(to: native.appendingPathComponent("projects/history"))
        try Data("native credentials".utf8).write(to: native.appendingPathComponent(".credentials.json"))
        let profile = ProviderLaunchProfile(providerID: "claude", accountID: UUID().uuidString, email: "test@example.test", native: false)
        try ProviderTerminalLaunch.prepare(profile, home: root)
        let directory = try ProviderTerminalLaunch.directory(profile, home: root)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("projects/history")), "saved conversation")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".credentials.json").path))
        try Data("independent settings".utf8).write(to: directory.appendingPathComponent("settings.json"))
        try ProviderTerminalLaunch.prepare(profile, home: root)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("settings.json")), "independent settings")
        XCTAssertEqual(try String(contentsOf: native.appendingPathComponent(".credentials.json")), "native credentials")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("projects"))
        try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("projects").path, withDestinationPath: "/unrelated/history")
        XCTAssertThrowsError(try ProviderTerminalLaunch.prepare(profile, home: root))
    }

    @MainActor
    func testDefaultSelectionsPersistIndependentlyAndRemovingOneAccountPreservesOtherDefaults() throws {
        let root = try root(), suite = TestDefaults.suite("provider-switch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let accounts = AccountStore(defaults: defaults, homeDirectory: root)
        let first = accounts.add(email: "one@example.test"), second = accounts.add(email: "two@example.test")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["qwen", "kimi"] {
            let file = bin.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let store = ProviderLaunchStore(defaults: defaults, home: root)
        let global = LocalProviderAuth.signedOut.status(for: ProviderCatalog.qwen)
        store.switchAccount(first, providerID: "qwen", global: global, environment: ["PATH": bin.path])
        store.switchAccount(second, providerID: "kimi", global: global, environment: ["PATH": bin.path])
        XCTAssertEqual(store.selected, ["qwen": first.id, "kimi": second.id])
        let restored = ProviderLaunchStore(defaults: defaults, home: root)
        XCTAssertEqual(restored.selected, store.selected)
        try restored.forget(first.id)
        XCTAssertEqual(restored.selected, ["kimi": second.id])
        XCTAssertNil(try ProviderTerminalLaunch.read("qwen", home: root))
        XCTAssertEqual(try ProviderTerminalLaunch.read("kimi", home: root)?.accountID, second.id)
    }

    func testCredentialRedirectsAreRejectedWithoutReplacingThem() throws {
        let root = try root()
        for (provider, credential) in [("claude", ".credentials.json"), ("kimi", "config.toml"),
                                       ("qwen", "oauth_creds.json")] {
            let profile = ProviderLaunchProfile(providerID: provider, accountID: UUID().uuidString,
                                                email: "test@example.test", native: false)
            try ProviderTerminalLaunch.prepare(profile, home: root)
            let directory = try ProviderTerminalLaunch.directory(profile, home: root)
            let target = directory.appendingPathComponent(credential)
            try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: "/unrelated/credentials")
            XCTAssertThrowsError(try ProviderTerminalLaunch.validateCredentialPaths(profile, home: root))
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.path), "/unrelated/credentials")
        }
    }

    @MainActor
    func testIndependentProviderLimitsCannotBorrowAnotherAccountsIdentityOrWindows() {
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        let first = ProviderConnection(id: "first", providerID: "claude", configDirectory: "/fixture/first", globalAssociation: true)
        let second = ProviderConnection(id: "second", providerID: "claude", configDirectory: "/fixture/second", globalAssociation: true)
        let measured = ProviderStatus(id: "claude", name: "Claude", state: .ok, detail: "Measured", lastUpdated: Date(),
            remainingPercent: 80, limitWindows: [ProviderLimitWindow(id: "5h", label: "5h", remainingPercent: 80, resetAt: nil)],
            account: ProviderAccountIdentity(email: "first@example.test", organizationID: nil, organizationName: nil, subscriptionType: "team"))
        service.applyScopedStatus(measured, connection: first, expectedEmail: "first@example.test")
        service.applyScopedStatus(measured, connection: second, expectedEmail: "second@example.test")
        XCTAssertEqual(service.subscriptions.first { $0.id == first.statusID }?.remainingPercent, 80)
        let wrong = service.subscriptions.first { $0.id == second.statusID }
        XCTAssertNil(wrong?.remainingPercent)
        XCTAssertTrue(wrong?.limitWindows.isEmpty == true)
        XCTAssertEqual(wrong?.authentication, .unknown)
        let legacy = ProviderConnection.global("claude")
        service.applyScopedStatus(measured, connection: first, expectedEmail: "first@example.test", presentation: legacy)
        XCTAssertEqual(service.subscriptions.first { $0.id == legacy.statusID }?.remainingPercent, 80,
                       "An existing native-default connection keeps its original row identity after independent login")
    }

    func testRetiredShimsAndLoginLineAreRemovedWithoutTouchingOtherFiles() throws {
        let home = try root()
        let owned = home.appendingPathComponent(".local/share/ai-fleet/bin")
        let legacy = home.appendingPathComponent(".local/bin")
        for folder in [owned, legacy] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try "#!/bin/sh\n\(CodexTerminalLaunch.shimMarker)\nexec /Applications/AIFleet.app/Contents/MacOS/AIFleet --fleet-codex \"$@\"\n"
            .write(to: owned.appendingPathComponent("codex"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\n\(ProviderTerminalLaunch.marker)\nexec AIFleet --fleet-provider claude \"$@\"\n"
            .write(to: owned.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\n\(ProviderTerminalLaunch.marker)\nexec AIFleet --fleet-provider gemini \"$@\"\n"
            .write(to: owned.appendingPathComponent("gemini"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\n\(ProviderTerminalLaunch.marker)\nexec AIFleet --fleet-provider kimi \"$@\"\n"
            .write(to: legacy.appendingPathComponent("kimi"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexec other\n".write(to: legacy.appendingPathComponent("codex"), atomically: true, encoding: .utf8)
        let login = home.appendingPathComponent(".zlogin")
        try (ShellLaunchEnvironment.legacyLoginLine + "\n").write(to: login, atomically: true, encoding: .utf8)

        try ShellLaunchEnvironment.install(home: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/share/ai-fleet").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("kimi").path))
        XCTAssertEqual(try String(contentsOf: legacy.appendingPathComponent("codex"), encoding: .utf8), "#!/bin/sh\nexec other\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: login.path))

        let mixed = "export EDITOR=vim\n" + ShellLaunchEnvironment.legacyLoginLine + "\nalias ll='ls -l'\n"
        try mixed.write(to: login, atomically: true, encoding: .utf8)
        ShellLaunchEnvironment.removeLegacyCommandIntegration(home: home)
        XCTAssertEqual(try String(contentsOf: login, encoding: .utf8), "export EDITOR=vim\nalias ll='ls -l'\n")
    }

    /// Runs the generated hook in a real zsh: it exports only what Switch selected, leaves the
    /// user's own values and PATH alone, and follows later switches at the next prompt.
    func testShellHookExportsSelectionsAndRespectsUserValues() throws {
        let home = try root()
        try ShellLaunchEnvironment.install(home: home)
        let env = ShellLaunchEnvironment.environmentFile(home: home).path
        let script = """
            source "$HOME/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh"
            print -r -- "1:${CODEX_HOME-unset}:${CLAUDE_CONFIG_DIR-unset}"
            print -r -- 'CODEX_HOME=/profiles/codex' > '\(env)'
            print -r -- 'CLAUDE_CONFIG_DIR=/profiles/claude' >> '\(env)'
            print -r -- 'PATH=/evil' >> '\(env)'
            print -r -- 'GEMINI_CLI_HOME=/profiles/retired' >> '\(env)'
            export GEMINI_CLI_HOME=/profiles/old AI_FLEET_SET_GEMINI_CLI_HOME=/profiles/old
            _ai_fleet_apply
            print -r -- "2:$CODEX_HOME:$CLAUDE_CONFIG_DIR:$PATH"
            print -r -- "3:$(/bin/sh -c 'printf %s "$CODEX_HOME"')"
            print -r -- "retired:${GEMINI_CLI_HOME-unset}:${AI_FLEET_SET_GEMINI_CLI_HOME-unset}"
            export GEMINI_CLI_HOME=/mine
            export CLAUDE_CONFIG_DIR=/mine
            : > '\(env)'
            _ai_fleet_apply
            print -r -- "4:${CODEX_HOME-unset}:${CLAUDE_CONFIG_DIR-unset}"
            print -r -- "manual:$GEMINI_CLI_HOME"
            """
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", script]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = output
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), """
            1:unset:unset
            2:/profiles/codex:/profiles/claude:/usr/bin:/bin
            3:/profiles/codex
            retired:unset:unset
            4:unset:/mine
            manual:/mine

            """)
        XCTAssertTrue(ShellLaunchEnvironment.isHookLoaded(home: home))
    }
}
