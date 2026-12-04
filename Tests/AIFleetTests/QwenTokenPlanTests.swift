import XCTest
@testable import AIFleet

final class QwenTokenPlanTests: XCTestCase {
    func testMonthlyUsageIsTheUsedFractionAndResetIsInMilliseconds() {
        let data = Data(#"{"per1MonthPercentage":0.25,"per1MonthResetTime":1798646400000,"hasQuotaData":true}"#.utf8)
        let status = QwenTokenPlan.decode(data, exitCode: 0)
        XCTAssertEqual(status.remainingPercent, 75)
        XCTAssertEqual(status.limitWindows.map(\.id), ["monthly"])
        XCTAssertEqual(status.limitWindows.first?.isQuotaCycle, true)
        XCTAssertEqual(status.resetAt, Date(timeIntervalSince1970: 1_798_646_400))
        XCTAssertEqual(status.quotaState, .available)
        XCTAssertEqual(status.authentication, .signedIn)
        XCTAssertNil(status.quotaFailureReason)
    }

    func testExhaustedPlanReadsAsExhausted() {
        let data = Data(#"{"per1MonthPercentage":1.2,"per1MonthResetTime":1798646400000,"hasQuotaData":true}"#.utf8)
        let status = QwenTokenPlan.decode(data, exitCode: 0)
        XCTAssertEqual(status.remainingPercent, 0)
        XCTAssertEqual(status.quotaState, .exhausted)
        XCTAssertEqual(status.state, .limited)
    }

    func testMissingConsoleLoginNamesTheCommandWithoutClaimingQwenSignOut() {
        let data = Data(#"{"error":{"code":3,"message":"No console access token found.","hint":"Run `bl auth login --console`."}}"#.utf8)
        let status = QwenTokenPlan.decode(data, exitCode: 3)
        XCTAssertEqual(status.authentication, .signedIn, "Qwen Code itself still works with its key")
        XCTAssertEqual(status.quotaFailure, .credentialsUnavailable)
        XCTAssertEqual(MenuConnectionState(status: status).detail, QwenTokenPlan.signInRequired)
        XCTAssertFalse(status.hasCurrentQuota)
    }

    func testNoQuotaDataAndInvalidOutputAreUnavailable() {
        let none = QwenTokenPlan.decode(Data(#"{"hasQuotaData":false}"#.utf8), exitCode: 0)
        XCTAssertNil(none.remainingPercent)
        XCTAssertEqual(none.quotaState, .unavailable)
        let broken = QwenTokenPlan.decode(Data("not json".utf8), exitCode: 1)
        XCTAssertEqual(broken.quotaFailure, .invalidResponse)
        let other = QwenTokenPlan.decode(Data(#"{"error":{"code":5,"message":"Gateway timeout"}}"#.utf8), exitCode: 5)
        XCTAssertEqual(other.quotaFailure, .unavailable)
    }

    func testMissingLoginReportedOnStderrStillNamesTheCommand() {
        let status = QwenTokenPlan.decode(Data(), exitCode: 3)
        XCTAssertEqual(status.quotaFailure, .credentialsUnavailable)
        XCTAssertEqual(MenuConnectionState(status: status).detail, QwenTokenPlan.signInRequired)
    }

    func testQuotaReadSkipsTheCLIUpdaterWithoutTouchingPath() {
        let environment = QwenTokenPlan.environment(["PATH": "/usr/bin", "HOME": "/h"])
        XCTAssertEqual(environment, ["PATH": "/usr/bin", "HOME": "/h", "NO_UPDATE_NOTIFIER": "1"])
    }

    func testReadingIsScopedToTheEffectiveBailianConfiguration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), custom = root.appendingPathComponent("custom")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".bailian"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        let config = home.appendingPathComponent(".bailian/config.json")
        try #"{"current":"work","profiles":{"work":{"console_site":"international"}}}"#.write(to: config, atomically: true, encoding: .utf8)
        let first = QwenTokenPlan.requestKey(environment: [:], home: home)
        try #"{"current":"home","profiles":{"work":{"console_site":"international"}}}"#.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(first, QwenTokenPlan.requestKey(environment: [:], home: home), "A profile switch is a new scope")
        XCTAssertNotEqual(QwenTokenPlan.requestKey(environment: [:], home: home),
                          QwenTokenPlan.requestKey(environment: ["BAILIAN_CONFIG_DIR": custom.path], home: home),
                          "BAILIAN_CONFIG_DIR selects another configuration")
        XCTAssertFalse(first.contains("international"))
    }

    func testBailianRateLimitOnStderrGoesThroughTheCooldown() {
        let stderr = Data(#"{"error":{"code":1,"http_status":429,"message":"Too many requests"}}"#.utf8)
        let limited = QwenTokenPlan.fetchResult(stdout: Data(), stderr: stderr, exitCode: 1)
        XCTAssertTrue(limited.rateLimited)
        let login = QwenTokenPlan.fetchResult(stdout: Data(), stderr: Data(#"{"error":{"code":3,"message":"No console access token found."}}"#.utf8), exitCode: 3)
        XCTAssertFalse(login.rateLimited)
        XCTAssertEqual(login.status.quotaFailure, .credentialsUnavailable)
        let other = QwenTokenPlan.fetchResult(stdout: Data(), stderr: Data(#"{"error":{"code":5,"http_status":503}}"#.utf8), exitCode: 5)
        XCTAssertFalse(other.rateLimited)
        XCTAssertEqual(other.status.quotaFailure, .unavailable)
    }

    func testOnlyTheBailianCLIIsRunEvenWhenAnotherBlComesFirst() {
        let unrelated = URL(fileURLWithPath: "/usr/local/bin/bl")
        let bailian = URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/bailian-cli/dist/bailian.mjs")
        XCTAssertEqual(QwenTokenPlan.bailianExecutable([unrelated, bailian]), bailian)
        XCTAssertNil(QwenTokenPlan.bailianExecutable([unrelated]))
    }

    func testMissingCLIIsShownAsAnInstallHint() {
        let status = QwenTokenPlan.status(QwenTokenPlan.missingCLI, reason: .cliMissing)
        XCTAssertEqual(MenuConnectionState(status: status).detail, QwenTokenPlan.missingCLI)
    }

    func testTokenPlanIsDetectedFromTheSelectedProviderEndpoint() {
        func settings(type: String, model: String, providers: [(String, String)]) -> Data {
            let entries = providers.map { ["id": $0.0, "baseUrl": $0.1, "envKey": "PLAN_KEY"] }
            return try! JSONSerialization.data(withJSONObject: [
                "security": ["auth": ["selectedType": type]],
                "model": ["name": model],
                "modelProviders": [type: entries]
            ])
        }
        let plan = "https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1"
        let payg = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        XCTAssertTrue(QwenTokenPlan.isTokenPlan(settings: settings(type: "openai", model: "qwen4-max",
                                                                   providers: [("qwen4-max", plan), ("other", payg)])))
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: settings(type: "openai", model: "other",
                                                                    providers: [("qwen4-max", plan), ("other", payg)])))
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: settings(type: "qwen-oauth", model: "qwen4-max",
                                                                    providers: [("qwen4-max", plan)])))
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: settings(type: "openai", model: "x",
                                                                    providers: [("x", "https://token-plan.example.test/v1")])))
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: Data("{}".utf8)))
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: settings(type: "openai", model: "missing",
                                                                    providers: [("qwen4-max", plan)])),
                       "An unmatched model never falls back to other entries")

        // Same model on two endpoints: model.baseUrl picks the route, as Qwen's picker does.
        func pinned(_ baseUrl: String) -> Data {
            try! JSONSerialization.data(withJSONObject: [
                "security": ["auth": ["selectedType": "openai"]],
                "model": ["name": "qwen4-max", "baseUrl": baseUrl],
                "modelProviders": ["openai": [["id": "qwen4-max", "baseUrl": payg], ["id": "qwen4-max", "baseUrl": plan + "/"]]]
            ])
        }
        XCTAssertFalse(QwenTokenPlan.isTokenPlan(settings: pinned(payg)))
        XCTAssertTrue(QwenTokenPlan.isTokenPlan(settings: pinned(plan)))
        XCTAssertEqual(QwenTokenPlan.planModels(settings: pinned(plan))?.models, [], "A model on both routes is not attributable")
        let selected = QwenTokenPlan.planModels(settings: settings(type: "openai", model: "qwen4-max",
                                                                   providers: [("qwen4-max", plan), ("other", payg)]))
        XCTAssertEqual(selected?.models, ["qwen4-max"])
        XCTAssertEqual(selected?.authType, "openai")

        // Authentication judges the same pinned route: only the plan entry has a key here.
        let keyed = try! JSONSerialization.data(withJSONObject: [
            "security": ["auth": ["selectedType": "openai"]],
            "model": ["name": "qwen4-max", "baseUrl": plan],
            "env": ["PLAN_KEY": "k"],
            "modelProviders": ["openai": [["id": "qwen4-max", "baseUrl": payg, "envKey": "PAYG_KEY"],
                                          ["id": "qwen4-max", "baseUrl": plan, "envKey": "PLAN_KEY"]]]
        ])
        XCTAssertEqual(QwenAuthReader.decodeSettings(keyed), .signedIn)
        XCTAssertTrue(QwenTokenPlan.isTokenPlan(settings: keyed))
    }

