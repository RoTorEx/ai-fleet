import Combine
import CryptoKit
import Foundation

extension ProviderLimitWindow {
    var isWeeklyQuota: Bool {
        durationSeconds == QuotaPace.weekSeconds || weeklyModel != nil
    }

    var historyPeriod: QuotaPeriod? {
        if id == "monthly" { return .monthly }
        return isWeeklyQuota ? .weekly : nil
    }

    var quotaDisplayLabel: String { id == "monthly" ? "Monthly" : label }
}

extension StatisticsProviderReport {
    var historyWindows: [ProviderLimitWindow] {
        limits.filter { $0.historyPeriod != nil }.sorted {
            if ($0.weeklyModel == nil) != ($1.weeklyModel == nil) { return $0.weeklyModel == nil }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }
}

struct QuotaLimitReading {
    let window: ProviderLimitWindow?
    let measuredAt: Date?
    let now: Date
    let markedStale: Bool

    var usedPercent: Double? {
        guard let window, (0...100).contains(window.remainingPercent) else { return nil }
        return 100 - window.remainingPercent
    }

    var isStale: Bool {
        guard !markedStale, let measuredAt else { return true }
        let age = now.timeIntervalSince(measuredAt)
        return age < -QuotaPace.clockTolerance || age > QuotaPace.maximumObservationAge
    }
}

struct QuotaHistoryKey: Hashable, Codable {
    let provider: String
    let accountID: String
    let windowID: String
    private let identity: String

    init(report: StatisticsProviderReport, window: ProviderLimitWindow) {
        provider = report.provider
        accountID = report.accountID
        windowID = window.id
        let scope = report.identity.providerUserID.map { "user\u{0}" + $0 }
            ?? [report.identity.email, report.identity.organizationID ?? ""].joined(separator: "\u{0}")
        identity = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct QuotaObservation: Codable, Equatable {
    let time: Date
    let reset: Date
    let used: Double

    private enum CodingKeys: String, CodingKey { case time, reset, used, preciseUsed }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        time = try values.decode(Date.self, forKey: .time)
        reset = try values.decode(Date.self, forKey: .reset)
        used = try values.decodeIfPresent(Double.self, forKey: .preciseUsed)
            ?? values.decode(Double.self, forKey: .used)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(time, forKey: .time)
        try values.encode(reset, forKey: .reset)
        // Older builds can still read the history using the whole-percent value.
        let rounded = used.rounded()
        try values.encode(rounded, forKey: .used)
        if used != rounded { try values.encode(used, forKey: .preciseUsed) }
    }

    func sharesCycle(with other: Self) -> Bool {
        abs(reset.timeIntervalSince(other.reset)) <= QuotaPace.clockTolerance
    }

    init(time: Date, reset: Date, used: Double) {
        self.time = time
        self.reset = reset
        self.used = used
    }

    init?(report: StatisticsProviderReport, window: ProviderLimitWindow, now: Date) {
        guard let period = window.historyPeriod, report.quotaAuthentication == .signedIn,
              [.available, .exhausted, .stale].contains(report.quotaState),
              (0...100).contains(window.remainingPercent),
              let time = report.fetchedAt, let reset = window.resetAt,
              time.timeIntervalSince1970.isFinite, let cycle = period.cycle(endingAt: reset),
              time <= now.addingTimeInterval(QuotaPace.clockTolerance),
              time < reset, time >= cycle.lowerBound.addingTimeInterval(-QuotaPace.clockTolerance) else { return nil }
        self.init(time: time, reset: reset, used: 100 - window.remainingPercent)
    }
}

struct QuotaHistory: Codable, Equatable {
    private(set) var records: [QuotaHistoryKey: [QuotaObservation]] = [:]

