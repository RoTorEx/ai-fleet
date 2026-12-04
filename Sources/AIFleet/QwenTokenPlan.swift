import CryptoKit
import Darwin
import Foundation

/// Qwen Code on an Alibaba Model Studio Token Plan key. The plan's monthly quota is not exposed
/// to the key; Alibaba's Bailian CLI reads it through its own console login with
/// `bl usage token-plan`. Fleet runs that read-only command and never stores its token.
enum QwenTokenPlan {
    static let missingCLI = "Install Bailian CLI (bl) for limits"
    static let signInRequired = "Run bl auth login --console for limits"

    /// True when the route Qwen Code uses (`QwenAuthReader.selectedRoute`) calls a Token Plan endpoint.
    static func isTokenPlan(settings data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let route = QwenAuthReader.selectedRoute(root: root) else { return false }
        return isPlanHost(route["baseUrl"] as? String)
    }

    /// The selected API-key type and the models whose every configured route under it is a
    /// Token Plan endpoint. A model also reachable through another endpoint is left out, since
    /// the usage journal records the auth type and model but not the endpoint.
    static func planModels(settings data: Data) -> (authType: String, models: Set<String>)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let auth = (root["security"] as? [String: Any])?["auth"] as? [String: Any]
        guard let type = auth?["selectedType"] as? String, !type.isEmpty, type != "qwen-oauth" else { return nil }
        let entries = (root["modelProviders"] as? [String: Any])?[type] as? [[String: Any]] ?? []
        var plan = Set<String>(), other = Set<String>()
        for entry in entries {
            guard let id = entry["id"] as? String else { continue }
            if isPlanHost(entry["baseUrl"] as? String) { plan.insert(id) } else { other.insert(id) }
        }
        return (type, plan.subtracting(other))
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
        let plan = settings.flatMap(planModels(settings:))
        guard let command = command(bl: bailianExecutable(), node: nodeExecutable(for:)) else {
            return status(missingCLI, reason: .cliMissing)
        }
        return await QuotaRequestPoller.qwen.status(key: requestKey(), manualRequestID: manualRequestID) {
            let result = await Task.detached(priority: .utility) {
                LocalCommandReader.readWithError(executableURL: command.executable, arguments: command.arguments,
                                                 timeout: 30, environment: environment())
            }.value
            guard let result else { return QuotaFetchResult(status: status("Signed in · quota unavailable", reason: .network)) }
            return fetchResult(stdout: result.data, stderr: result.error, exitCode: result.exitCode,
                               tokensSince: plan.map { plan in
                                   { start in localTokens(since: start, authType: plan.authType, models: plan.models) }
                               })
        }
    }

    /// The first `bl` or `bailian` on the search path that belongs to the Bailian CLI: another
    /// tool with the same short name is skipped rather than run on every quota cycle.
    static func bailianExecutable(_ candidates: [URL] = ProviderInstallDetector.executableURLs(named: ["bl", "bailian"])) -> URL? {
        candidates.first { $0.resolvingSymlinksInPath().path.lowercased().contains("bailian") }
    }

    /// Bailian prints structured errors, with the HTTP status, to stderr in newer versions. A 429
    /// goes through the shared poller's cooldown like any other provider's.
    static func fetchResult(stdout: Data, stderr: Data, exitCode: Int32, now: Date = Date(),
                            tokensSince: ((Date) -> Int)? = nil) -> QuotaFetchResult {
        let stdoutRoot = (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any]
        let error = (stdoutRoot?["error"] ?? ((try? JSONSerialization.jsonObject(with: stderr)) as? [String: Any])?["error"])
            as? [String: Any]
        if exitCode != 0, let error, (error["http_status"] as? NSNumber)?.intValue == 429 {
            return QuotaFetchResult(status: status("Signed in · quota update paused", reason: .rateLimited), rateLimited: true)
        }
        let body = stdoutRoot == nil ? (error.flatMap { try? JSONSerialization.data(withJSONObject: ["error": $0]) } ?? stdout) : stdout
        return QuotaFetchResult(status: decode(body, exitCode: exitCode, now: now, tokensSince: tokensSince))
    }

    /// The reading belongs to the Bailian console login, not to the Qwen key, and the CLI may
    /// keep several named profiles. Reuse is scoped to the whole effective configuration (the
    /// `BAILIAN_CONFIG_DIR` the CLI honors, else `~/.bailian`): any profile switch or new login
    /// changes the key. Only a hash is kept.
    static func requestKey(environment: [String: String] = ProcessInfo.processInfo.environment,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let directory = environment["BAILIAN_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".bailian")
        let config = (try? Data(contentsOf: directory.appendingPathComponent("config.json"))) ?? Data()
        let digest = SHA256.hash(data: Data(directory.path.utf8) + config).prefix(8).map { String(format: "%02x", $0) }.joined()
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
    static func localTokens(since start: Date, authType: String, models: Set<String>,
                            directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".qwen/usage")) -> Int {
        usageJournal.tokens(since: start, authType: authType, models: models, directory: directory)
    }

    private static let usageJournal = QwenUsageJournal()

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
        if used >= 0.01, used < 1, let reset, let tokensSince {
            window.estimatedTokensLeft = estimateTokensLeft(localTokens: tokensSince(cycleStart(reset: reset)), usedFraction: used)
        }
        return ProviderStatus(id: "qwen", name: "Qwen", state: remaining <= 10 ? .limited : .ok,
                              detail: "\(quotaPercent(remaining)) left", lastUpdated: now,
                              remainingPercent: remaining, windowLabel: window.label, resetAt: reset,
                              limitWindows: [window], authentication: .signedIn)
    }
}

