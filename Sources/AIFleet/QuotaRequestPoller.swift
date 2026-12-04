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
    static let claude = QuotaRequestPoller(provider: ProviderCatalog.claude)
    static let antigravity = QuotaRequestPoller(provider: ProviderCatalog.antigravity)
    static let glm = QuotaRequestPoller(provider: ProviderCatalog.glm)
    static let qwen = QuotaRequestPoller(provider: ProviderCatalog.qwen)
    static let grok = QuotaRequestPoller(defaults: nil, provider: ProviderCatalog.grok)
    static let codexReuseInterval: TimeInterval = 10
    private static let exhaustedInterval: TimeInterval = 20 * 60
    /// After a 429 the provider is busy with this credential (its own CLI polls the same
    /// endpoint), so automatic checks slow to this interval for `cautionPeriod`; another 429
    /// restarts the period. Manual refresh still requests at once.
    static let cautionInterval: TimeInterval = 15 * 60
    static let cautionPeriod: TimeInterval = 2 * 60 * 60
    static let initialBackoff: TimeInterval = 300
    private static let maxBackoff: TimeInterval = 3600

    private struct Entry: Codable {
        let status: ProviderStatus
        let lastGood: ProviderStatus?
        var automaticAt: Date
        let retryAt: Date?
        let rateLimitFailures: Int
        var cautionUntil: Date? = nil
        var attemptedAt: Date? = nil
    }
    private var entries: [String: Entry]
    private var inFlight: [String: Task<ProviderStatus, Never>] = [:]
    private var lastManualRequest: [String: UUID] = [:]
    private let defaults: UserDefaults?
    private let provider: ProviderDefinition
    private let reuseInterval: TimeInterval
    private let storageKey: String

    init(defaults: UserDefaults? = .standard, provider: ProviderDefinition, reuseInterval: TimeInterval = 300) {
        self.defaults = defaults
        self.provider = provider
        self.reuseInterval = reuseInterval
        let key = "\(provider.id).quota.schedule"
        storageKey = key
        entries = defaults?.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        // Older builds stored a twenty-minute deadline when any Antigravity group ran out.
        if provider.id == ProviderCatalog.antigravity.id {
            for (key, entry) in entries where entry.status.quotaState == .exhausted && entry.retryAt == nil {
                guard !entry.status.isAccountQuotaExhausted, let measuredAt = entry.status.lastUpdated else { continue }
                let deadline = Self.automaticDate(from: measuredAt, interval: reuseInterval, cautionUntil: entry.cautionUntil)
                entries[key]?.automaticAt = min(entry.automaticAt, deadline)
            }
        }
    }

    func status(key: String, now: Date = Date(), manualRequestID: UUID? = nil, automaticInterval: TimeInterval? = nil,
                fetch: @escaping @Sendable () async -> QuotaFetchResult) async -> ProviderStatus {
        if let existing = inFlight[key] {
            if let manualRequestID { lastManualRequest[key] = manualRequestID }
            return await existing.value
        }
        if let entry = entries[key] {
            if entry.retryAt.map({ now < $0 }) == true { return entry.status }
            if let manualRequestID {
                if lastManualRequest[key] == manualRequestID { return entry.status }
            } else {
                var due = entry.automaticAt
                if let automaticInterval, let started = entry.attemptedAt, entry.retryAt == nil {
                    let interval = entry.lastGood?.isAccountQuotaExhausted == true
                        ? Self.exhaustedInterval : automaticInterval
                    due = Self.automaticDate(from: started, interval: interval, cautionUntil: entry.cautionUntil)
                }
                if now < due { return entry.status }
            }
        }
        // An update from an older build can have an active server cooldown.
        let prefix = "\(provider.id).quota.retry.\(key)"
        if entries[key] == nil, let saved = defaults?.double(forKey: prefix + ".at"), saved > now.timeIntervalSince1970 {
            let deadline = Date(timeIntervalSince1970: saved)
            let failures = defaults?.integer(forKey: prefix + ".failures") ?? 0
            let status = paused(lastGood: nil, retryAt: deadline)
            entries[key] = Entry(status: status, lastGood: nil, automaticAt: deadline, retryAt: deadline, rateLimitFailures: failures)
            return status
        }
        if let manualRequestID { lastManualRequest[key] = manualRequestID }
        // The shared request survives a cancelled menu refresh; subsequent opens join it.
        let request = Task { () -> ProviderStatus in
            let result = await fetch()
            return self.record(result, key: key, startedAt: now, automaticInterval: automaticInterval ?? reuseInterval)
        }
        inFlight[key] = request
        let result = await request.value
        inFlight[key] = nil
        return result
    }

    private func record(_ result: QuotaFetchResult, key: String, startedAt: Date,
                        automaticInterval: TimeInterval) -> ProviderStatus {
        let prefix = "\(provider.id).quota.retry.\(key)"
        let previous = entries[key]
        let good: ProviderStatus?
        if result.rateLimited { good = previous?.lastGood }
        else if result.status.hasCurrentQuotaMeasurement { good = result.status }
        else if result.status.authentication.needsAccess { good = nil }
        else { good = previous?.lastGood }
        let caution = result.rateLimited ? startedAt.addingTimeInterval(Self.cautionPeriod)
            : previous?.cautionUntil.flatMap { $0 > startedAt ? $0 : nil }
        let interval = good?.isAccountQuotaExhausted == true ? Self.exhaustedInterval : automaticInterval
        // The 429 itself retries on its backoff deadline. Slower polling starts with the next success.
        var automaticAt = Self.automaticDate(from: startedAt, interval: interval, cautionUntil: result.rateLimited ? nil : caution)
        if provider.id == ProviderCatalog.codex.id, caution == nil,
           let expiry = result.status.resetCredits?.earliestExpiry, expiry > startedAt {
            automaticAt = min(automaticAt, expiry)
        }
        let entry: Entry
        if result.rateLimited {
            let failures = min(5, (previous?.rateLimitFailures ?? defaults?.integer(forKey: prefix + ".failures") ?? 0) + 1)
            let delay = min(Self.maxBackoff, Self.initialBackoff * pow(2, Double(failures - 1)))
            let deadline = max(startedAt.addingTimeInterval(delay), result.retryAt ?? startedAt)
            let status = paused(lastGood: good, retryAt: deadline, evidence: result.status)
            entry = Entry(status: status, lastGood: good, automaticAt: automaticAt, retryAt: deadline, rateLimitFailures: failures,
                          cautionUntil: caution)
        } else {
            entry = Entry(status: result.status, lastGood: good, automaticAt: automaticAt, retryAt: nil, rateLimitFailures: 0,
                          cautionUntil: caution, attemptedAt: startedAt)
        }
        entries[key] = entry
        persist(at: startedAt)
        defaults?.removeObject(forKey: prefix + ".at")
        defaults?.removeObject(forKey: prefix + ".failures")
        return entry.status
    }

    private static func automaticDate(from start: Date, interval: TimeInterval, cautionUntil: Date?) -> Date {
        let next = start.addingTimeInterval(interval)
        guard let cautionUntil else { return next }
        return max(next, min(start.addingTimeInterval(cautionInterval), cautionUntil))
    }

    private func persist(at now: Date) {
        guard let defaults else { return }
        let active = entries.filter { _, entry in
            entry.automaticAt > now || entry.retryAt.map { $0 > now } == true || entry.cautionUntil.map { $0 > now } == true
        }
        defaults.set(try? JSONEncoder().encode(active), forKey: storageKey)
    }

    private func paused(lastGood: ProviderStatus?, retryAt: Date, evidence: ProviderStatus? = nil) -> ProviderStatus {
        let time = retryAt.formatted(date: .omitted, time: .shortened)
        // Preserve the existing stale measurements for Claude and Codex. Other
        // endpoints can be limited before confirming the current user's identity.
        let keepsLastKnown = provider.id == "claude" || provider.id == "codex"
        if keepsLastKnown, let lastGood {
            let measured = lastGood.lastUpdated?.formatted(date: .omitted, time: .shortened) ?? "unknown"
            return lastGood.withQuotaNotice("Last known at \(measured) · retry at \(time)", reason: .rateLimited)
        }
        let notice = "Update paused · retry at \(time)"
        if !keepsLastKnown, let evidence {
            return evidence.withQuotaNotice(notice, reason: .rateLimited)
        }
        let confirmed = provider.id == "claude"
        return ProviderStatus(id: provider.id, name: provider.name, state: .ok,
                              detail: confirmed ? "Signed in · waiting for quota" : "Waiting for quota", lastUpdated: nil,
                              quotaNotice: notice,
                              authentication: confirmed ? .signedIn : .unknown, quotaFailure: .rateLimited)
    }
}