    mutating func observe(_ reports: [StatisticsProviderReport], now: Date) {
        for report in reports where report.quotaState == .available || report.quotaState == .exhausted {
            for window in report.historyWindows {
                guard let sample = QuotaObservation(report: report, window: window, now: now),
                      now.timeIntervalSince(sample.time) <= QuotaPace.maximumObservationAge else { continue }
                let key = QuotaHistoryKey(report: report, window: window)
                if let last = records[key]?.last {
                    guard last != sample, last.time <= sample.time else { continue }
                    if last.time == sample.time { records[key]?.removeLast() }
                }
                records[key, default: []].append(sample)
            }
        }
    }
}

@MainActor
final class QuotaHistoryStore: ObservableObject {
    static let shared = QuotaHistoryStore()
    @Published private(set) var history = QuotaHistory()
    @Published private(set) var issue: String?
    private let file: URL
    private let writer = DispatchQueue(label: "dev.ai-fleet.quota-history")

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI Fleet", isDirectory: true).appendingPathComponent("weekly-quota-history.json")
        do {
            history = try JSONDecoder().decode(QuotaHistory.self, from: Data(contentsOf: self.file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new installation starts collecting at its first measurement.
        } catch {
            issue = "Could not read the saved quota history."
        }
    }

    func observe(_ reports: [StatisticsProviderReport], now: Date = Date()) {
        var updated = history
        updated.observe(reports, now: now)
        guard updated != history else { return }
        history = updated
        let file = file
        let snapshot = updated
        writer.async { [weak self] in
            let error = Self.save(snapshot, to: file)
            DispatchQueue.main.async { [weak self] in self?.issue = error }
        }
    }

    nonisolated private static func save(_ history: QuotaHistory, to file: URL) -> String? {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(history).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return nil
        } catch {
            return "Could not save quota history. Recent measurements are available in memory."
        }
    }
}

struct QuotaCycleChart {
    struct Forecast: Identifiable {
        enum Period: String, CaseIterable {
            case window = "Window average"
            case day = "Trailing 24h"
        }
        let period: Period
        let atReset: Double
        let exhaustion: Date?
        var id: Period { period }

        func plotEndpoint(reset: Date) -> (time: Date, used: Double) {
            (min(exhaustion ?? reset, reset), min(atReset, 100))
        }
    }

    struct Hour: Identifiable {
        let start: Date
        var percentagePoints: Double? = nil
        var partialPercentagePoints: Double? = nil
        var id: Date { start }
    }

    let pace: QuotaPace
    let period: QuotaPeriod
    let cycleRange: ClosedRange<Date>?
    var cycleStart: Date? { cycleRange?.lowerBound }
    let segments: [[QuotaObservation]]
    let gaps: [(previous: QuotaObservation, next: QuotaObservation)]
    let forecasts: [Forecast]
    let hours: [Hour]
    let cycleResets: [Date]
    let cycleIndex: Int
    let earlyResetAt: Date?
    let now: Date
    let latest: QuotaObservation?
    let planCrossings: [Date]
    let limitCrossings: [Date]
    private let crossingTimes: [Date]
    private let anchorTimes: [Date]
    var sustainablePerHour: Double? { pace.sustainablePercentPerDay.map { $0 / 24 } }
    var isHistorical: Bool { cycleIndex > 0 }

    func cycleReset(offset: Int) -> Date? {
        let next = cycleIndex + offset
        return cycleResets.indices.contains(next) ? cycleResets[next] : nil
    }

    func cycleLabel(calendar: Calendar) -> String? {
        guard let cycle = cycleRange else { return nil }
        let overlaps = [cycleReset(offset: 1), cycleReset(offset: -1)].compactMap { $0 }.contains {
            abs($0.timeIntervalSince(cycle.upperBound)) < cycle.upperBound.timeIntervalSince(cycle.lowerBound) - QuotaPace.clockTolerance
        }
        let thisYear = calendar.component(.year, from: now)
        var format = Date.FormatStyle.dateTime.day().month(.abbreviated)
        if [cycle.lowerBound, cycle.upperBound].contains(where: { calendar.component(.year, from: $0) != thisYear }) {
            format = format.year()
        }
        if overlaps {
            format = format.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        }
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        return "\(cycle.lowerBound.formatted(format)) – \(cycle.upperBound.formatted(format))"
    }

    func measuredUse(at date: Date) -> Double? {
        let segment = segments.first { points in
            guard let first = points.first, let last = points.last else { return false }
            return first.time <= date && date <= last.time
        }
        return segment?.last { $0.time <= date }?.used
    }

    private static func crossings(in segments: [[QuotaObservation]], cycle: ClosedRange<Date>?) -> [Date] {
        guard let cycle else { return [] }
        return segments.flatMap { segment in
            zip(segment, segment.dropFirst()).compactMap { previous, reading in
                let plan = QuotaPace.budget(at: reading.time, in: cycle)
                return previous.used <= plan && reading.used > plan ? reading.time : nil
            }
        }
    }