private final class QwenUsageJournal: @unchecked Sendable {
    private struct Query: Equatable {
        let start: Date
        let authType: String
        let models: Set<String>
        let directory: URL
    }

    private struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: UInt64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init?(_ handle: FileHandle) {
            var value = stat()
            guard fstat(handle.fileDescriptor, &value) == 0, value.st_size >= 0 else { return nil }
            device = value.st_dev
            inode = value.st_ino
            size = UInt64(value.st_size)
            modifiedSeconds = value.st_mtimespec.tv_sec
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
        }
    }

    private struct Cursor {
        let version: FileVersion
        var offset: UInt64 = 0
        var total = 0
        var lastLine = 0
        var skippingLine = false
    }

    private let lock = NSLock()
    private var query: Query?
    private var cursors: [URL: Cursor] = [:]
    private let fractionalDate = ISO8601DateFormatter()
    private let wholeDate = ISO8601DateFormatter()
    private let month = DateFormatter()
    private let chunkSize = 64 * 1024
    private let maxLineSize = 256 * 1024

    init() {
        fractionalDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        month.locale = Locale(identifier: "en_US_POSIX")
        month.timeZone = TimeZone(secondsFromGMT: 0)
        month.dateFormat = "yyyy-MM"
    }

    func tokens(since start: Date, authType: String, models: Set<String>, directory: URL) -> Int {
        guard !models.isEmpty else { return 0 }
        let current = Query(start: start, authType: authType, models: models, directory: directory)
        return lock.withLock {
            if query != current {
                query = current
                cursors.removeAll()
            }
            let prefix = "token-usage-"
            // A journal month may follow local time. At the boundary, retain the previous UTC day.
            let firstMonth = month.string(from: start.addingTimeInterval(-86_400))
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
            var next: [URL: Cursor] = [:]
            var total = 0
            for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "jsonl" {
                let name = String(file.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
                if name.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
                   name < firstMonth { continue }
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let cursor = try? read(file, previous: cursors[file], query: current) else { continue }
                next[file] = cursor
                total = Self.add(total, Self.add(cursor.total, cursor.lastLine))
            }
            cursors = next
            return total
        }
    }

    private func read(_ file: URL, previous: Cursor?, query: Query) throws -> Cursor? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let version = FileVersion(handle) else { return nil }
        if previous?.version == version { return previous }
        var cursor = Cursor(version: version)
        if let previous, previous.version.device == version.device, previous.version.inode == version.inode,
           previous.version.size < version.size {
            cursor.offset = previous.offset
            cursor.total = previous.total
            cursor.skippingLine = previous.skippingLine
        }
        try handle.seek(toOffset: cursor.offset)
        var position = cursor.offset
        var pending = Data()
        var skippingLine = cursor.skippingLine
        while position < version.size {
            let count = Int(min(UInt64(chunkSize), version.size - position))
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { return nil }
            var start = chunk.startIndex
            while let newline = chunk[start...].firstIndex(of: 0x0A) {
                let part = chunk[start..<newline]
                if !skippingLine, pending.count + part.count <= maxLineSize {
                    pending.append(part)
                    cursor.total = Self.add(cursor.total, tokens(in: pending, query: query))
                }
                pending.removeAll(keepingCapacity: true)
                skippingLine = false
                start = newline + 1
                cursor.offset = position + UInt64(start - chunk.startIndex)
                cursor.skippingLine = false
            }
            let rest = chunk[start...]
            if !skippingLine, pending.count + rest.count <= maxLineSize {
                pending.append(rest)
            } else {
                skippingLine = true
                pending.removeAll(keepingCapacity: true)
            }
            position += UInt64(chunk.count)
        }
        if skippingLine {
            cursor.offset = position
            cursor.skippingLine = true
        } else {
            // A complete final record can be read before its newline arrives. Commit it once that line ends.
            cursor.lastLine = tokens(in: pending, query: query)
        }
        return cursor
    }

    private func tokens(in line: Data, query: Query) -> Int {
        guard !line.isEmpty, let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              record["authType"] as? String == query.authType,
              let model = record["model"] as? String, query.models.contains(model),
              let stamp = record["timestamp"] as? String,
              let time = fractionalDate.date(from: stamp) ?? wholeDate.date(from: stamp), time >= query.start,
              let tokens = (record["totalTokens"] as? NSNumber)?.intValue, tokens > 0 else { return 0 }
        return tokens
    }

    private static func add(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }
}
