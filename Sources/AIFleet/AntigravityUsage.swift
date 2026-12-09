import Foundation

/// The native /usage command reports the same shared quota buckets as the interactive panel.
enum AntigravityUsage {
    enum Reading {
        case legacy
        case report(Data)
        case failed(ProviderStatus.QuotaFailure)
    }

    static func read(executable: URL? = ProviderCatalog.executableURL(for: ProviderCatalog.antigravity),
                     directory: URL? = nil) -> Reading {
        if let directory {
            guard let executable else { return .failed(.cliMissing) }
            guard let result = try? AntigravityProfile.scopedUsage(executable: executable, directory: directory) else {
                return .failed(.unsupported)
            }
            return reading(stdout: result.data, stderr: result.error, exitCode: result.exitCode)
        }
        // Foundation passes an empty environment when Process.environment is explicitly nil.
        // agy needs the login home to locate its settings, even when /usage runs without a TTY.
        var environment = AntigravityProfile.environment(inheriting: ProcessInfo.processInfo.environment, isolated: false)
        if environment["HOME"]?.isEmpty != false {
            environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        guard let executable,
              let version = LocalCommandReader.read(executableURL: executable, arguments: ["--version"], environment: environment),
              version.exitCode == 0,
              let installed = AppSemanticVersion(String(decoding: version.data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)),
              installed >= AppSemanticVersion("1.5.20")! else { return .legacy }
        // A user can disable slash commands globally. Keep /usage a built-in even in that case.
        let arguments = ["--settings", #"{"disableSlashCommands":false}"#, "-p", "/usage", "--output-format", "json"]
        guard let result = LocalCommandReader.readWithError(executableURL: executable, arguments: arguments,
                                                             timeout: 30, environment: environment) else { return .failed(.network) }
        return reading(stdout: result.data, stderr: result.error, exitCode: result.exitCode)
    }

    static func reading(stdout: Data, stderr: Data, exitCode: Int32) -> Reading {
        let envelope = (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any]
        if exitCode == 0, envelope?["status"] as? String != "ERROR" { return .report(stdout) }
        let error = envelope?["error"]
        let fields = error as? [String: Any]
        let detail = error as? String ?? fields?["message"] as? String ?? (envelope == nil ? String(decoding: stdout, as: UTF8.self) : "")
        let message = (detail + " " + String(decoding: stderr, as: UTF8.self)).lowercased()
        let words = Set(message.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) })
        let code = fields?["code"] as? Int
        if code == 429 || words.contains("429") || message.contains("too many requests") { return .failed(.rateLimited) }
        if code == 401 || words.contains("401") || message.contains("unauthenticated") { return .failed(.signInRequired) }
        // Google blocks unverified consumer accounts before any quota is read.
        if message.contains("not eligible for antigravity") || message.contains("verify your account") {
            return .failed(.accountVerification)
        }
        if code == 403 || words.contains("403") || message.contains("permission_denied") { return .failed(.accessDenied) }
        return .failed(.unavailable)
    }

    private struct Report: Decodable {
        let status: String
        let num_turns: Int
        let command: Command
        struct Command: Decodable {
            let name: String
            let data: Payload
        }
        struct Payload: Decodable { let groups: [Group] }
        struct Group: Decodable {
            let name: String
            let description: String?
            let buckets: [Bucket]
        }
        struct Bucket: Decodable {
            let id: String?
            let window: String?
            let remaining_fraction: Double?
            let reset_time: String?
            let disabled: Bool?
        }
    }

    static func windows(from data: Data) throws -> [ProviderLimitWindow] {
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.status == "SUCCESS", report.command.name == "usage", report.num_turns == 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected the built-in /usage report"))
        }
        var windows: [ProviderLimitWindow] = []
        var seen = Set<String>()
        for group in report.command.data.groups where !group.name.isEmpty {
            let scope = modelScope(group: group.name, description: group.description)
            let buckets = group.buckets.compactMap { bucket -> ProviderLimitWindow? in
                guard bucket.disabled != true, let id = bucket.id, !id.isEmpty,
                      let fraction = bucket.remaining_fraction, (0...1).contains(fraction),
                      let window = bucket.window, let period = ["weekly": "7d", "5h": "5h"][window],
                      seen.insert(id).inserted else { return nil }
                let reset = bucket.reset_time.flatMap(AntigravityLoginSnapshot.date)
                return ProviderLimitWindow(id: id, label: compactMenuLabel("\(period) (\(scope))"), remainingPercent: fraction * 100,
                    resetAt: reset.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }, quotaGroup: group.name)
            }
            windows += buckets.sorted { ($0.durationSeconds ?? 0) < ($1.durationSeconds ?? 0) }
        }
        return windows
    }

    /// Also used when the menu restores a quota saved with the older family names.
    static func compactMenuLabel(_ label: String) -> String {
        guard let opening = label.range(of: " ("), label.hasSuffix(")") else { return label }
        let families = label[opening.upperBound...].dropLast().components(separatedBy: ", ")
        let period = String(label[..<opening.lowerBound])
        var visible: [String] = []
        for family in families where family != "Orchestrator" || !families.contains("Gemini") {
            let name = ["Opus", "Sonnet", "Haiku"].contains(family) ? "Claude" : family
            if !visible.contains(name) { visible.append(name) }
        }
        if visible == ["Gemini"] || visible == ["Gemini Models"] { return period }
        return "\(period) (\(visible.joined(separator: ", ")))"
    }

    private static func modelScope(group: String, description: String?) -> String {
        let prefix = "Models within this group:"
        guard let description, description.hasPrefix(prefix) else { return group }
        var families: [String] = []
        for item in description.dropFirst(prefix.count).split(separator: ",") {
            let model = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { continue }
            let family: String
            if model.hasPrefix("Claude ") {
                family = "Claude"
            } else if model.hasPrefix("Gemini ") {
                family = "Gemini"
            } else if model.hasPrefix("Orchestrator (") {
                family = "Orchestrator"
            } else if model == "GPT" || model.hasPrefix("GPT-") {
                family = "GPT"
            } else {
                family = model
            }
            if !families.contains(family) { families.append(family) }
        }
        return families.isEmpty ? group : families.joined(separator: ", ")
    }
}
