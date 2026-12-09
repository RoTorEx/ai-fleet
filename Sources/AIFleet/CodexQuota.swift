import CryptoKit
import Foundation

@MainActor
final class CodexQuotaClient {
    private let session: URLSession
    private let poller: QuotaRequestPoller
    private var creditDetailsRetryAt: [String: Date] = [:]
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
        self.poller = QuotaRequestPoller(defaults: defaults, provider: ProviderCatalog.codex,
                                         reuseInterval: QuotaRequestPoller.codexReuseInterval)
    }

    func check(connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        guard let credentials = readCredentials(connection: connection) else {
            return ProviderStatus(id: "codex", name: "Codex", state: .noKey, detail: "Sign in required", lastUpdated: Date())
        }
        let source = (credentials.accountID ?? "") + "\u{0}" + credentials.accessToken
        let key = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        let status = await poller.status(key: key, manualRequestID: manualRequestID) {
            await self.fetchStatus(credentials: credentials, key: key)
        }
        return status.withAccount(credentials.identity)
    }

    private func fetchStatus(credentials: (accessToken: String, accountID: String?, identity: ProviderAccountIdentity?), key: String) async -> QuotaFetchResult {
        let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountId = credentials.accountID {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.quotaData(for: request, delegate: QuotaRedirectGuard())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                    return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .noKey,
                                                                   detail: "Sign in required", lastUpdated: Date()))
                }
                if let http = response as? HTTPURLResponse, http.statusCode == 429 {
                    let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Quota update paused",
                                                lastUpdated: nil, quotaFailure: .rateLimited)
                    return QuotaFetchResult(status: status, rateLimited: true,
                        retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
                }
                return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .offline,
                                         detail: "Unavailable", lastUpdated: Date()))
            }
            let decoded = try decoder.decode(CodexUsageResponse.self, from: data)
            let credits = await fetchResetCredits(for: request, key: key, summary: decoded.rateLimitResetCredits)
            let windows = [
                ("primary", decoded.rateLimit?.primaryWindow),
                ("secondary", decoded.rateLimit?.secondaryWindow)
            ].compactMap { id, window in
                window.flatMap { limitWindow(from: $0, id: id) }
            }
            guard let selected = windows.min(by: { $0.remainingPercent < $1.remainingPercent }) else {
                return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .ok,
                                         detail: "No limit data", lastUpdated: Date(), resetCredits: credits))
            }

            let state: ProviderStatus.State = selected.remainingPercent <= 10 ? .limited : .ok
            return QuotaFetchResult(status: ProviderStatus(
                id: "codex",
                name: "Codex",
                state: state,
                detail: "\(quotaPercent(selected.remainingPercent)) left",
                lastUpdated: Date(),
                remainingPercent: selected.remainingPercent,
                windowLabel: selected.label,
                resetAt: selected.resetAt,
                limitWindows: windows,
                resetCredits: credits
            ))
        } catch {
            return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .offline,
                detail: "Offline", lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func fetchResetCredits(for usageRequest: URLRequest, key: String,
                                   summary: CodexResetCreditReport?) async -> ResetCredits? {
        let fallback = summary?.balance(at: Date(), parseDate: parseISO8601)
        if fallback?.availableCount == 0 { return fallback }
        if let retryAt = creditDetailsRetryAt[key], retryAt > Date() { return fallback }
        creditDetailsRetryAt.removeValue(forKey: key)

        var request = usageRequest
        request.url = usageRequest.url?.deletingLastPathComponent().appendingPathComponent("rate-limit-reset-credits")
        request.timeoutInterval = 5
        guard let (data, response) = try? await session.quotaData(for: request, delegate: QuotaRedirectGuard()),
              let http = response as? HTTPURLResponse else { return fallback }
        if http.statusCode == 429 {
            let now = Date()
            let retry = QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: now)
            creditDetailsRetryAt = creditDetailsRetryAt.filter { $0.value > now }
            creditDetailsRetryAt[key] = max(now.addingTimeInterval(QuotaRequestPoller.initialBackoff), retry ?? now)
            return fallback
        }
        guard (200..<300).contains(http.statusCode),
              let details = try? decoder.decode(CodexResetCreditReport.self, from: data) else { return fallback }
        return details.balance(at: Date(), parseDate: parseISO8601) ?? fallback
    }

    private func readCredentials(connection: ProviderConnection) -> (accessToken: String, accountID: String?, identity: ProviderAccountIdentity?)? {
        guard let url = connection.credentialURL(),
              let data = ProviderFile.read(url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let auth = object as? [String: Any] else {
            return nil
        }

        let nestedTokens = auth["tokens"] as? [String: Any]
        let token = auth["access_token"] as? String ?? nestedTokens?["access_token"] as? String
        let accountID = auth["account_id"] as? String ?? nestedTokens?["account_id"] as? String

        guard let accessToken = token?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
              !accessToken.isEmpty else {
            return nil
        }
        return (accessToken, accountID, CodexProfileIdentity.read(auth: auth, accountID: accountID))
    }

    private func limitWindow(from window: CodexUsageResponse.Window, id: String) -> ProviderLimitWindow? {
        guard let used = window.usedPercent, used.isFinite else { return nil }
        let label = compactDurationLabel(seconds: window.limitWindowSeconds) ?? "window"
        return ProviderLimitWindow(
            id: id,
            label: label,
            remainingPercent: max(0, min(100, 100 - used)),
            resetAt: window.resetAt.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func parseISO8601(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso8601Fractional.date(from: value) ?? iso8601.date(from: value)
    }
}
