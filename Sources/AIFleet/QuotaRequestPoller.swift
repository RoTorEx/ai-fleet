import Foundation

struct QuotaFetchResult {
    let status: ProviderStatus
    var rateLimited = false
    var retryAt: Date? = nil

    static func retryDate(_ value: String?, now: Date) -> Date? {
        guard let value else { return nil }
        if let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }
}

actor QuotaRequestPoller {
    static let claude = QuotaRequestPoller(provider: ProviderCatalog.claude, reuseInterval: 300)
    static let codexReuseInterval: TimeInterval = 10
    private static let initialBackoff: TimeInterval = 300
    private static let maxBackoff: TimeInterval = 3600

    private struct Entry {
        let status: ProviderStatus
        let lastGood: ProviderStatus?
        let nextAttempt: Date
        let rateLimitFailures: Int
    }
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<ProviderStatus, Never>] = [:]
    private let defaults: UserDefaults
    private let provider: ProviderDefinition
    private let reuseInterval: TimeInterval

    init(defaults: UserDefaults = .standard, provider: ProviderDefinition, reuseInterval: TimeInterval) {
        self.defaults = defaults
        self.provider = provider
        self.reuseInterval = reuseInterval
    }

    func status(key: String, now: Date = Date(),
                fetch: @escaping @Sendable () async -> QuotaFetchResult) async -> ProviderStatus {
        if let existing = inFlight[key] { return await existing.value }
        if let entry = entries[key], now < entry.nextAttempt { return entry.status }
        let prefix = "\(provider.id).quota.retry.\(key)"
        let saved = defaults.double(forKey: prefix + ".at")
        if entries[key] == nil, saved > now.timeIntervalSince1970 {
            let deadline = Date(timeIntervalSince1970: saved)
            let failures = defaults.integer(forKey: prefix + ".failures")
            let status = paused(lastGood: nil, retryAt: deadline)
            entries[key] = Entry(status: status, lastGood: nil, nextAttempt: deadline, rateLimitFailures: failures)
            return status
        }
        // The shared request survives a cancelled menu refresh; subsequent opens join it.
        let request = Task { () -> ProviderStatus in
            let result = await fetch()
            return self.record(result, key: key, startedAt: now)
        }
        inFlight[key] = request
        let result = await request.value
        inFlight[key] = nil
        return result
    }

    private func record(_ result: QuotaFetchResult, key: String, startedAt: Date) -> ProviderStatus {
        let prefix = "\(provider.id).quota.retry.\(key)"
        let previous = entries[key]
        if result.rateLimited {
            let failures = min(5, (previous?.rateLimitFailures ?? defaults.integer(forKey: prefix + ".failures")) + 1)
            let delay = min(Self.maxBackoff, Self.initialBackoff * pow(2, Double(failures - 1)))
            let deadline = max(startedAt.addingTimeInterval(delay), result.retryAt ?? startedAt)
            let status = paused(lastGood: previous?.lastGood, retryAt: deadline)
            entries[key] = Entry(status: status, lastGood: previous?.lastGood, nextAttempt: deadline, rateLimitFailures: failures)
            defaults.set(deadline.timeIntervalSince1970, forKey: prefix + ".at")
            defaults.set(failures, forKey: prefix + ".failures")
            return status
        }
        defaults.removeObject(forKey: prefix + ".at")
        defaults.removeObject(forKey: prefix + ".failures")
        let good = result.status.hasCurrentQuotaMeasurement ? result.status : nil
        entries[key] = Entry(status: result.status, lastGood: good,
                            nextAttempt: startedAt.addingTimeInterval(reuseInterval), rateLimitFailures: 0)
        return result.status
    }

    private func paused(lastGood: ProviderStatus?, retryAt: Date) -> ProviderStatus {
        let time = retryAt.formatted(date: .omitted, time: .shortened)
        if let lastGood {
            let measured = lastGood.lastUpdated?.formatted(date: .omitted, time: .shortened) ?? "unknown"
            return lastGood.withQuotaNotice("Last known at \(measured) · retry at \(time)", reason: .rateLimited)
        }
        let confirmed = provider.id == "claude"
        return ProviderStatus(id: provider.id, name: provider.name, state: .ok,
                              detail: confirmed ? "Signed in · waiting for quota" : "Waiting for quota", lastUpdated: nil,
                              quotaNotice: "Update paused · retry at \(time)",
                              authentication: confirmed ? .signedIn : .unknown, quotaFailure: .rateLimited)
    }
}