    func hoverTime(near date: Date) -> Date {
        if gap(at: date) != nil { return date }
        var crossings = crossingTimes
            .filter { abs($0.timeIntervalSince(date)) <= UsageHours.hour }
        if let earlyResetAt, abs(earlyResetAt.timeIntervalSince(date)) <= UsageHours.hour / 2 {
            crossings.append(earlyResetAt)
        }
        if let nearest = crossings.min(by: { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) }) {
            return nearest
        }

        let nearest = anchorTimes.min { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) }
        guard let nearest, abs(nearest.timeIntervalSince(date)) <= UsageHours.hour / 2 else { return date }
        return nearest
    }

    func gap(at date: Date) -> (previous: QuotaObservation, next: QuotaObservation)? {
        gaps.first { $0.previous.time < date && date < $0.next.time }
    }

    func projections(at date: Date) -> [(period: Forecast.Period, used: Double)] {
        guard let latest, date > latest.time else { return [] }
        let used = latest.used
        return forecasts.compactMap { forecast in
            let end = forecast.plotEndpoint(reset: latest.reset)
            guard date <= end.time else { return nil }
            let progress = date.timeIntervalSince(latest.time) / end.time.timeIntervalSince(latest.time)
            return (forecast.period, used + (end.used - used) * progress)
        }
    }

    init(report: StatisticsProviderReport, window: ProviderLimitWindow, history: QuotaHistory,
         now: Date, calendar: Calendar = .autoupdatingCurrent, range: QuotaHistoryRange = .threeDays,
         displayedReset: Date? = nil) {
        self.now = now
        let period = window.historyPeriod ?? .weekly
        self.period = period
        pace = QuotaPace.make(report: report, window: window, now: now)
        var samples = history.records[QuotaHistoryKey(report: report, window: window)] ?? []
        if let sample = QuotaObservation(report: report, window: window, now: now),
           samples.last.map({ $0.time <= sample.time }) ?? true {
            if samples.last?.time == sample.time { samples.removeLast() }
            samples.append(sample)
        }
        let cycles = Self.cycles(in: samples)
        let resets = cycles.compactMap { $0.last?.reset }
        cycleResets = resets
        let index = displayedReset.flatMap { reset in
            resets.firstIndex { abs($0.timeIntervalSince(reset)) <= QuotaPace.clockTolerance }
        } ?? 0
        cycleIndex = index
        let displayed = cycles.isEmpty ? [] : Array(cycles[index])
        let latest = displayed.last
        self.latest = latest
        let cycle = latest.flatMap { period.cycle(endingAt: $0.reset) }
        cycleRange = cycle
        if index > 0, let latest, let next = cycles[index - 1].first {
            earlyResetAt = Self.earlyReset(previous: latest, next: next, period: period)
        } else {
            earlyResetAt = nil
        }
        segments = Self.segments(from: displayed)
        gaps = zip(segments, segments.dropFirst()).compactMap { left, right in
            guard let previous = left.last, let next = right.first,
                  next.time.timeIntervalSince(previous.time) > QuotaPace.maximumObservationAge else { return nil }
            return (previous, next)
        }
        let correction = displayed.indices.dropFirst().last { index in
            displayed[index].used < displayed[index - 1].used
        }
        let forecastSamples = correction.map { Array(displayed[$0...]) } ?? displayed
        if index == 0, pace.state == .current, let cycle {
            forecasts = Self.forecasts(for: forecastSamples, cycleStart: cycle.lowerBound, afterCorrection: correction != nil)
        } else {
            forecasts = []
        }
        planCrossings = Self.crossings(in: segments, cycle: cycle)
        limitCrossings = displayed.indices.compactMap { index -> Date? in
            let reading = displayed[index]
            guard reading.used == 100, index == 0 || displayed[index - 1].used < 100 else { return nil }
            return reading.time
        }
        crossingTimes = planCrossings + limitCrossings + forecasts.compactMap(\.exhaustion)
        anchorTimes = segments.compactMap { $0.count == 1 ? $0.first?.time : nil } + [latest?.time].compactMap { $0 }
        hours = Self.hourlyUsage(samples, window: UsageHours(now: now, calendar: calendar, range: range), now: now)
    }

    private static func earlyReset(previous: QuotaObservation, next: QuotaObservation, period: QuotaPeriod) -> Date? {
        guard let start = period.cycle(endingAt: next.reset)?.lowerBound else { return nil }
        let tolerance = QuotaPace.clockTolerance
        // A lower reading and a new window start together establish the early reset.
        guard next.used < previous.used,
              next.reset.timeIntervalSince(previous.reset) > tolerance,
              previous.reset.timeIntervalSince(start) > tolerance,
              previous.time.timeIntervalSince(start) <= tolerance,
              start.timeIntervalSince(next.time) <= tolerance else { return nil }
        return start
    }