    func testBlankBaseURLUsesTheConfiguredModelRouteForLoginAndQuota() throws {
        for baseURL in ["", " \t\n"] {
            let data = try JSONSerialization.data(withJSONObject: [
                "security": ["auth": ["selectedType": "openai"]],
                "model": ["name": "qwen4-max", "baseUrl": baseURL],
                "env": ["PLAN_KEY": "fixture"],
                "modelProviders": ["openai": [
                    ["id": "other", "baseUrl": "https://dashscope.aliyuncs.com/v1", "envKey": "PAYG_KEY"],
                    ["id": "qwen4-max", "baseUrl": "https://token-plan.ap-southeast-1.maas.aliyuncs.com/v1", "envKey": "PLAN_KEY"]
                ]]
            ])
            XCTAssertEqual(QwenAuthReader.decodeSettings(data), .signedIn)
            XCTAssertTrue(QwenTokenPlan.isTokenPlan(settings: data))
        }
    }

    func testNodeScriptRunsThroughResolvedNodeWithoutChangingPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("lib/node_modules/bailian-cli/dist/bailian.mjs")
        let node = root.appendingPathComponent("bin/node")
        let bl = root.appendingPathComponent("bin/bl")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: node.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/usr/bin/env node\nconsole.log(1)\n".write(to: script, atomically: true, encoding: .utf8)
        try "#!/bin/sh\n".write(to: node, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: node.path)
        try FileManager.default.createSymbolicLink(at: bl, withDestinationURL: script)

