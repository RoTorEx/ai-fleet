import CryptoKit
import Foundation

struct ClaudeQuotaCredential {
    let accessToken: String
    let expiresAt: Date?

    static func decode(_ data: Data, now: Date = Date()) -> ClaudeQuotaCredential? {
        struct OAuth: Decodable {
            let accessToken: String
            let expiresAt: Double?
            let scopes: [String]?
        }
        struct Credentials: Decodable { let claudeAiOauth: OAuth? }
        guard let oauth = try? JSONDecoder().decode(Credentials.self, from: data).claudeAiOauth,
              !oauth.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              oauth.scopes?.contains("user:profile") != false else { return nil }
        let expiry = oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        guard expiry.map({ $0 > now }) ?? true else { return nil }
        return ClaudeQuotaCredential(accessToken: oauth.accessToken, expiresAt: expiry)
    }

    struct Resolution {
        enum Source: Equatable { case file, keychain }
        let credential: ClaudeQuotaCredential?
        let detail: String
        var reason: ProviderStatus.QuotaFailure = .credentialsUnavailable
        var source: Source? = nil
    }

    static func decodeResolution(_ data: Data, now: Date = Date()) -> Resolution {
        if let credential = decode(data, now: now) { return Resolution(credential: credential, detail: "") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let oauth = json?["claudeAiOauth"] as? [String: Any],
           let expires = oauth["expiresAt"] as? Double, expires / 1000 <= now.timeIntervalSince1970 {
            return Resolution(credential: nil, detail: "Limits access expired", reason: .credentialsExpired)
        }
        return Resolution(credential: nil, detail: "Limits access unavailable")
    }

    static func read(snapshot: ClaudeAuthSnapshot, profile: ClaudeProfile? = nil) -> ClaudeQuotaCredential? {
        resolve(snapshot: snapshot, profile: profile).credential
    }

    static func resolve(snapshot: ClaudeAuthSnapshot, profile: ClaudeProfile? = nil) -> Resolution {
        guard snapshot.auth == .signedIn, snapshot.authMethod == "claude.ai" else {
            return Resolution(credential: nil, detail: "Limits require a Claude subscription login", reason: .unsupported)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultDirectory = home.appendingPathComponent(".claude")
        let directory = (snapshot.configDirectory ?? profile?.configDirectory).map { URL(fileURLWithPath: $0) } ?? defaultDirectory
        if let profile, let reported = snapshot.configDirectory {
            let requested = profile.configDirectory.map { URL(fileURLWithPath: $0) } ?? defaultDirectory
            guard URL(fileURLWithPath: reported).standardizedFileURL == requested.standardizedFileURL else {
                return Resolution(credential: nil, detail: "Limits account mismatch · check login", reason: .identityUnverified)
            }
        }
        var failure = Resolution(credential: nil, detail: "Limits access unavailable")
        if let data = try? Data(contentsOf: directory.appendingPathComponent(".credentials.json")) {
            var result = decodeResolution(data)
            result.source = .file
            if result.credential != nil { return result }
            failure = result
        }
        // Named profiles never borrow another profile's Keychain credentials.
        guard profile != nil || directory.standardizedFileURL == defaultDirectory.standardizedFileURL,
              let result = LocalCommandReader.read(
                executableURL: URL(fileURLWithPath: "/usr/bin/security"),
                // The account and service together name the item Claude Code itself reads and writes.
                arguments: ["find-generic-password", "-a", ClaudeTokenRefresh.keychainAccount,
                            "-s", profile?.keychainService ?? "Claude Code-credentials", "-w"]),
              result.exitCode == 0 else { return failure }
        var resolved = decodeResolution(result.data)
        resolved.source = .keychain
        return resolved
    }

}

@MainActor
final class ClaudeQuotaAuthorization {
    private struct Scope: Hashable {
        let directory: String?
        let executable: URL?
    }

    private struct Fingerprint: Equatable {
        let token: SHA256.Digest
        let source: ClaudeQuotaCredential.Resolution.Source

        init?(_ resolution: ClaudeQuotaCredential.Resolution) {
            guard let credential = resolution.credential, let source = resolution.source else { return nil }
            token = SHA256.hash(data: Data(credential.accessToken.utf8))
            self.source = source
        }
    }

    private struct Entry {
        let snapshot: ClaudeAuthSnapshot
        let credential: Fingerprint
        let validUntil: Date
    }

    private var entries: [Scope: Entry] = [:]
    private let inspect: @Sendable (ClaudeProfile, URL?) -> ClaudeAuthSnapshot
    private let resolve: @Sendable (ClaudeAuthSnapshot, ClaudeProfile) -> ClaudeQuotaCredential.Resolution

    init(inspect: @escaping @Sendable (ClaudeProfile, URL?) -> ClaudeAuthSnapshot = { profile, executable in
        NativeQuotaWork.run { ClaudeAuthReader(executableURL: executable, environment: profile.environment()).readSnapshot() }
    }, resolve: @escaping @Sendable (ClaudeAuthSnapshot, ClaudeProfile) -> ClaudeQuotaCredential.Resolution = {
        ClaudeQuotaCredential.resolve(snapshot: $0, profile: $1)
    }) {
        self.inspect = inspect
        self.resolve = resolve
    }

    func check(_ profile: ClaudeProfile, executable: URL?, now: Date = Date(), force: Bool = false) async
        -> (ClaudeAuthSnapshot, ClaudeQuotaCredential.Resolution) {
        let scope = Scope(directory: profile.configDirectory, executable: executable)
        entries = entries.filter { $0.value.validUntil > now }
        let cached = force ? nil : entries[scope]
        let (snapshot, credential, entry) = await Task.detached(priority: .utility) { [inspect, resolve] in
            if let cached {
                let observed = resolve(cached.snapshot, profile)
                if Fingerprint(observed) == cached.credential, observed.credential?.expiresAt.map({ $0 > now }) ?? true {
                    return (cached.snapshot, observed, Optional(cached))
                }
            }
            let snapshot = inspect(profile, executable)
            let observed = resolve(snapshot, profile)
            let entry = Fingerprint(observed).flatMap { fingerprint -> Entry? in
                guard snapshot.auth == .signedIn, snapshot.account?.email?.isEmpty == false else { return nil }
                let deadline = now.addingTimeInterval(300)
                return Entry(snapshot: snapshot, credential: fingerprint,
                    validUntil: min(deadline, observed.credential?.expiresAt ?? deadline))
            }
            return (snapshot, observed, entry)
        }.value
        if !Task.isCancelled { entries[scope] = entry }
        return (snapshot, credential)
    }

    func reject(_ profile: ClaudeProfile, executable: URL?, resolution: ClaudeQuotaCredential.Resolution) {
        let scope = Scope(directory: profile.configDirectory, executable: executable)
        if entries[scope]?.credential == Fingerprint(resolution) { entries.removeValue(forKey: scope) }
    }

    func invalidate(directory: String?) {
        entries = entries.filter { $0.key.directory != directory }
    }
}

enum ClaudeQuota {
    private static let liveSession = URLSession(configuration: .ephemeral, delegate: ClaudeQuotaRedirectGuard(),
                                               delegateQueue: nil)
    static func unavailable(_ detail: String, state: ProviderStatus.State = .offline, reason: ProviderStatus.QuotaFailure = .unavailable) -> ProviderStatus {
        ProviderStatus(id: "claude", name: "Claude", state: state, detail: detail, lastUpdated: Date(),
                       quotaState: state == .noKey ? .unknown : .unavailable, quotaFailure: reason)
    }

    static func decode(_ data: Data, now: Date = Date()) throws -> ProviderStatus {
        struct Window: Decodable { let utilization: Double?; let resets_at: String? }
        struct Usage: Decodable {
            let five_hour: Window?
            let seven_day: Window?
        }
        let usage = try JSONDecoder().decode(Usage.self, from: data)
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let accountWindows = [("five_hour", "5h", usage.five_hour), ("seven_day", "7d", usage.seven_day)]
            .compactMap { id, label, window -> ProviderLimitWindow? in
                guard let window, let used = window.utilization, used.isFinite,
                      (0...100).contains(used) else { return nil }
                let reset = window.resets_at.flatMap { fractional.date(from: $0) ?? plain.date(from: $0) }
                return ProviderLimitWindow(id: id, label: label,
                                           remainingPercent: 100 - used, resetAt: reset)
            }
        // A model's own weekly cap arrives separately and can run out before the overall one.
        let parseDate = { (value: String?) in value.flatMap { fractional.date(from: $0) ?? plain.date(from: $0) } }
        let windows = accountWindows + ((try? JSONDecoder().decode(ScopedLimits.self, from: data))?.limits ?? [])
            .compactMap { $0.window(date: parseDate) }
        let credits = (try? JSONDecoder().decode(ResetReport.self, from: data))?.balance(at: now, parseDate: parseDate)
        guard !windows.isEmpty else {
            return unavailable("Signed in · no quota data", state: .ok).withResetCredits(credits)
        }
        let selected = accountWindows.min(by: { $0.remainingPercent < $1.remainingPercent })
        let remaining = selected?.remainingPercent
        return ProviderStatus(id: "claude", name: "Claude",
                              state: remaining.map { $0 <= 10 ? .limited : .ok } ?? .ok,
                              detail: remaining.map { "\(quotaPercent($0)) left" } ?? "Signed in · no account quota data",
                              lastUpdated: now, remainingPercent: remaining, windowLabel: selected?.label,
                              resetAt: selected?.resetAt, limitWindows: windows, resetCredits: credits,
                              quotaState: remaining == 0 ? .exhausted : .available)
    }

    private struct ResetReport: Decodable {
        struct Inventory: Decodable {
            struct Grant: Decodable {
                let id: String
                let resets_left: Int
                let starts_at: String?
                let ends_at: String?
                let paused: Bool?
                let type: String?
                let gives_back_weekly: Bool?
            }
            let eligible: Bool
            let grants: [Grant]?
        }
        let cedar_ember: Inventory?

        func balance(at now: Date, parseDate: (String?) -> Date?) -> ResetCredits? {
            guard let inventory = cedar_ember, inventory.eligible, let reported = inventory.grants else { return nil }
            var seen = Set<String>()
            var grants: [ResetCredits.Grant] = []
            for grant in reported {
                guard grant.resets_left >= 0, !grant.id.isEmpty else { return nil }
                guard grant.resets_left > 0, grant.paused != true else { continue }
                if let startsAt = grant.starts_at {
                    guard let start = parseDate(startsAt) else { return nil }
                    if start > now { continue }
                }
                let expiry = parseDate(grant.ends_at)
                if let expiry, expiry <= now { continue }
                guard seen.insert(grant.id).inserted else { continue }
                let kind = grant.gives_back_weekly == true ? .fable : grant.type.flatMap(ResetCredits.Kind.init(rawValue:))
                grants.append(.init(count: grant.resets_left, kind: kind, expiresAt: expiry))
            }
            return ResetCredits(grants: grants)
        }
    }

    private struct ScopedLimits: Decodable {
        struct Limit: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable { let display_name: String? }
                let model: Model?
            }
            let kind: String?
            let percent: Double?
            let resets_at: String?
            let scope: Scope?

            func window(date: (String?) -> Date?) -> ProviderLimitWindow? {
                guard kind == "weekly_scoped", let model = scope?.model?.display_name, !model.isEmpty,
                      let percent, percent.isFinite, (0...100).contains(percent) else { return nil }
                return ProviderLimitWindow(id: "weekly_scoped_\(model.lowercased())", label: "7d (\(model))",
                                           remainingPercent: 100 - percent, resetAt: date(resets_at),
                                           weeklyModel: model)
            }
        }
        let limits: [Limit]?
    }

