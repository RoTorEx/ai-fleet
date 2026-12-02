import SwiftUI

struct CodexResetCreditText {
    let count: String
    var deadline: String?
    var compactDate: String?
    let detail: String
    var available = false
    var urgent = false

    init(_ credits: CodexResetCredits?, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        guard let credits, credits.earliestExpiry.map({ $0 > now }) != false else {
            count = "Resets unknown"
            detail = "The available Codex reset count is unknown."
            return
        }
        let total = credits.availableCount
        guard total > 0 else {
            count = "No resets"
            detail = "No Codex resets available."
            return
        }
        available = true
        count = total == 1 ? "1 reset" : "\(total) resets"
        let balance = "\(count) available."
        guard let date = credits.earliestExpiry else {
            detail = "\(balance) Expiration not reported."
            return
        }
        urgent = date.timeIntervalSince(now) <= QuotaPace.daySeconds
        var day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        let short = urgent ? formatResetTime(date, now: now, calendar: calendar) : date.formatted(day)
        let prefix = credits.hasAllExpirations ? (total == 1 ? "expires" : "first expires") : "earliest known"
        deadline = "\(prefix) \(short)"
        compactDate = credits.hasAllExpirations ? short : "known \(short)"
        var exact = Date.FormatStyle(date: .long, time: .shortened)
        exact.calendar = calendar
        exact.timeZone = calendar.timeZone
        let missing = total - credits.expirations.count
        let qualifier = missing == 0 ? "" : " \(missing) \(missing == 1 ? "expiry" : "expiries") unknown."
        detail = "\(balance) Earliest \(missing == 0 ? "" : "known ")expiration \(date.formatted(exact)).\(qualifier)"
    }
}

struct CodexResetCreditLabel: View {
    let credits: CodexResetCredits?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let date = credits?.earliestExpiry {
            // Wake only when the warning, the local day or the confirmed balance changes.
            let changes = [Date.distantPast, date.addingTimeInterval(-QuotaPace.daySeconds),
                           Calendar.autoupdatingCurrent.startOfDay(for: date), date].sorted()
            TimelineView(.explicit(changes)) { _ in label(at: .now) }
        } else {
            label(at: .now)
        }
    }

    private func label(at now: Date) -> some View {
        let text = CodexResetCreditText(credits, now: now)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            if text.available {
                Image(systemName: "hourglass")
                    .foregroundStyle(text.urgent ? FleetPalette.warning : FleetPalette.muted)
            }
            ViewThatFits(in: .horizontal) {
                if let deadline = text.deadline, let compact = text.compactDate {
                    Text("\(text.count) · \(deadline)").fixedSize()
                    Text("\(text.count) · \(compact)").fixedSize()
                }
                Text(text.count).fixedSize()
            }
        }
        .font(.system(size: 11)).monospacedDigit()
        .foregroundStyle(text.available || contrast == .increased ? FleetPalette.muted : FleetPalette.faint)
        .lineLimit(1)
        .help(text.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text.detail))
    }
}