        let command = try XCTUnwrap(QwenTokenPlan.command(bl: bl, node: QwenTokenPlan.nodeExecutable(for:)))
        XCTAssertEqual(command.executable.resolvingSymlinksInPath(), node.resolvingSymlinksInPath())
        XCTAssertEqual(command.arguments, [script.resolvingSymlinksInPath().path, "usage", "token-plan", "--output", "json"])
        XCTAssertNil(QwenTokenPlan.command(bl: bl, node: { _ in nil }), "A Node script without Node cannot run")
        XCTAssertNil(QwenTokenPlan.command(bl: nil, node: { _ in node }))
    }

    func testTokensLeftScaleThisMacsCycleUsageByTheUsedFraction() {
        XCTAssertEqual(QwenTokenPlan.estimateTokensLeft(localTokens: 2_000_000, usedFraction: 0.02), 98_000_000)
        XCTAssertNil(QwenTokenPlan.estimateTokensLeft(localTokens: 2_000_000, usedFraction: 0.004), "A rounded sub-1% fraction cannot be scaled")
        XCTAssertNil(QwenTokenPlan.estimateTokensLeft(localTokens: 0, usedFraction: 0.5))
        XCTAssertNil(QwenTokenPlan.estimateTokensLeft(localTokens: 10, usedFraction: 1))

        let data = Data(#"{"per1MonthPercentage":0.25,"per1MonthResetTime":1798646400000,"hasQuotaData":true}"#.utf8)
        var asked: Date?
        let status = QwenTokenPlan.decode(data, exitCode: 0, tokensSince: { asked = $0; return 1_000_000 })
        XCTAssertEqual(status.limitWindows.first?.estimatedTokensLeft, 3_000_000)
        XCTAssertEqual(asked, Date(timeIntervalSince1970: 1_798_646_400 - 31 * 86_400))
        XCTAssertNil(QwenTokenPlan.decode(data, exitCode: 0).limitWindows.first?.estimatedTokensLeft)
    }

    func testLocalTokensCountApiKeyRequestsInTheCycleOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try """
        {"timestamp":"2026-11-29T19:21:27.458Z","authType":"openai","model":"qwen4-max","totalTokens":100}
        {"timestamp":"2026-11-29T19:22:00Z","authType":"openai","model":"qwen4-max","totalTokens":50}
        {"timestamp":"2026-11-01T10:00:00.000Z","authType":"openai","model":"qwen4-max","totalTokens":1000}
        {"timestamp":"2026-11-29T19:23:00.000Z","authType":"qwen-oauth","model":"qwen4-max","totalTokens":7}
        not json
        """.write(to: root.appendingPathComponent("token-usage-2026-11.jsonl"), atomically: true, encoding: .utf8)
        try "{}".write(to: root.appendingPathComponent("other.jsonl"), atomically: true, encoding: .utf8)
        let start = ISO8601DateFormatter().date(from: "2026-11-20T00:00:00Z")!
        XCTAssertEqual(QwenTokenPlan.localTokens(since: start, authType: "openai", models: ["qwen4-max"], directory: root), 150)
        XCTAssertEqual(QwenTokenPlan.localTokens(since: start, authType: "openai", models: ["other"], directory: root), 0,
                       "Traffic to models outside the plan is not plan usage")
        XCTAssertEqual(QwenTokenPlan.localTokens(since: start, authType: "anthropic", models: ["qwen4-max"], directory: root), 0,
                       "Another API provider using the same model ID is not plan usage")
    }

    func testJournalContinuesAnAppendAndReplacesARotatedFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!
        let current = directory.appendingPathComponent("token-usage-2026-12.jsonl")
        let older = directory.appendingPathComponent("token-usage-2026-10.jsonl")
        func line(_ tokens: Int) -> String {
            #"{"timestamp":"2026-12-02T10:00:00Z","authType":"openai","model":"plan","totalTokens":\#(tokens)}"#
        }
        func total() -> Int {
            QwenTokenPlan.localTokens(since: start, authType: "openai", models: ["plan"], directory: directory)
        }
        try line(500).write(to: older, atomically: true, encoding: .utf8)
        try line(10).write(to: current, atomically: true, encoding: .utf8)
        XCTAssertEqual(total(), 10)
        let appending = try FileHandle(forWritingTo: current)
        defer { try? appending.close() }
        try appending.seekToEnd()
        try appending.write(contentsOf: Data(("\n" + line(20)).dropLast().utf8))
        XCTAssertEqual(total(), 10)
        try appending.write(contentsOf: Data("}\n".utf8))
        XCTAssertEqual(total(), 30)
        XCTAssertEqual(total(), 30)
        try line(40).write(to: current, atomically: true, encoding: .utf8)
        XCTAssertEqual(total(), 40)
        try FileManager.default.removeItem(at: current)
        XCTAssertEqual(total(), 0)
    }

    func testImpreciseAndExhaustedReadingsSkipTheJournal() {
        for used in [0.005, 1] {
            let data = Data(#"{"per1MonthPercentage":\#(used),"per1MonthResetTime":1798646400000}"#.utf8)
            let status = QwenTokenPlan.decode(data, exitCode: 0) { _ in
                XCTFail("Unusable fraction must not read the journal")
                return 100
            }
            XCTAssertNil(status.limitWindows.first?.estimatedTokensLeft)
        }
    }

    func testEstimateTextStaysShortForTheValueColumn() {
        XCTAssertEqual(estimatedTokensText(157_180_000), "≈157M")
        XCTAssertEqual(estimatedTokensText(1_240_000_000), "≈1.2B")
        XCTAssertEqual(estimatedTokensText(820_000), "≈820K")
        XCTAssertEqual(estimatedTokensText(4_200_000), "≈4.2M")
    }
}
