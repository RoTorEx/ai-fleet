import Foundation

struct ProviderLimitWindow: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let remainingPercent: Double
    let resetAt: Date?
    let usedCount: Int?
    let limitCount: Int?
    let unit: String?
    let weeklyModel: String?
    /// Independent model groups have their own short and weekly windows.
    let quotaGroup: String?
    /// An estimate of the plan's tokens left, shown on hover; nil when no estimate is possible.
    var estimatedTokensLeft: Int? = nil

    init(
        id: String,
        label: String,
        remainingPercent: Double,
        resetAt: Date?,
        usedCount: Int? = nil,
        limitCount: Int? = nil,
        unit: String? = nil,
        weeklyModel: String? = nil,
        quotaGroup: String? = nil
    ) {
        self.id = id
        self.label = label
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.usedCount = usedCount
        self.limitCount = limitCount
        self.unit = unit
        self.weeklyModel = weeklyModel
        self.quotaGroup = quotaGroup
    }
}

struct ProviderStatus: Codable, Identifiable, Equatable {
    let id: String
    let providerID: String
    let name: String
    let state: State
    let detail: String
    let lastUpdated: Date?
    let remainingPercent: Double?
    let windowLabel: String?
    let resetAt: Date?
    let limitWindows: [ProviderLimitWindow]
    private(set) var resetCredits: ResetCredits?
    let account: ProviderAccountIdentity?
    let notificationScope: String
    let quotaNotice: String?
    let authentication: Authentication
    let quotaState: QuotaState
    let quotaFailure: QuotaFailure?

    private enum CodingKeys: String, CodingKey {
        case id, providerID, name, state, detail, lastUpdated, remainingPercent, windowLabel, resetAt, limitWindows
        // Keep reading cooldown and quota snapshots written by earlier versions.
        case resetCredits = "codexResetCredits"
        case account, notificationScope, quotaNotice, authentication, quotaState, quotaFailure
    }

    init(
        id: String,
        name: String,
        state: State,
        detail: String,
        lastUpdated: Date?,
        remainingPercent: Double? = nil,
        windowLabel: String? = nil,
        resetAt: Date? = nil,
        limitWindows: [ProviderLimitWindow] = [],
        resetCredits: ResetCredits? = nil,
        providerID: String? = nil,
        account: ProviderAccountIdentity? = nil,
        notificationScope: String? = nil,
        quotaNotice: String? = nil,
        authentication: Authentication? = nil,
        quotaState: QuotaState? = nil,
        quotaFailure: QuotaFailure? = nil
    ) {
        self.id = id
        self.providerID = providerID ?? id
        self.name = name
        self.state = state
        self.detail = detail
        self.lastUpdated = lastUpdated
        self.remainingPercent = remainingPercent
        self.windowLabel = windowLabel
        self.resetAt = resetAt
        self.limitWindows = limitWindows
        self.resetCredits = resetCredits
        self.account = account
        self.notificationScope = notificationScope ?? id
        self.quotaNotice = quotaNotice
        self.quotaFailure = quotaFailure
        self.authentication = authentication ?? {
            switch state {
            case .ok, .limited: return .signedIn
            case .noKey: return .signInRequired
            case .offline: return .unknown
            case .notInstalled: return .notInstalled
            }
        }()
        self.quotaState = quotaState ?? {
            if quotaNotice != nil { return remainingPercent == nil ? .unavailable : .stale }
            if let remainingPercent { return remainingPercent <= 0 ? .exhausted : .available }
            return state == .offline && lastUpdated != nil ? .unavailable : .unknown
        }()
    }

    enum QuotaFailure: String, Codable {
        case cliMissing, signInRequired, identityUnverified, credentialsUnavailable, credentialsExpired
        case accessDenied, rateLimited, network, invalidResponse, unsupported, unavailable
        /// The provider accepted the login but requires the account owner to verify it first.
        case accountVerification
    }
    var quotaFailureReason: QuotaFailure? {
        if let quotaFailure { return quotaFailure }
        if authentication == .notInstalled { return .cliMissing }
        if authentication == .signInRequired { return .signInRequired }
        if authentication == .accessDenied { return .accessDenied }
        if authentication == .unknown { return .identityUnverified }
        if quotaState == .unsupported { return .unsupported }
        return hasCurrentQuota ? nil : .unavailable
    }

    enum State: String, Codable {
        case ok
        case limited
        case offline
        case noKey
        case notInstalled
    }

    enum Authentication: String, Codable {
        case signedIn, signInRequired, accessDenied, unknown, notInstalled

