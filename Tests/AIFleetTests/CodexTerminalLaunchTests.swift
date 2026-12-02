import Foundation
import XCTest
@testable import AIFleet

final class CodexTerminalLaunchTests: XCTestCase {
    private struct Fixture {
        let home: URL
        let native: URL
        let environment: [String: String]
        let alpha: CodexLaunchSelection
        let beta: CodexLaunchSelection
        var app: URL { home.appendingPathComponent("Applications/AI Fleet.app") }
    }

    private func fixture() throws -> Fixture {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        let alpha = CodexLaunchSelection(accountID: UUID().uuidString, profileID: UUID().uuidString,
                                         email: "alpha@example.test", workspaceID: "alpha", usesStandardHome: false)
        let beta = CodexLaunchSelection(accountID: UUID().uuidString, profileID: UUID().uuidString,
                                        email: "beta@example.test", workspaceID: "beta", usesStandardHome: true)
        let standard = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: standard, withIntermediateDirectories: true)
        try Data("model = \"fixture\"\n".utf8).write(to: standard.appendingPathComponent("config.toml"))
        for name in ["sessions", "skills", "plugins", "rules", "thread-writer-locks"] {
            try FileManager.default.createDirectory(at: standard.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("retained \(name)".utf8).write(to: standard.appendingPathComponent(name + "/retained"))
        }
        try Data("shared history".utf8).write(to: standard.appendingPathComponent("history.jsonl"))
        for selection in [alpha, beta] {
            let directory = try CodexTerminalLaunch.profileDirectory(selection, home: home)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let claims = try JSONSerialization.data(withJSONObject: ["email": selection.email]).base64EncodedString()
            let data = try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": "fixture",
                "account_id": selection.workspaceID, "id_token": "x.\(claims).y"]])
            try data.write(to: directory.appendingPathComponent("auth.json"))
            if selection.usesStandardHome { try data.write(to: standard.appendingPathComponent("auth.json")) }
        }
        let bin = home.appendingPathComponent("native-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let native = bin.appendingPathComponent("codex")
        try """
        #!/bin/sh
        printf '%s\\n' "$CODEX_HOME"
        IFS= read -r next
        printf '%s\\n' "$CODEX_HOME"
        cat "$CODEX_HOME/auth.json"
        """.write(to: native, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: native.path)
        return Fixture(home: home, native: native, environment: ["PATH": bin.path + ":/usr/bin:/bin"], alpha: alpha, beta: beta)
    }

    func testChoosingNextAccountLeavesRunningProcessAndBothCredentialBundlesUnchanged() throws {
        let f = try fixture()
        let standard = f.home.appendingPathComponent(".codex")
        let sharedAuth = standard.appendingPathComponent("auth.json")
        let betaAuth = try Data(contentsOf: sharedAuth)
        let alphaHome = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        let alphaAuth = try Data(contentsOf: alphaHome.appendingPathComponent("auth.json"))
        try CodexTerminalLaunch.choose(f.beta, home: f.home, environment: f.environment)
        XCTAssertEqual(ShellLaunchEnvironment.values(home: f.home), [:],
                       "The account owning the standard home keeps the native default")
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = f.native
        process.environment = f.environment.merging(["CODEX_HOME": standard.path]) { _, new in new }
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }

        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        XCTAssertTrue(process.isRunning, "Selecting the next account must never stop an existing process")
        XCTAssertEqual(ShellLaunchEnvironment.values(home: f.home),
                       ["CODEX_HOME": alphaHome.path, "CODEX_SQLITE_HOME": standard.path])
        XCTAssertEqual(try String(contentsOf: ShellLaunchEnvironment.environmentFile(home: f.home), encoding: .utf8),
                       "CODEX_HOME=\(alphaHome.path)\nCODEX_SQLITE_HOME=\(standard.path)\n")
        XCTAssertEqual(try Data(contentsOf: sharedAuth), betaAuth)
        XCTAssertEqual(try Data(contentsOf: alphaHome.appendingPathComponent("auth.json")), alphaAuth)
        try input.fileHandleForWriting.write(contentsOf: Data("continue\n".utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let observed = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
        XCTAssertTrue(observed.hasPrefix(standard.path + "\n" + standard.path + "\n"))
        XCTAssertTrue(observed.hasSuffix(String(data: betaAuth, encoding: .utf8)!))
        XCTAssertEqual(process.terminationStatus, 0)

        try CodexTerminalLaunch.choose(f.beta, home: f.home, environment: f.environment)
        XCTAssertEqual(ShellLaunchEnvironment.values(home: f.home), [:])
    }

    func testSwitchBackToMigratedDefaultAccountUsesItsStandardLogin() throws {
        let f = try fixture()
        let personal = CodexLaunchSelection(accountID: FleetAccount.defaultID, profileID: f.beta.profileID,
                                            email: f.beta.email, workspaceID: f.beta.workspaceID, usesStandardHome: true)
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        try CodexTerminalLaunch.choose(personal, home: f.home, environment: f.environment)

        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), personal)
        XCTAssertEqual(try String(contentsOf: ShellLaunchEnvironment.environmentFile(home: f.home)), "")

        for (accountID, profileID) in [("unknown", personal.profileID), (personal.accountID, "default")] {
            let invalid = CodexLaunchSelection(accountID: accountID, profileID: profileID,
                                               email: personal.email, workspaceID: personal.workspaceID, usesStandardHome: true)
            XCTAssertThrowsError(try CodexTerminalLaunch.choose(invalid, home: f.home, environment: f.environment))
        }
        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), personal)
    }

    func testSharedHistorySettingsAndSkillsRemainAvailableAndOldProfileAssetsArePreserved() throws {
        let f = try fixture()
        let profile = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        let oldSkills = profile.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: oldSkills, withIntermediateDirectories: true)
        try Data("old profile skill".utf8).write(to: oldSkills.appendingPathComponent("original"))
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent("history.jsonl")), "shared history")
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent("sessions/retained")), "retained sessions")
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent(".fleet-before-shared/skills/original")), "old profile skill")
        let config = f.home.appendingPathComponent(".codex/config.toml")
        try "model = \"changed\"\n".write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent("config.toml")), "model = \"changed\"\n")
        XCTAssertTrue(CodexTerminalLaunch.isSharedConfig(profile.appendingPathComponent("config.toml"), home: f.home))
        try CodexTerminalLaunch.prepareSharedState(directory: profile, home: f.home)
        XCTAssertEqual(try String(contentsOf: profile.appendingPathComponent(".fleet-before-shared/skills/original")), "old profile skill")
    }

    @MainActor
    func testExplicitAccountKeepsDefaultSelectionAndUsesItsSavedWorkspace() throws {
        let f = try fixture()
        let suite = TestDefaults.suite("explicit-codex-launch")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let profile = CodexMonitoringProfile(id: f.alpha.profileID, label: "Alpha", accountID: f.alpha.accountID)
        defaults.set(try JSONEncoder().encode([profile]), forKey: "codex.monitoringProfiles")
        let root = CodexTerminalLaunch.support(home: f.home).appendingPathComponent("CodexProfiles")
        let store = CodexMonitoringStore(defaults: defaults, root: root)
        let alpha = FleetAccount(id: f.alpha.accountID, badgeIndex: 0, name: "Alpha", email: f.alpha.email,
                                 connections: [.global("codex")])
        try CodexTerminalLaunch.choose(f.beta, home: f.home, environment: f.environment)
        let selection = try store.terminalSelection(for: alpha, home: f.home)
        var environment = f.environment
        environment["CODEX_HOME"] = f.home.appendingPathComponent(".codex").path
        environment["OPENAI_API_KEY"] = "other-login"
        let plan = try CodexTerminalLaunch.plan(arguments: [], home: f.home, environment: environment,
                                               explicitSelection: selection)
        XCTAssertEqual(plan.directory, try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home))
        XCTAssertEqual(plan.environment["CODEX_HOME"], plan.directory.path)
        XCTAssertNil(plan.environment["OPENAI_API_KEY"])
        XCTAssertTrue(plan.arguments.contains("--no-daemon"))
        XCTAssertTrue(plan.arguments.contains("forced_chatgpt_workspace_id=\"alpha\""))
        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), f.beta)

        let beta = FleetAccount(id: f.beta.accountID, badgeIndex: 1, name: "Beta", email: f.beta.email,
                                connections: [.global("codex")])
        XCTAssertTrue(try store.terminalSelection(for: beta, home: f.home).usesStandardHome)
        try Data(contentsOf: f.home.appendingPathComponent(".codex/auth.json"))
            .write(to: plan.directory.appendingPathComponent("auth.json"))
        XCTAssertThrowsError(try CodexTerminalLaunch.plan(arguments: [], home: f.home, environment: environment,
                                                           explicitSelection: selection))
    }

    func testSavedCopyIsNeverUsedWhileTheStandardHomeHoldsThatAccount() throws {
        let f = try fixture()
        let standard = f.home.appendingPathComponent(".codex")
        let alphaHome = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        let envFile = ShellLaunchEnvironment.environmentFile(home: f.home)
        let routed = "CODEX_HOME=\(alphaHome.path)\nCODEX_SQLITE_HOME=\(standard.path)\n"
        XCTAssertEqual(try String(contentsOf: envFile, encoding: .utf8), routed)

        // The standard home now holds alpha, e.g. after `codex login` in an ordinary terminal.
        let alphaAuth = try Data(contentsOf: alphaHome.appendingPathComponent("auth.json"))
        try alphaAuth.write(to: standard.appendingPathComponent("auth.json"))
        XCTAssertEqual(try CodexTerminalLaunch.credentialDirectory(f.alpha, home: f.home), standard)
        XCTAssertEqual(try CodexTerminalLaunch.plan(arguments: [], home: f.home, environment: f.environment,
                                                   explicitSelection: f.alpha).directory, standard)

        try Data("{\"tokens\":".utf8).write(to: standard.appendingPathComponent("auth.json"))
        XCTAssertThrowsError(try CodexTerminalLaunch.plan(arguments: [], home: f.home, environment: f.environment,
                                                         explicitSelection: f.alpha)) {
            XCTAssertEqual($0 as? CodexTerminalLaunch.Failure, .standardLoginUnreadable)
        }
        try ShellLaunchEnvironment.write(home: f.home)
        XCTAssertEqual(try String(contentsOf: envFile, encoding: .utf8), routed,
                       "Terminals keep the last routing while the standard login cannot be read")

        try alphaAuth.write(to: standard.appendingPathComponent("auth.json"))
        try ShellLaunchEnvironment.write(home: f.home)
        XCTAssertEqual(try String(contentsOf: envFile, encoding: .utf8), "",
                       "New terminals use the standard home once it holds the selected account")
    }

    func testOrdinaryCommandsRunNativelyAndOnlyExplicitLaunchesAreRouted() throws {
        let f = try fixture()
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        for args in [[], ["resume", "--last"], ["agents"], ["-c", "model=\"fixture\"", "app-server"], ["--version"]] {
            let plan = try CodexTerminalLaunch.plan(arguments: args, home: f.home, environment: f.environment)
            XCTAssertFalse(plan.routed)
            XCTAssertEqual(plan.arguments, args)
            XCTAssertEqual(plan.environment, f.environment)
            XCTAssertEqual(plan.executable, f.native)
        }
        let sqliteHome = f.home.appendingPathComponent(".codex").path
        let explicit = try CodexTerminalLaunch.plan(arguments: ["resume", "retained-session"], home: f.home,
                                                   environment: f.environment, explicitSelection: f.alpha)
        XCTAssertTrue(explicit.routed)
        XCTAssertTrue(explicit.arguments.contains("--no-daemon"))
        XCTAssertTrue(explicit.arguments.contains("sqlite_home=\"\(sqliteHome)\""),
                      "sqlite_home must be an absolute TOML path without JSON slash escapes")
        XCTAssertThrowsError(try CodexTerminalLaunch.plan(arguments: ["-c", "cli_auth_credentials_store=keyring"], home: f.home,
                                                         environment: f.environment, explicitSelection: f.alpha))
    }

    func testUnrelatedCommandsStayUntouchedAndRedirectedCredentialsCannotBeSelected() throws {
        let f = try fixture()
        let command = f.home.appendingPathComponent(".local/bin/codex")
        try FileManager.default.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unrelated executable".utf8).write(to: command)
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        try ShellLaunchEnvironment.install(home: f.home)
        XCTAssertEqual(try String(contentsOf: command), "unrelated executable")
        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), f.alpha)
        try FileManager.default.removeItem(at: CodexTerminalLaunch.selectionURL(home: f.home))
        let profile = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        let auth = profile.appendingPathComponent("auth.json")
        try FileManager.default.moveItem(at: auth, to: profile.appendingPathComponent("retained-auth"))
        try FileManager.default.createSymbolicLink(at: auth, withDestinationURL: profile.appendingPathComponent("retained-auth"))
        XCTAssertThrowsError(try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment))
        XCTAssertNil(try CodexTerminalLaunch.readSelection(home: f.home))
    }

    func testSessionMarkerBlocksCredentialChangesWhileSelectionRemainsAllowed() throws {
        let f = try fixture()
        let profile = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        _ = try CodexTerminalLaunch.registerSession(directory: profile)
        XCTAssertThrowsError(try CodexCredentialSwitch.checkLegacyConsumers(profile))
        let marker = profile.appendingPathComponent("FleetSessions/terminal-\(getpid()).pid")
        try Data("\(getpid())\nold-process-start\n".utf8).write(to: marker)
        XCTAssertNoThrow(try CodexCredentialSwitch.checkLegacyConsumers(profile), "A reused PID must not block another account's login")
        try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment)
        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), f.alpha)
    }

    func testWrongWorkspaceAndPartialProfilePreparationPreserveOriginalSelectionAndFiles() throws {
        let f = try fixture()
        try CodexTerminalLaunch.choose(f.beta, home: f.home, environment: f.environment)
        let wrong = CodexLaunchSelection(accountID: f.alpha.accountID, profileID: f.alpha.profileID,
                                         email: f.alpha.email, workspaceID: "another-workspace", usesStandardHome: false)
        XCTAssertThrowsError(try CodexTerminalLaunch.choose(wrong, home: f.home, environment: f.environment))
        let profile = try CodexTerminalLaunch.profileDirectory(f.alpha, home: f.home)
        let config = profile.appendingPathComponent("config.toml")
        try Data("retained original config".utf8).write(to: config)
        try FileManager.default.createSymbolicLink(atPath: profile.appendingPathComponent("skills").path,
                                                   withDestinationPath: "/unrelated/skills")
        XCTAssertThrowsError(try CodexTerminalLaunch.choose(f.alpha, home: f.home, environment: f.environment))
        XCTAssertEqual(try String(contentsOf: config), "retained original config")
        XCTAssertEqual(try CodexTerminalLaunch.readSelection(home: f.home), f.beta)
    }
}
