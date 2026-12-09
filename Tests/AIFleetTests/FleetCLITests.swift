import Foundation
import XCTest
@testable import AIFleet

final class FleetCLITests: XCTestCase {
    @MainActor
    func testResolveProviderAcceptsAliasesAndRejectsUnknown() {
        XCTAssertEqual(FleetCLI.resolveProvider("codex"), "codex")
        XCTAssertEqual(FleetCLI.resolveProvider("CODEX"), "codex")
        XCTAssertEqual(FleetCLI.resolveProvider("claude"), "claude")
        XCTAssertEqual(FleetCLI.resolveProvider("agy"), AntigravityProfile.providerID)
        XCTAssertEqual(FleetCLI.resolveProvider("antigravity"), AntigravityProfile.providerID)
        XCTAssertEqual(FleetCLI.resolveProvider("kimi"), "kimi")
        XCTAssertNil(FleetCLI.resolveProvider("qwen"))
        XCTAssertNil(FleetCLI.resolveProvider("glm"))
        XCTAssertNil(FleetCLI.resolveProvider("grok"))
        XCTAssertNil(FleetCLI.resolveProvider(""))
    }

    @MainActor
    func testResolveAccountMatchesBadgesAliasesEmailsAndNames() {
        let alpha = FleetAccount(id: "acc-alpha", badgeIndex: 0, name: "Personal", email: "alex@personal.test", connections: [.global("codex")])
        let beta = FleetAccount(id: "acc-beta", badgeIndex: 1, name: "Work", email: "alex@work.test", connections: [.global("codex")])
        let gamma = FleetAccount(id: "acc-gamma", badgeIndex: 2, name: "Team", email: "team@company.test", connections: [.global("codex")])
        let candidates = [alpha, beta, gamma]

        // Greek badges, ASCII letters, names, 1-based numbers, IDs.
        XCTAssertEqual(FleetCLI.resolveAccount("α", in: candidates)?.id, "acc-alpha")
        XCTAssertEqual(FleetCLI.resolveAccount("a", in: candidates)?.id, "acc-alpha")
        XCTAssertEqual(FleetCLI.resolveAccount("alpha", in: candidates)?.id, "acc-alpha")
        XCTAssertEqual(FleetCLI.resolveAccount("1", in: candidates)?.id, "acc-alpha")
        XCTAssertEqual(FleetCLI.resolveAccount("β", in: candidates)?.id, "acc-beta")
        XCTAssertEqual(FleetCLI.resolveAccount("B", in: candidates)?.id, "acc-beta")
        XCTAssertEqual(FleetCLI.resolveAccount("beta", in: candidates)?.id, "acc-beta")
        XCTAssertEqual(FleetCLI.resolveAccount("2", in: candidates)?.id, "acc-beta")
        XCTAssertEqual(FleetCLI.resolveAccount("acc-gamma", in: candidates)?.id, "acc-gamma")

        // Exact email and name.
        XCTAssertEqual(FleetCLI.resolveAccount("alex@work.test", in: candidates)?.id, "acc-beta")
        XCTAssertEqual(FleetCLI.resolveAccount("WORK", in: candidates)?.id, "acc-beta")

        // Unique email prefix matches; ambiguous prefix returns nil.
        XCTAssertEqual(FleetCLI.resolveAccount("team@", in: candidates)?.id, "acc-gamma")
        XCTAssertNil(FleetCLI.resolveAccount("alex@", in: candidates))
        XCTAssertNil(FleetCLI.resolveAccount("unknown", in: candidates))
        XCTAssertNil(FleetCLI.resolveAccount("   ", in: candidates))
    }

    @MainActor
    func testConnectionActionPolicyOffersSignInAgainForExpiredClaudeCredentials() {
        let account = FleetAccount(id: "claude-1", badgeIndex: 0, name: "Work", email: "alex@work.test", connections: [.global("claude")])
        let connection = account.connection(for: "claude")!
        let expired = ProviderStatus(id: "claude", name: "Claude", state: .offline, detail: "Sign in again",
                                     lastUpdated: Date(), authentication: .signedIn, quotaState: .unavailable,
                                     quotaFailure: .credentialsExpired)
        let service = StatusService(session: URLSession(configuration: .ephemeral)) { _ in expired }
        let policy = ConnectionActionPolicy.resolve(account: account, connection: connection, status: expired,
                                                    isCurrentCLI: false, isSetup: false, service: service)
        XCTAssertEqual(policy.primaryAuth, .signInAgainAndSignOut)
        XCTAssertTrue(policy.canSwitch)
    }

    @MainActor
    func testConnectionActionPolicyOffersSwitchForNativeMatchedCodexBeforeManualSave() {
        let suite = TestDefaults.suite("codex-policy")
        let defaults = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite, from: defaults) }

        let account = FleetAccount(id: "codex-1", badgeIndex: 0, name: "Work", email: "alex@work.test", connections: [.global("codex")])
        let connection = account.connection(for: "codex")!
        let identity = ProviderAccountIdentity(email: "alex@work.test", organizationID: nil,
                                               organizationName: nil, subscriptionType: nil)
        let signedIn = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Ready",
                                      lastUpdated: Date(), account: identity,
                                      authentication: .signedIn, quotaState: .available)
        let service = StatusService(session: URLSession(configuration: .ephemeral)) { _ in signedIn }
        service.codex = signedIn
        let codex = CodexMonitoringStore(defaults: defaults)

        let policy = ConnectionActionPolicy.resolve(account: account, connection: connection, status: signedIn,
                                                    isCurrentCLI: false, isSetup: false, codex: codex, service: service)
        XCTAssertTrue(policy.canSwitch, "Native Codex account matching global email should be switchable without manual Save Login")
        XCTAssertTrue(policy.canSaveCodexLogin)
    }

    func testShellHookDefinesAIFleetHelperAndParsesInZsh() throws {
        XCTAssertTrue(ShellLaunchEnvironment.hook.contains("ai-fleet()"))
        XCTAssertTrue(ShellLaunchEnvironment.hook.contains("--fleet-cli"))
        XCTAssertTrue(ShellLaunchEnvironment.hook.contains("_ai_fleet_apply"))
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("ai-fleet-hook-\(UUID().uuidString).zsh")
        defer { try? FileManager.default.removeItem(at: script) }
        try ShellLaunchEnvironment.hook.write(to: script, atomically: true, encoding: .utf8)
        let check = LocalCommandReader.read(executableURL: URL(fileURLWithPath: "/bin/zsh"),
                                            arguments: ["-n", script.path], timeout: 5)
        XCTAssertEqual(check?.exitCode, 0, "ai-fleet.zsh must pass zsh syntax check")
    }
}
