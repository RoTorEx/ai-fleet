import SwiftUI

struct CodexResetCreditText {
    static let warningInterval = 5 * QuotaPace.daySeconds

    let count: String
    let detail: String
    var urgent = false

    init(_ credits: CodexResetCredits?, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        guard let credits else {
            count = "—"
            detail = "The available Codex reset count is unknown."
            return
        }
        let total = credits.availableCount
        guard total > 0 else {
            count = "0"
            detail = "No Codex resets available."
            return
        }

        let expirations = credits.expirations.sorted()
        let stale = expirations.first.map { $0 <= now } ?? false
        count = stale ? "—" : String(total)
        var lines = [stale ? "Reset balance awaiting refresh." : "\(total) \(total == 1 ? "reset" : "resets") available."]
        var exact = Date.FormatStyle(date: .long, time: .shortened)
        exact.calendar = calendar
        exact.timeZone = calendar.timeZone
        for (index, date) in expirations.enumerated() where date > now {
            if date.timeIntervalSince(now) < Self.warningInterval { urgent = true }
            lines.append("Reset \(index + 1) · \(date.formatted(exact))")
        }
        let missing = total - expirations.count
        if missing > 0 {
            lines.append("\(missing) \(missing == 1 ? "expiry" : "expiries") unknown.")
        }
        detail = lines.joined(separator: "\n")
    }
}

struct CodexResetCreditHeader: ViewModifier {
    let credits: CodexResetCredits?
    let showsCredits: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if showsCredits {
            // Warnings start after the five-day boundary and end when the credit expires.
            let changes = (credits?.expirations ?? []).flatMap { date in
                [date.addingTimeInterval(1 - CodexResetCreditText.warningInterval), date]
            }
            TimelineView(.explicit([Date.distantPast] + changes.sorted())) { _ in
                header(content, text: CodexResetCreditText(credits, now: .now))
            }
        } else {
            content
        }
    }

    private func header(_ content: Content, text: CodexResetCreditText) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            content.frame(width: FleetRowMetrics.resetColumnLeading, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(verbatim: "↻ ").hidden().overlay(alignment: .leading) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(text.urgent ? FleetPalette.warning : FleetPalette.muted)
                }
                Text(verbatim: text.count)
            }
            .font(FleetRowMetrics.quotaFont)
            .foregroundStyle(FleetPalette.muted)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(text.detail))
            Spacer(minLength: 0)
        }
        .background {
            if text.urgent {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .systemYellow).opacity(contrast == .increased ? 0.35 : 0.2))
            }
        }
        .contentShape(Rectangle())
        .help(text.detail)
    }
}