        var marker: String {
            switch self {
            case .signedIn: return "○"
            case .signInRequired, .accessDenied: return "×"
            case .unknown: return "?"
            case .notInstalled: return "-"
            }
        }
        var needsAccess: Bool { self == .signInRequired || self == .accessDenied }
    }

    enum QuotaState: String, Codable {
        case available, exhausted, stale, unavailable, unsupported, unknown
    }

    var hasCurrentQuota: Bool {
        remainingPercent != nil && hasCurrentQuotaMeasurement
    }

    /// Last-known limits held only by a short 429 pause: the data is minutes old, so the menu
    /// shows it like a current reading instead of greying and moving the row.
    var isBrieflyRateLimited: Bool {
        guard authentication == .signedIn, quotaFailure == .rateLimited, quotaState == .stale,
              remainingPercent != nil, let lastUpdated else { return false }
        let age = Date().timeIntervalSince(lastUpdated)
        return age >= -QuotaPace.clockTolerance && age <= Self.briefRateLimitAge
    }
    static let briefRateLimitAge: TimeInterval = 30 * 60

    var hasCurrentQuotaMeasurement: Bool {
        authentication == .signedIn && quotaNotice == nil &&
            (quotaState == .available || quotaState == .exhausted)
    }

    var isAccountQuotaExhausted: Bool {
        guard quotaState == .exhausted else { return false }
        guard providerID == ProviderCatalog.antigravity.id, !limitWindows.isEmpty else { return true }
        // Antigravity summarizes the account by its lowest window across independent groups.
        // Older Antigravity versions report one independent window per model.
        let groups = Dictionary(grouping: limitWindows) { $0.quotaGroup ?? $0.id }
        return groups.values.allSatisfy { windows in windows.contains { $0.remainingPercent <= 0 } }
    }

    var isInstalled: Bool {
        state != .notInstalled
    }

    func blockingWindow(for window: ProviderLimitWindow) -> ProviderLimitWindow? {
        guard let duration = window.durationSeconds else { return nil }
        return limitWindows.filter { candidate in
            candidate.id != window.id && candidate.quotaGroup == window.quotaGroup && candidate.remainingPercent <= 0 &&
                (candidate.durationSeconds ?? 0) > duration
        }.min { ($0.durationSeconds ?? 0) < ($1.durationSeconds ?? 0) }
    }

    func withAccount(_ identity: ProviderAccountIdentity?) -> ProviderStatus {
        ProviderStatus(id: id, name: name, state: state, detail: detail, lastUpdated: lastUpdated,
                       remainingPercent: remainingPercent, windowLabel: windowLabel, resetAt: resetAt,
                       limitWindows: limitWindows, resetCredits: resetCredits, providerID: providerID, account: identity,
                       notificationScope: notificationScope, quotaNotice: quotaNotice,
                       authentication: authentication, quotaState: quotaState, quotaFailure: quotaFailure)
    }

    /// Old quota windows can be shown as stale. Spendable resets need a confirmed balance.
    func withQuotaNotice(_ notice: String, reason: QuotaFailure? = nil) -> ProviderStatus {
        ProviderStatus(id: id, name: name, state: state, detail: detail, lastUpdated: lastUpdated,
                       remainingPercent: remainingPercent, windowLabel: windowLabel, resetAt: resetAt,
                       limitWindows: limitWindows, providerID: providerID, account: account,
                       notificationScope: notificationScope, quotaNotice: notice,
                       authentication: authentication, quotaState: remainingPercent == nil ? .unavailable : .stale, quotaFailure: reason ?? quotaFailure)
    }
    func withAuthentication(_ authentication: Authentication) -> ProviderStatus {
        ProviderStatus(id: id, name: name, state: state, detail: detail, lastUpdated: lastUpdated,
                       remainingPercent: remainingPercent, windowLabel: windowLabel, resetAt: resetAt,
                       limitWindows: limitWindows, resetCredits: authentication == .signedIn ? resetCredits : nil,
                       providerID: providerID, account: account,
                       notificationScope: notificationScope, quotaNotice: quotaNotice,
                       authentication: authentication, quotaState: quotaState, quotaFailure: quotaFailure)
    }

    func withResetCredits(_ credits: ResetCredits?) -> ProviderStatus {
        var status = self
        status.resetCredits = credits
        return status
    }
}

extension ProviderLimitWindow {
    /// The monthly window is labeled "1m", which on its own would read as one minute.
    var durationSeconds: Double? {
        if id == "monthly" { return 30 * 24 * 60 * 60 }
        let period = quotaGroup == nil ? label : String(label.prefix(while: { $0 != " " }))
        return AIFleet.durationSeconds(for: period)
    }
}

