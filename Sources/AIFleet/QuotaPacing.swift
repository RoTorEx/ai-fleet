import Foundation

enum QuotaPeriod: String {
    case weekly = "Weekly"
    case monthly = "Monthly"

    var summaryLabel: String { self == .weekly ? "7d" : "1m" }

    func cycle(endingAt reset: Date) -> ClosedRange<Date>? {
        guard reset.timeIntervalSince1970.isFinite else { return nil }
        switch self {
        case .weekly:
            return reset.addingTimeInterval(-QuotaPace.weekSeconds)...reset
        case .monthly:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            guard let start = calendar.date(byAdding: .month, value: -1, to: reset), start < reset else { return nil }
            return start...reset
        }
    }
}

/// Quota pacing for one identity-verified account report in provider percentage units.
struct QuotaPace: Equatable {
    enum State: Equatable {
        /// Fresh observation inside its provider window; pacing values are present.
        case current
        /// Last observation is too old or the provider marked it stale; only the observed percentage is shown.
        case stale
        /// The reported reset has passed (or preceded the observation); the old percentage no longer describes the window.
        case resetPending
        /// The percentage is fresh but the reset timestamp is missing or inconsistent with the window.
        case partial
        /// No trustworthy percentage for this account.
        case unavailable
    }

    /// Observations older than this are not current enough for pacing (see business/provider-statistics.md).
    static let maximumObservationAge: TimeInterval = 15 * 60
    static let daySeconds: TimeInterval = 24 * 60 * 60
    /// Provider windows whose reported duration is exactly one week.
    static let weekSeconds = 7 * daySeconds
    /// Reset timestamps may round against the observation clock by this much.
    static let clockTolerance: TimeInterval = 60

    var state: State = .unavailable
    var usedPercent: Int?
    /// Seconds from `now` to the observed provider reset.
    var timeToReset: TimeInterval?
    /// Pace target for the current provider day.
    var dailyBudgetPercent: Double?
    /// Daily budget minus used, in percentage points; positive means under budget.
    var headroomPoints: Double?
    /// Remaining percentage per day that lasts exactly until the reset.
    var sustainablePercentPerDay: Double?

    static func make(report: StatisticsProviderReport, window selected: ProviderLimitWindow? = nil, now: Date,
                     maximumAge: TimeInterval = QuotaPace.maximumObservationAge) -> QuotaPace {
        var pace = QuotaPace()
        let measuredStates: [ProviderStatus.QuotaState] = [.available, .exhausted, .stale]
        let trusted = report.quotaAuthentication == .signedIn && measuredStates.contains(report.quotaState)
        guard trusted, let window = selected ?? report.historyWindows.first(where: { $0.weeklyModel == nil }),
              let period = window.historyPeriod,
              (0...100).contains(window.remainingPercent) else { return pace }
        pace.usedPercent = 100 - window.remainingPercent
        guard report.quotaState != .stale, let observed = report.fetchedAt,
              observed <= now.addingTimeInterval(clockTolerance),
              now.timeIntervalSince(observed) <= maximumAge else { pace.state = .stale; return pace }
        guard let reset = window.resetAt, let cycle = period.cycle(endingAt: reset) else { pace.state = .partial; return pace }
        guard reset > now, reset > observed else { pace.state = .resetPending; return pace }
        // A reset further away than one window cannot place the observation inside it.
        guard observed >= cycle.lowerBound.addingTimeInterval(-clockTolerance) else { pace.state = .partial; return pace }
        let budget = budget(at: observed, in: cycle)
        let left = reset.timeIntervalSince(now)
        pace.state = .current
        pace.timeToReset = left
        pace.dailyBudgetPercent = budget
        pace.headroomPoints = budget - Double(100 - window.remainingPercent)
        pace.sustainablePercentPerDay = Double(window.remainingPercent) / (left / daySeconds)
        return pace
    }

    static func days(in cycle: ClosedRange<Date>) -> Int {
        Int((cycle.upperBound.timeIntervalSince(cycle.lowerBound) / daySeconds).rounded())
    }

    static func budget(at date: Date, in cycle: ClosedRange<Date>) -> Double {
        let elapsedDays = floor(max(0, date.timeIntervalSince(cycle.lowerBound)) / daySeconds)
        let dayCount = Double(days(in: cycle))
        return min(dayCount, elapsedDays + 1) * 100 / dayCount
    }
}

extension QuotaPace {
    /// Up to two leading units, with seconds rounded up to the next minute.
    static func countdownText(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, ceil(seconds / 60)))
        let (days, hours, rest) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        if days > 0 { return "\(days)d \(hours)h" }
        return hours > 0 ? "\(hours)h \(rest)m" : "\(rest)m"
    }
}
