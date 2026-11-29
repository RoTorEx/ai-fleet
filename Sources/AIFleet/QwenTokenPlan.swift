import CryptoKit
import Foundation

/// Qwen Code on an Alibaba Model Studio Token Plan key. The plan's monthly quota is not exposed
/// to the key; Alibaba's Bailian CLI reads it through its own console login with
/// `bl usage token-plan`. Fleet runs that read-only command and never stores its token.
enum QwenTokenPlan {
    static let missingCLI = "Install Bailian CLI (bl) for limits"
    static let signInRequired = "Run bl auth login --console for limits"

    /// True when the route Qwen Code uses calls a Token Plan endpoint: the provider entry whose
    /// id is the selected model and, when settings pin one, whose base URL is `model.baseUrl`
    /// (Qwen's picker tells same-named models on different endpoints apart that way).
    static func isTokenPlan(settings data: Data) -> Bool {
        guard let route = selectedRoute(settings: data) else { return false }
        return isPlanHost(route["baseUrl"] as? String)
    }

    /// Models whose every configured route is a Token Plan endpoint. Nil when no settings
    /// resolve; a model also reachable through another endpoint is left out, since the usage
    /// journal records the model but not the endpoint.
    static func planModels(settings data: Data) -> Set<String>? {
        guard let (_, entries) = providerEntries(settings: data) else { return nil }
        var plan = Set<String>(), other = Set<String>()
        for entry in entries {
            guard let id = entry["id"] as? String else { continue }
            if isPlanHost(entry["baseUrl"] as? String) { plan.insert(id) } else { other.insert(id) }
        }
        return plan.subtracting(other)
    }

