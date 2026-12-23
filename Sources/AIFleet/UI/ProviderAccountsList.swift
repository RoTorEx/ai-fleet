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
    /// The same font for measuring which providers fit on a folded account's line.
    static let summaryNSFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let maxFoldedNameWidth: CGFloat = 96
    /// The line of the control that opens or folds all accounts.
    static let foldAllHeight: CGFloat = 12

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
                    if list.accounts.count > 1 {
                        let allOpen = list.accounts.allSatisfy { folds.isOpen($0.id, inUse: $0.inUse) }
                        FoldAllButton(allOpen: allOpen) { folds.setAll(list.accounts.map(\.id), open: !allOpen) }
                    }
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

/// Opens every account, or folds them all once every one is open.
private struct FoldAllButton: View {
    let allOpen: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(allOpen ? "Collapse all" : "Expand all")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(isHovered ? FleetPalette.value : FleetPalette.muted)
                .padding(.horizontal, 4)
                .frame(height: AccountRowMetrics.foldAllHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .padding(.horizontal, -4)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { isHovered = $0 }
        .help(allOpen ? "Fold every account" : "Unfold every account")
        .accessibilityLabel(allOpen ? "Collapse all accounts" : "Expand all accounts")
    }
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
                    summaryLine
                        .font(AccountRowMetrics.summaryFont)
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

    /// A folded account is always one line. When its providers do not all fit, the line keeps the
    /// whole names it has room for and counts the rest; nothing shrinks or is cut short.
    private var summaryLine: some View {
        let lines = menuFoldedSummaries(summary) {
            ($0 as NSString).size(withAttributes: [.font: AccountRowMetrics.summaryNSFont]).width
        }
        return ViewThatFits(in: .horizontal) {
            ForEach(Array(lines.dropLast().enumerated()), id: \.offset) { line in
                summaryText(line.element).lineLimit(1).fixedSize()
            }
            // The count alone is the last resort and may not grow the row either.
            if let count = lines.last { summaryText(count).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryText(_ line: MenuFoldedSummary) -> Text {
        let providers = line.shown.enumerated().reduce(Text(verbatim: "")) { text, item in
            text + Text(verbatim: item.offset == 0 ? "" : MenuFoldedSummary.separator)
                + Text(verbatim: item.element.label).foregroundColor(color(item.element.tone))
        }
        guard !line.hidden.isEmpty else { return providers }
        return providers + Text(verbatim: line.shown.isEmpty ? "" : MenuFoldedSummary.separator)
            + Text(verbatim: line.more).foregroundColor(color(line.moreTone))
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