    typealias Result = QuotaFetchResult

    static func requestKey(profile: ClaudeProfile, identity: ProviderAccountIdentity?, credential: ClaudeQuotaCredential) -> String {
        // No raw tokens, emails, or organization IDs are stored as cache keys.
        let source = profile.statusID + "\n" + (identity?.scope ?? "unknown") + "\n" + credential.accessToken
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func installedVersion(_ executableURL: URL?) async -> String? {
        guard let executableURL else { return nil }
        return await Task.detached(priority: .utility) {
            let result = NativeQuotaWork.run {
                LocalCommandReader.read(executableURL: executableURL, arguments: ["--version"], timeout: 2)
            }
            guard let result, result.exitCode == 0,
                  let output = String(data: result.data, encoding: .utf8),
                  let version = output.split(whereSeparator: \.isWhitespace).first,
                  version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            return String(version)
        }.value
    }

    static func fetch(credential: ClaudeQuotaCredential, session: URLSession = liveSession) async -> ProviderStatus {
        await request(credential: credential, session: session).status
    }

    static func request(credential: ClaudeQuotaCredential, cliVersion: String? = nil, session: URLSession = liveSession) async -> Result {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let data: Data
            let response: URLResponse
            if let cliVersion {
                var inventory = request
                inventory.url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!
                inventory.setValue("claude-cli/\(cliVersion) (external, cli)", forHTTPHeaderField: "User-Agent")
                let result = try await session.data(for: inventory)
                if let code = (result.1 as? HTTPURLResponse)?.statusCode, code == 400 || code == 403 {
                    // Some deployments reject the optional reset query. Retain the normal quota read.
                    (data, response) = try await session.data(for: request)
                } else {
                    (data, response) = result
                }
            } else {
                (data, response) = try await session.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else { return Result(status: unavailable("Quota unavailable")) }
            switch http.statusCode {
            case 200: return Result(status: try decode(data))
            case 401: return Result(status: unavailable("Sign in required", state: .noKey, reason: .signInRequired))
            case 403: return Result(status: unavailable("Signed in · quota access denied", reason: .accessDenied))
            case 429:
                return Result(status: unavailable("Signed in · quota update paused", state: .ok, reason: .rateLimited), rateLimited: true,
                              retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
            default: return Result(status: unavailable("Quota unavailable"))
            }
        } catch {
            return Result(status: unavailable("Quota unavailable", reason: error is DecodingError ? .invalidResponse : .network))
        }
    }
}

private final class ClaudeQuotaRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
