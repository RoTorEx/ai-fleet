import AppKit
import SwiftUI

enum AccountRowMetrics {
    static let foldWidth: CGFloat = 9
    /// Provider marks sit under the account badge and provider names under the account name.
    static let indent = foldWidth + FleetRowMetrics.markSpacing
    static let accountSpacing: CGFloat = 6
    /// Extra room below an unfolded account, so the next account does not read as one of its providers.
    static let openBottom: CGFloat = 6
    static let summaryFont = Font.system(size: 11, weight: .medium)
    static let maxFoldedNameWidth: CGFloat = 96

    /// Folded accounts share one name column, so their summaries start at the same place.
    static func nameColumn(_ names: [String]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: FleetRowMetrics.nameFontSize, weight: .semibold)
        let widest = names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(maxFoldedNameWidth, ceil(widest) + 1)
    }
}

/// The Providers tab: accounts on the outside, their providers inside.
struct ProviderAccountsList: View {
    let connections: [MenuAccountConnection]
    let hideSignedOut: Bool
    @ObservedObject var folds: AccountFoldState
    let openSettings: () -> Void
    var onSwitched: (String) -> Void = { _ in }

    var body: some View {
        let list = menuProviderList(connections, hideSignedOut: hideSignedOut)
        let lowestID = lowestCurrentQuotaConnectionID(in: connections)
        let nameWidth = AccountRowMetrics.nameColumn(list.accounts.map(\.account.menuTitle))
        VStack(alignment: .leading, spacing: 10) {
            if list.isEmpty && !connections.isEmpty {
                Text("Signed-out accounts are hidden.")
                    .font(.system(size: 12))
                    .foregroundStyle(FleetPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            if !list.accounts.isEmpty {
                VStack(alignment: .leading, spacing: AccountRowMetrics.accountSpacing) {
                    ForEach(list.accounts) { group in
                        account(group, lowestID: lowestID, nameWidth: nameWidth,
                                isLast: group.id == list.accounts.last?.id)
                    }
                }
            }
            ForEach(list.unassigned) { entry in
                ProviderLimitRow(entry: entry, mark: menuConnectionMark(entry, lowestID: lowestID),
                                 openSettings: openSettings, onSwitched: onSwitched)
            }
        }
        // Folding changes the list in one step: nothing slides under the pointer.
        .transaction { $0.animation = nil }
    }

    private func account(_ group: MenuAccountGroup, lowestID: String?, nameWidth: CGFloat, isLast: Bool) -> some View {
        let isOpen = folds.isOpen(group.id, inUse: group.inUse)
        return VStack(alignment: .leading, spacing: 6) {
            AccountRow(account: group.account, isOpen: isOpen, nameWidth: nameWidth,
                       summary: isOpen ? [] : menuAccountSummary(group.rows, lowestID: lowestID)) {
                folds.toggle(group.id, inUse: group.inUse)
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(group.rows) { entry in
                        ProviderLimitRow(entry: entry, mark: menuConnectionMark(entry, lowestID: lowestID),
                                         openSettings: openSettings, onSwitched: onSwitched, showsAccountScope: false)
                    }
                }
                .padding(.leading, AccountRowMetrics.indent)
                .padding(.bottom, isLast ? 0 : AccountRowMetrics.openBottom)
            }
        }
    }
}

extension FleetAccount {
    var menuTitle: String { name.isEmpty ? email : name }
}

private struct AccountRow: View {
    let account: FleetAccount
    let isOpen: Bool
    let nameWidth: CGFloat
    let summary: [MenuAccountSummaryItem]
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: FleetRowMetrics.markSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(FleetPalette.muted)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: AccountRowMetrics.foldWidth)
                Text(account.badge)
                    .frame(width: FleetRowMetrics.markWidth)
                if isOpen {
                    Text(account.menuTitle).lineLimit(1).truncationMode(.tail)
                } else {
                    // A long name gives way to the summary; unfolding shows it whole.
                    Text(account.menuTitle).lineLimit(1).truncationMode(.tail)
                        .frame(width: nameWidth, alignment: .leading)
                    summaryText
                        .font(AccountRowMetrics.summaryFont)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 4)
                }
            }
            .font(.system(size: FleetRowMetrics.nameFontSize, weight: .semibold))
            .foregroundColor(FleetPalette.value)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .padding(.horizontal, -4)
        .padding(.vertical, -2)
        .onHover { isHovered = $0 }
        .help([account.menuTitle, account.email == account.menuTitle ? "" : account.email]
            .filter { !$0.isEmpty }.joined(separator: " · "))
        .accessibilityLabel("\(account.badge) \(account.menuTitle)")
        .accessibilityValue(isOpen ? "expanded" : (["collapsed"] + summary.map(spoken)).joined(separator: ", "))
    }

    /// Every provider stays whole on its line; the summary wraps only between providers.
    private var summaryText: Text {
        summary.enumerated().reduce(Text(verbatim: "")) { text, item in
            let label = (item.element.mark.isEmpty ? "" : item.element.mark + "\u{00A0}")
                + item.element.name.replacingOccurrences(of: " ", with: "\u{00A0}")
            return text + Text(verbatim: item.offset == 0 ? "" : "   ")
                + Text(verbatim: label).foregroundColor(color(item.element.tone))
        }
    }

    private func color(_ tone: MenuAccountSummaryItem.Tone) -> Color {
        switch tone {
        case .current: return FleetPalette.value
        case .low: return QuotaLevel.low.color
        case .critical: return QuotaLevel.critical.color
        case .spare, .unavailable: return FleetPalette.muted
        }
    }

    private func spoken(_ item: MenuAccountSummaryItem) -> String {
        switch (item.mark, item.tone) {
        case ("×", _): return "\(item.name) sign in required"
        case (_, .unavailable): return "\(item.name) unavailable"
        case (_, .critical): return "\(item.name) quota critical"
        case (_, .low): return "\(item.name) quota low"
        case (_, .current): return "\(item.name) current"
        case (_, .spare): return item.name
        }
    }
}