    private static func providerEntries(settings data: Data) -> (root: [String: Any], entries: [[String: Any]])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let auth = (root["security"] as? [String: Any])?["auth"] as? [String: Any]
        guard let type = auth?["selectedType"] as? String, !type.isEmpty, type != "qwen-oauth" else { return nil }
        return (root, (root["modelProviders"] as? [String: Any])?[type] as? [[String: Any]] ?? [])
    }

    private static func selectedRoute(settings data: Data) -> [String: Any]? {
        guard let (root, entries) = providerEntries(settings: data) else { return nil }
        let model = root["model"] as? [String: Any]
        guard let name = model?["name"] as? String else { return nil }
        let pinned = (model?["baseUrl"] as? String).map(normalized)
        return entries.first { entry in
            entry["id"] as? String == name && (pinned == nil || (entry["baseUrl"] as? String).map(normalized) == pinned)
        }
    }

    private static func normalized(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespaces).lowercased()
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func isPlanHost(_ url: String?) -> Bool {
        guard let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return false }
        return host.hasPrefix("token-plan.") && host.hasSuffix(".aliyuncs.com")
    }

    /// `bl` is a Node script started through `/usr/bin/env node`, and an app opened from Finder
    /// has no Homebrew PATH. Fleet starts the resolved Node with the script, leaving PATH alone.
    static func command(bl: URL?, node: (URL) -> URL?) -> (executable: URL, arguments: [String])? {
        guard let bl else { return nil }
        let script = bl.resolvingSymlinksInPath()
        let arguments = ["usage", "token-plan", "--output", "json"]
        let head = (try? FileHandle(forReadingFrom: script)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 64)
        }
        guard let head, let line = String(data: head, encoding: .utf8)?.split(separator: "\n").first,
              line.hasPrefix("#!"), line.contains("node") else { return (bl, arguments) }
        guard let interpreter = node(script) else { return nil }
        return (interpreter, [script.path] + arguments)
    }

    /// Node next to the script's install prefix first (`…/lib/node_modules/x` → `…/bin/node`).
    static func nodeExecutable(for script: URL) -> URL? {
        var prefix = script.deletingLastPathComponent()
        while prefix.path != "/" && prefix.lastPathComponent != "lib" { prefix.deleteLastPathComponent() }
        let sibling = prefix.deletingLastPathComponent().appendingPathComponent("bin/node")
        if prefix.lastPathComponent == "lib", FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        return ProviderInstallDetector.executableURL(named: ["node"])
    }

    static func check(settings: Data? = nil, manualRequestID: UUID? = nil) async -> ProviderStatus {
        let models = settings.flatMap(planModels(settings:))
        guard let command = command(bl: ProviderInstallDetector.executableURL(named: ["bl", "bailian"]),
                                    node: nodeExecutable(for:)) else {
            return status(missingCLI, reason: .cliMissing)
        }
        return await QuotaRequestPoller.qwen.status(key: requestKey(), manualRequestID: manualRequestID) {
            let result = await Task.detached(priority: .utility) {
                LocalCommandReader.read(executableURL: command.executable, arguments: command.arguments, timeout: 30,
                                        environment: environment())
            }.value
            guard let result else { return QuotaFetchResult(status: status("Signed in · quota unavailable", reason: .network)) }
            return QuotaFetchResult(status: decode(result.data, exitCode: result.exitCode, tokensSince: models.map { models in
                { start in localTokens(since: start, models: models) }
            }))
        }
    }

    /// The reading belongs to the Bailian console login, not to the Qwen key, so reuse is scoped
    /// to that login's site and workspace: signing the CLI in elsewhere never shows the old quota.
    /// Only a hash of the site and workspace is kept as the key.
    static func requestKey(config: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".bailian/config.json")) -> String {
        let root = (try? Data(contentsOf: config)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let scope = [root?["console_site"], root?["workspace_id"]].map { $0 as? String ?? "" }.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(scope.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "token-plan:\(digest)"
    }

    /// The inherited environment plus `NO_UPDATE_NOTIFIER=1`: without it every quota read also
    /// checks for, and may install, a Bailian CLI update. PATH is passed through unchanged.
    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        base.merging(["NO_UPDATE_NOTIFIER": "1"]) { _, new in new }
    }

    static func status(_ detail: String, reason: ProviderStatus.QuotaFailure) -> ProviderStatus {
        ProviderStatus(id: "qwen", name: "Qwen", state: .ok, detail: detail, lastUpdated: Date(),
                       authentication: .signedIn, quotaState: .unavailable, quotaFailure: reason)
    }

    /// The plan reports only a used fraction, in weighted credits rather than tokens. Scaling the
    /// tokens Qwen Code recorded on this Mac in the cycle by that fraction gives a rough figure:
    /// it ignores other devices and per-model weights, so it is labeled an estimate. Below 1%
    /// used the rounded fraction says too little to scale.
    static func estimateTokensLeft(localTokens: Int, usedFraction: Double) -> Int? {
        guard localTokens > 0, usedFraction.isFinite, usedFraction >= 0.01, usedFraction < 1 else { return nil }
        let left = Double(localTokens) * (1 - usedFraction) / usedFraction
        return left.isFinite && left < Double(Int.max) ? Int(left.rounded()) : nil
    }

    /// The monthly cycle ends at the reset. 31 days before it covers the longest month; a
    /// shorter month adds at most three days of the previous cycle.
    static func cycleStart(reset: Date) -> Date { reset.addingTimeInterval(-31 * 24 * 60 * 60) }

    /// Tokens Qwen Code recorded for API-key requests to Token Plan models since `start`, from
    /// its monthly usage journals (`~/.qwen/usage/token-usage-YYYY-MM.jsonl`).
    static func localTokens(since start: Date, models: Set<String>,
                            directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".qwen/usage")) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var total = 0
        for file in files where file.lastPathComponent.hasPrefix("token-usage-") && file.pathExtension == "jsonl" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      record["authType"] as? String != "qwen-oauth",
                      let model = record["model"] as? String, models.contains(model),
                      let stamp = record["timestamp"] as? String,
                      let time = parser.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp), time >= start,
                      let tokens = (record["totalTokens"] as? NSNumber)?.intValue, tokens > 0 else { continue }
                total += tokens
            }
        }
        return total
    }

    /// `{"per1MonthPercentage":0.0196,"per1MonthResetTime":1798646400000,"hasQuotaData":true}`:
    /// the percentage is the used fraction (the CLI's text output reads "2% used").
    /// Exit code 3 with an error object means the CLI has no console login.
    static func decode(_ data: Data, exitCode: Int32, now: Date = Date(),
                       tokensSince: ((Date) -> Int)? = nil) -> ProviderStatus {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // Newer CLI versions print the error object to stderr, leaving stdout empty.
        if exitCode == 3 && root?["error"] == nil { return status(signInRequired, reason: .credentialsUnavailable) }
        if let error = root?["error"] as? [String: Any] {
            let message = (error["message"] as? String ?? "").lowercased()
            if exitCode == 3 || error["code"] as? Int == 3 || message.contains("token") && message.contains("found") {
                return status(signInRequired, reason: .credentialsUnavailable)
            }
            return status("Signed in · quota unavailable", reason: .unavailable)
        }
        guard exitCode == 0, let root else { return status("Signed in · quota unavailable", reason: .invalidResponse) }
        guard root["hasQuotaData"] as? Bool != false,
              let used = (root["per1MonthPercentage"] as? NSNumber)?.doubleValue, used.isFinite else {
            return status("Signed in · no quota data", reason: .unavailable)
        }
        let remaining = (1 - min(1, max(0, used))) * 100
        let reset = (root["per1MonthResetTime"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        var window = ProviderLimitWindow(id: "monthly", label: "1m", remainingPercent: remaining, resetAt: reset)
        if let reset, let tokensSince {
            window.estimatedTokensLeft = estimateTokensLeft(localTokens: tokensSince(cycleStart(reset: reset)), usedFraction: used)
        }
        return ProviderStatus(id: "qwen", name: "Qwen", state: remaining <= 10 ? .limited : .ok,
                              detail: "\(quotaPercent(remaining)) left", lastUpdated: now,
                              remainingPercent: remaining, windowLabel: window.label, resetAt: reset,
                              limitWindows: [window], authentication: .signedIn)
    }
}
