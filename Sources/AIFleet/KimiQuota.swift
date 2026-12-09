import CryptoKit
import Foundation

@MainActor
final class KimiQuotaClient {
    private static let clientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
    private let session: URLSession
    private let poller: QuotaRequestPoller
    private var profiles: [String: (endpoint: URL, tokenDigest: SHA256.Digest, identity: ProviderAccountIdentity)] = [:]
    private let iso8601 = ISO8601DateFormatter()
    private let iso8601Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    init(session: URLSession, defaults: UserDefaults? = .standard) {
        self.session = session
        self.poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.kimi, reuseInterval: 60)
    }

    func check(connection: ProviderConnection, manualRequestID: UUID? = nil, quotaInterval: TimeInterval = 60) async -> ProviderStatus {
        // 1. Prefer Kimi Code subscription credentials.
        if let auth = readAuth(connection: connection),
           let credential = [auth.refreshToken, auth.accessToken].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            let source = environment(for: connection).usagesURL.absoluteString + "\u{0}" + credential
            let key = SHA256.hash(data: Data(source.utf8)).description
            let result = await poller.status(key: key, manualRequestID: manualRequestID, automaticInterval: quotaInterval) {
                await self.checkCode(auth: auth, connection: connection)
            }
            if result.state != .noKey {
                return result
            }
        }

        // 2. Fall back to Open Platform API key balance.
        guard connection.configDirectory == nil, let key = AppConfig.load().resolvedKimiKey, !key.isEmpty else {
            return Self.unavailableStatus()
        }
        let digest = SHA256.hash(data: Data(("balance\u{0}" + key).utf8)).description
        return await poller.status(key: digest, manualRequestID: manualRequestID, automaticInterval: quotaInterval) {
            await self.fetchBalance(key: key)
        }
    }

    private static func unavailableStatus() -> ProviderStatus {
        ProviderStatus(id: "kimi", name: "Kimi", state: .noKey, detail: "Sign in required", lastUpdated: Date())
    }

    private func fetchBalance(key: String) async -> QuotaFetchResult {
        let url = URL(string: "https://api.moonshot.ai/v1/users/me/balance")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.quotaData(for: request, delegate: QuotaRedirectGuard())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return quotaFailure(response)
            }
            let decoded = try JSONDecoder().decode(KimiBalanceResponse.self, from: data)
            guard let balance = decoded.data?.availableBalance else {
                return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline,
                    detail: "Bad response", lastUpdated: Date(), quotaFailure: .invalidResponse))
            }
            let state: ProviderStatus.State = balance > 0 ? .ok : .limited
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: state,
                detail: String(format: "$%.2f", balance), lastUpdated: Date(), quotaState: balance <= 0 ? .exhausted : nil))
        } catch {
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Offline",
                lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func checkCode(auth: KimiCodeAuth, connection: ProviderConnection) async -> QuotaFetchResult {
        var activeAuth = auth
        if auth.needsRefresh {
            switch await refreshAuth(auth: auth, connection: connection) {
            case .refreshed(let refreshed):
                activeAuth = refreshed
            case .unauthorized:
                return .init(status: Self.unavailableStatus())
            case .failed(let reason, let retryAt):
                return refreshFailure(reason, retryAt: retryAt)
            }
        }

        guard let token = activeAuth.accessToken, !token.isEmpty else {
            return .init(status: Self.unavailableStatus())
        }

        let result = await fetchCodeStatus(accessToken: token, connection: connection)
        if result.status.state != .noKey {
            return result
        }

        switch await refreshAuth(auth: activeAuth, connection: connection) {
        case .refreshed(let refreshed):
            guard let token = refreshed.accessToken else { return result }
            return await fetchCodeStatus(accessToken: token, connection: connection)
        case .unauthorized:
            return .init(status: Self.unavailableStatus())
        case .failed(let reason, let retryAt):
            return refreshFailure(reason, retryAt: retryAt)
        }
    }

    private func refreshFailure(_ reason: ProviderStatus.QuotaFailure, retryAt: Date?) -> QuotaFetchResult {
        .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Refresh failed",
                                     lastUpdated: Date(), quotaFailure: reason),
              rateLimited: reason == .rateLimited, retryAt: retryAt)
    }

    private func quotaFailure(_ response: URLResponse) -> QuotaFetchResult {
        let http = response as? HTTPURLResponse
        let limited = http?.statusCode == 429
        let reason: ProviderStatus.QuotaFailure = limited ? .rateLimited : (http?.statusCode == 403 ? .accessDenied : .unavailable)
        return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Unavailable",
                                            lastUpdated: Date(), quotaFailure: reason),
                     rateLimited: limited, retryAt: limited ? QuotaFetchResult.retryDate(http?.value(forHTTPHeaderField: "Retry-After"), now: Date()) : nil)
    }

    private func environment(for connection: ProviderConnection) -> KimiCodeEnvironment {
        KimiCodeEnvironment(root: connection.credentialURL()!.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func fetchCodeStatus(accessToken token: String, connection: ProviderConnection) async -> QuotaFetchResult {
        let url = environment(for: connection).usagesURL
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.quotaData(for: request, delegate: QuotaRedirectGuard())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                    return .init(status: Self.unavailableStatus())
                }
                return quotaFailure(response)
            }
            let decoded = try decoder.decode(KimiCodeUsageResponse.self, from: data)

            var windows: [ProviderLimitWindow] = []
            if let usage = decoded.usage,
               let window = limitWindow(from: usage, id: "weekly", label: "7d") {
                windows.append(window)
            }
            for (index, limit) in (decoded.limits ?? []).enumerated() {
                guard let detail = limit.detail else { continue }
                let label = windowLabel(for: limit.window) ?? "window"
                if let window = limitWindow(from: detail, id: "rolling-\(index)-\(label)", label: label) {
                    windows.append(window)
                }
            }
            if let usages = decoded.usages {
                if !windows.contains(where: { durationSeconds(for: $0.label) == 5 * 3600 }),
                   let short = planWindow(usages.limit5h, id: "rolling-0-5h", label: "5h") {
                    windows.append(short)
                }
                if !windows.contains(where: { durationSeconds(for: $0.label) == QuotaPace.weekSeconds }),
                   let week = planWindow(usages.limit7d, id: "weekly", label: "7d") {
                    windows.append(week)
                }
                if let month = planWindow(usages.tightestMonth, id: "monthly", label: "1m") {
                    windows.append(month)
                }
            }
            guard let selected = windows.min(by: { $0.remainingPercent < $1.remainingPercent }) else {
                return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .ok,
                    detail: "No usage data", lastUpdated: Date()))
            }

            let state: ProviderStatus.State = selected.remainingPercent <= 10 ? .limited : .ok
            let measuredAt = Date()
            let identity = windows.contains { $0.isQuotaCycle }
                ? await fetchIdentity(accessToken: token, usagesURL: url, connectionID: connection.id) : nil
            return .init(status: ProviderStatus(
                id: "kimi",
                name: "Kimi",
                state: state,
                detail: "\(quotaPercent(selected.remainingPercent)) left",
                lastUpdated: measuredAt,
                remainingPercent: selected.remainingPercent,
                windowLabel: selected.label,
                resetAt: selected.resetAt,
                limitWindows: windows,
                account: identity
            ))
        } catch {
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Offline",
                lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func planWindow(_ window: KimiCodeUsageResponse.PlanWindow?, id: String, label: String) -> ProviderLimitWindow? {
        guard let window, let used = window.usedRatio, used.isFinite else { return nil }
        let remaining = max(0, min(100, 100 - min(1, max(0, used)) * 100))
        return ProviderLimitWindow(id: id, label: label, remainingPercent: remaining, resetAt: parseISO8601(window.resetTime))
    }

    private func fetchIdentity(accessToken: String, usagesURL: URL, connectionID: String) async -> ProviderAccountIdentity? {
        let url = usagesURL.deletingLastPathComponent().appendingPathComponent("me")
        let digest = SHA256.hash(data: Data(accessToken.utf8))
        if let cached = profiles[connectionID], cached.endpoint == url, cached.tokenDigest == digest {
            return cached.identity
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        struct Profile: Decodable {
            let userId: String
            let email: String?
        }
        guard let (data, response) = try? await session.quotaData(for: request, delegate: QuotaRedirectGuard()),
              let http = response as? HTTPURLResponse, http.url == url, (200..<300).contains(http.statusCode),
              let profile = try? decoder.decode(Profile.self, from: data), !profile.userId.isEmpty,
              let host = url.host else { return nil }
        let identity = ProviderAccountIdentity(email: profile.email, organizationID: nil,
            organizationName: nil, subscriptionType: nil, providerUserID: "\(host)\u{0}\(profile.userId)")
        profiles[connectionID] = (url, digest, identity)
        return identity
    }

    private enum RefreshResult {
        case refreshed(KimiCodeAuth)
        case unauthorized
        case failed(ProviderStatus.QuotaFailure, retryAt: Date? = nil)
    }

    private func refreshAuth(auth: KimiCodeAuth, connection: ProviderConnection) async -> RefreshResult {
        guard let refreshToken = auth.refreshToken, !refreshToken.isEmpty else {
            return .unauthorized
        }
        guard let credential = connection.credentialURL(), FileManager.default.isWritableFile(atPath: credential.path),
              (try? FileSafety.checkPath(credential)) != nil else {
            return .failed(.credentialsUnavailable)
        }

        let url = environment(for: connection).tokenURL
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in deviceHeaders(connection: connection) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.timeoutInterval = 15

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken)
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await session.quotaData(for: request, delegate: QuotaRedirectGuard())
            guard let http = response as? HTTPURLResponse else { return .failed(.invalidResponse) }
            let oauthError = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if http.statusCode == 401 || http.statusCode == 403 ||
                (http.statusCode == 400 && oauthError?["error"] as? String == "invalid_grant") {
                return .unauthorized
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 429 {
                    return .failed(.rateLimited, retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
                }
                return .failed(.unavailable)
            }

            let refresh = try decoder.decode(KimiOAuthRefreshResponse.self, from: data)
            let nextAuth = KimiCodeAuth(
                accessToken: refresh.accessToken,
                refreshToken: refresh.refreshToken ?? refreshToken,
                expiresAt: Date().timeIntervalSince1970 + TimeInterval(refresh.expiresIn),
                expiresIn: refresh.expiresIn,
                scope: refresh.scope ?? auth.scope,
                tokenType: refresh.tokenType ?? auth.tokenType
            )
            guard saveAuth(nextAuth, at: credential) else { return .failed(.credentialsUnavailable) }
            return .refreshed(nextAuth)
        } catch {
            return .failed(error is DecodingError ? .invalidResponse : .network)
        }
    }

    private func readAuth(connection: ProviderConnection) -> KimiCodeAuth? {
        let url = connection.credentialURL()!
        guard let data = ProviderFile.read(url) else { return nil }
        return try? decoder.decode(KimiCodeAuth.self, from: data)
    }

    private func saveAuth(_ auth: KimiCodeAuth, at url: URL) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(auth)
            try FileSafety.atomicWrite(data, to: url, mode: 0o600)
            return true
        } catch {
            return false
        }
    }

    private func deviceHeaders(connection: ProviderConnection) -> [String: String] {
        let home = connection.credentialURL()!.deletingLastPathComponent().deletingLastPathComponent()
        let deviceIDURL = home.appendingPathComponent("device_id")
        let rawDeviceID = ProviderFile.text(deviceIDURL, limit: 4096)?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let deviceID = rawDeviceID?.isEmpty == false ? rawDeviceID! : UUID().uuidString

        return [
            "User-Agent": "AI-Fleet/1.0",
            "X-Msh-Platform": "kimi_code_cli",
            "X-Msh-Version": "1.0",
            "X-Msh-Device-Name": Host.current().localizedName ?? "Mac",
            "X-Msh-Device-Model": "Mac",
            "X-Msh-Os-Version": ProcessInfo.processInfo.operatingSystemVersionString,
            "X-Msh-Device-Id": deviceID
        ]
    }

    private func limitWindow(from window: KimiCodeUsageResponse.UsageWindow, id: String, label: String) -> ProviderLimitWindow? {
        let remaining: Double
        let usedCount: Int?
        let limitCount: Int?
        if let limit = window.limit, let used = window.used, limit > 0 {
            remaining = max(0, min(100, 100 - Double(used) / Double(limit) * 100))
            usedCount = used
            limitCount = limit
        } else if let limit = window.limit, let remainingCount = window.remaining, limit > 0 {
            remaining = max(0, min(100, Double(remainingCount) / Double(limit) * 100))
            usedCount = max(0, limit - remainingCount)
            limitCount = limit
        } else if let remainingCount = window.remaining {
            remaining = Double(max(0, min(100, remainingCount)))
            usedCount = nil
            limitCount = nil
        } else {
            return nil
        }

        return ProviderLimitWindow(
            id: id,
            label: label,
            remainingPercent: remaining,
            resetAt: parseISO8601(window.resetTime),
            usedCount: usedCount,
            limitCount: limitCount,
            unit: usedCount == nil ? nil : "quota"
        )
    }

    private func windowLabel(for window: KimiCodeUsageResponse.RateLimitWindow.WindowMeta?) -> String? {
        guard let duration = window?.duration, let unit = window?.timeUnit else { return nil }
        let seconds: Double
        switch unit {
        case "TIME_UNIT_SECOND": seconds = Double(duration)
        case "TIME_UNIT_MINUTE": seconds = Double(duration * 60)
        case "TIME_UNIT_HOUR": seconds = Double(duration * 60 * 60)
        case "TIME_UNIT_DAY": seconds = Double(duration * 60 * 60 * 24)
        default: return nil
        }
        return compactDurationLabel(seconds: seconds)
    }

    private func parseISO8601(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso8601Fractional.date(from: value) ?? iso8601.date(from: value)
    }
}

func compactDurationLabel(seconds: Double?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    let rounded = Int(seconds.rounded())
    let day = 60 * 60 * 24
    let hour = 60 * 60
    let minute = 60

    if rounded >= day, rounded % day == 0 { return "\(rounded / day)d" }
    if rounded >= hour, rounded % hour == 0 { return "\(rounded / hour)h" }
    if rounded >= minute, rounded % minute == 0 { return "\(rounded / minute)m" }
    return "\(rounded)s"
}