func durationSeconds(for label: String) -> Double? {
    guard label.count >= 2,
          let value = Double(label.dropLast()) else {
        return nil
    }

    switch label.suffix(1) {
    case "s":
        return value
    case "m":
        return value * 60
    case "h":
        return value * 60 * 60
    case "d":
        return value * 60 * 60 * 24
    default:
        return nil
    }
}

// MARK: - Kimi Open Platform (pay-as-you-go balance)

struct KimiBalanceResponse: Codable {
    let data: BalanceData?

    struct BalanceData: Codable {
        let availableBalance: Double?
    }
}

// MARK: - Kimi Code subscription usage

struct KimiCodeUsageResponse: Codable {
    let usage: UsageWindow?
    let limits: [RateLimitWindow]?
    var usages: PlanUsages? = nil

    /// Plans with a monthly allowance report used ratios; the status decoder maps their snake_case keys.
    struct PlanUsages: Codable {
        let limit5h: PlanWindow?
        let limit7d: PlanWindow?
        let limitMonthCode: PlanWindow?
        let limitMonthTotal: PlanWindow?

        enum CodingKeys: String, CodingKey {
            case limit5h = "limit5H"
            case limit7d = "limit7D"
            case limitMonthCode, limitMonthTotal
        }

        var tightestMonth: PlanWindow? {
            [limitMonthCode, limitMonthTotal].compactMap { $0 }.filter { $0.usedRatio?.isFinite == true }
                .max { ($0.usedRatio ?? 0) < ($1.usedRatio ?? 0) }
        }
    }

    struct PlanWindow: Codable {
        let usedRatio: Double?
        let resetTime: String?
    }

    struct UsageWindow: Codable {
        let limit: Int?
        let used: Int?
        let remaining: Int?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case limit
            case used
            case remaining
            case resetTime
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            limit = container.decodeLossyInt(forKey: .limit)
            used = container.decodeLossyInt(forKey: .used)
            remaining = container.decodeLossyInt(forKey: .remaining)
            resetTime = try container.decodeIfPresent(String.self, forKey: .resetTime)
        }
    }

    struct RateLimitWindow: Codable {
        let window: WindowMeta?
        let detail: UsageWindow?

        struct WindowMeta: Codable {
            let duration: Int?
            let timeUnit: String?
        }
    }
}

struct KimiCodeAuth: Codable {
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: TimeInterval?
    var expiresIn: Int?
    var scope: String?
    var tokenType: String?

    var needsRefresh: Bool {
        guard let expiresAt else { return false }
        return expiresAt - Date().timeIntervalSince1970 < 120
    }
}

struct KimiOAuthRefreshResponse: Codable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
    let scope: String?
    let tokenType: String?
}

// MARK: - Codex

struct CodexUsageResponse: Decodable {
    let rateLimit: RateLimit?
    let rateLimitResetCredits: CodexResetCreditReport?

    private enum CodingKeys: String, CodingKey { case rateLimit, rateLimitResetCredits }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rateLimit = try values.decodeIfPresent(RateLimit.self, forKey: .rateLimit)
        rateLimitResetCredits = try? values.decode(CodexResetCreditReport.self, forKey: .rateLimitResetCredits)
    }

    struct RateLimit: Codable {
        let primaryWindow: Window?
        let secondaryWindow: Window?
    }

    struct Window: Codable {
        let usedPercent: Double?
        let limitWindowSeconds: Double?
        let resetAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent
            case limitWindowSeconds
            case resetAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            usedPercent = container.decodeLossyDouble(forKey: .usedPercent)
            limitWindowSeconds = container.decodeLossyDouble(forKey: .limitWindowSeconds)
            resetAt = container.decodeLossyDouble(forKey: .resetAt)
        }
    }
}

struct CodexAuth: Codable {
    let accessToken: String?
    let accountId: String?
    let tokens: Tokens?

    struct Tokens: Codable {
        let accessToken: String?
        let accountId: String?
    }

    var resolvedAccessToken: String? {
        accessToken ?? tokens?.accessToken
    }

    var resolvedAccountID: String? {
        accountId ?? tokens?.accountId
    }
}

extension KeyedDecodingContainer {
    func decodeLossyInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            guard value.isFinite, value >= Double(Int.min), value < Double(Int.max) else { return nil }
            return Int(value)
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }

    func decodeLossyDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(value)
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Double(value)
        }
        return nil
    }
}

extension ProviderLimitWindow {
    var isWeeklyQuota: Bool {
        durationSeconds == QuotaPace.weekSeconds || weeklyModel != nil
    }

    /// A weekly or monthly allowance, as opposed to a short rolling window.
    var isQuotaCycle: Bool { id == "monthly" || isWeeklyQuota }
}