    private static func cycles(in samples: [QuotaObservation]) -> [ArraySlice<QuotaObservation>] {
        var cycles: [ArraySlice<QuotaObservation>] = []
        var end = samples.endIndex
        while end > samples.startIndex {
            let newest = samples[end - 1]
            let start = samples[..<end].lastIndex { !$0.sharesCycle(with: newest) }.map { $0 + 1 } ?? samples.startIndex
            cycles.append(samples[start..<end])
            end = start
        }
        return cycles
    }

    private static func segments(from samples: [QuotaObservation]) -> [[QuotaObservation]] {
        var result: [[QuotaObservation]] = []
        for sample in samples {
            if let previous = result.last?.last,
               sample.used >= previous.used,
               sample.used == previous.used || sample.time.timeIntervalSince(previous.time) <= QuotaPace.maximumObservationAge {
                result[result.count - 1].append(sample)
            } else {
                result.append([sample])
            }
        }
        return result.map { segment in
            segment.indices.compactMap { index in
                index == 0 || index == segment.count - 1 || segment[index].used != segment[index - 1].used
                    ? segment[index] : nil
            }
        }
    }

    private static func forecasts(for samples: [QuotaObservation], cycleStart: Date, afterCorrection: Bool) -> [Forecast] {
        guard let first = samples.first, let last = samples.last else { return [] }
        if afterCorrection, last.time.timeIntervalSince(first.time) < UsageHours.hour { return [] }
        let elapsed = last.time.timeIntervalSince(cycleStart)
        guard elapsed >= UsageHours.hour else { return [] }
        let remainingTime = last.reset.timeIntervalSince(last.time)
        let used = last.used
        func forecast(_ period: Forecast.Period, rate: Double) -> Forecast {
            let estimate = used + rate * remainingTime
            let exhaustion = rate > 0 && estimate >= 100 ? last.time.addingTimeInterval((100 - used) / rate) : nil
            return Forecast(period: period, atReset: estimate, exhaustion: exhaustion)
        }
        var projections = [forecast(.window, rate: used / elapsed)]
        let target = last.time.addingTimeInterval(-24 * UsageHours.hour)
        if let sample = samples.last(where: { $0.time <= target }),
           target.timeIntervalSince(sample.time) <= QuotaPace.maximumObservationAge {
            projections.append(forecast(.day, rate: (last.used - sample.used) / last.time.timeIntervalSince(sample.time)))
        }
        return projections
    }

    private static func hourlyUsage(_ samples: [QuotaObservation], window hours: UsageHours, now: Date) -> [Hour] {
        // Start from the observation just before the selected range.
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].time <= hours.start { lower = middle + 1 } else { upper = middle }
        }
        var firstIndex = max(0, lower - 1)
        return hours.starts.map { start in
            let hourEnd = start.addingTimeInterval(UsageHours.hour)
            let nominalEnd = min(hourEnd, now)
            while firstIndex + 1 < samples.count, samples[firstIndex + 1].time <= start {
                firstIndex += 1
            }
            guard let newest = samples.last else { return Hour(start: start) }
            let end = start == hours.last ? min(nominalEnd, newest.time) : nominalEnd
            guard start < end else { return Hour(start: start) }
            var index = firstIndex
            var complete = samples[index].time <= start && end == hourEnd
            var observed: Double?
            while index + 1 < samples.count, samples[index].time < end {
                let left = samples[index]
                let right = samples[index + 1]
                let delta = right.used - left.used
                if !left.sharesCycle(with: right) || delta < 0 {
                    complete = false
                    // Start a new subtotal when the quota baseline changes inside the hour.
                    if right.time < end { observed = nil }
                } else if right.time.timeIntervalSince(left.time) > QuotaPace.maximumObservationAge
                            || (delta > 0 && (left.time < start || right.time > end)) {
                    complete = false
                } else {
                    observed = (observed ?? 0) + delta
                }
                index += 1
            }
            if complete && samples[index].time >= end {
                return Hour(start: start, percentagePoints: observed)
            }
            return Hour(start: start, partialPercentagePoints: observed)
        }
    }
}
