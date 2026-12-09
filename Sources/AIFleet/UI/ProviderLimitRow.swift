import AppKit
import SwiftUI

/// Every context uses the same mark font. The provider-name metrics own layout;
/// the arrow can extend visually without changing a row's height or baseline.
struct RowMark: View {
    let mark: String

    var body: some View {
        Text("×")
            .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium))
            .hidden()
            .overlay {
                Text(mark == "→" ? "↓" : mark)
                    .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium, design: .monospaced))
                    .rotationEffect(.degrees(mark == "→" ? -90 : 0))
                    .offset(y: mark == "→" ? FleetRowMetrics.nameFontSize * 0.07 : 0)
                    .fixedSize()
            }
    }
}

enum FleetRowMetrics {
    static let nameFontSize: CGFloat = 12
    static let markWidth: CGFloat = 14
    static let markSpacing: CGFloat = 5
    static let quotaFont = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let quotaLabelWidth: CGFloat = 80
    static let quotaValueWidth: CGFloat = 32
    static let quotaColumnSpacing: CGFloat = 7
    static let resetInset: CGFloat = 4
    static let resetColumnLeading = detailIndent + quotaLabelWidth + quotaValueWidth + 2 * quotaColumnSpacing + resetInset
    /// Wide enough for `↻ 12 Nov 10:58` and the `6d 23h 59m 59s` countdown.
    static let resetWidth: CGFloat = 112
    static let quotaLineSpacing: CGFloat = 3
    /// Quota rows sit a little inside the provider name, like a nested list.
    static let detailIndent: CGFloat = markWidth + markSpacing + 10
}

struct ProviderLimitRow: View {
    let entry: MenuAccountConnection
    let mark: String
    let openSettings: () -> Void
    var onSwitched: (String) -> Void = { _ in }
    @ObservedObject private var accounts = AccountStore.shared
    @ObservedObject private var service = StatusService.shared
    @ObservedObject private var codexProfiles = CodexMonitoringStore.shared
    @ObservedObject private var providerLaunch = ProviderLaunchStore.shared
    @ObservedObject private var vendorUpdates = VendorUpdateStore.shared
    @State private var isRowHovered = false
    @State private var isNameHovered = false
    @State private var isSwitchHovered = false
    @State private var nameFrame: CGRect = .zero
    private var status: ProviderStatus { entry.status }
    private var presentation: MenuConnectionState { MenuConnectionState(status: status) }
    private var showsResetCredits: Bool {
        !entry.isSetup && !entry.account.badge.isEmpty && status.authentication == .signedIn
    }
    private var color: Color { presentation.available ? rowColor(for: status) : FleetPalette.muted }
    private var markAccessibility: String {
        switch mark {
        case "↓": return "current account, lowest remaining quota"
        case "→": return "current account"
        case "": return "connected"
        case "×": return "sign in required"
        default: return "unavailable"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: FleetRowMetrics.markSpacing) {
                RowMark(mark: mark)
                    .foregroundColor(color)
                    .frame(width: FleetRowMetrics.markWidth, alignment: .center)
                    .accessibilityLabel(markAccessibility)
                Button(action: showActions) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(status.name)
                            .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium))
                        Text("(\(entry.accountScope))")
                            .font(.system(size: 10, weight: .medium))
                        if let update = providerUpdates.first {
                            updateMark(update)
                        }
                    }
                    .foregroundColor(color)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    // Hover highlight shows the name is clickable.
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(isNameHovered ? 0.1 : 0))
                    )
                    .contentShape(Rectangle())
                    .background(GeometryReader { geometry in
                        Color.clear
                            .onAppear { nameFrame = geometry.frame(in: .global) }
                            .onChange(of: geometry.frame(in: .global)) { nameFrame = $0 }
                    })
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.horizontal, -4)
                .onHover { isNameHovered = $0 }
                .accessibilityLabel("\(status.name) (\(entry.accountScope)) actions")
                .accessibilityHint(Text(subscription))
                Spacer(minLength: 0)
            }
            .modifier(ResetCreditHeader(credits: status.resetCredits, showsCredits: showsResetCredits))
            .overlay(alignment: .trailing) {
                if isRowHovered && quickSwitchEligible {
                    Button(action: performQuickSwitch) {
                        Text("Switch")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FleetPalette.value)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(FleetPalette.border.opacity(isSwitchHovered ? 0.9 : 0.55)))
                    }
                    .buttonStyle(.plain)
                    .onHover { isSwitchHovered = $0 }
                    .help(switchActionTitle(provider: status.name, badge: entry.account.badge))
                    .accessibilityLabel(switchActionTitle(provider: status.name, badge: entry.account.badge))
                }
            }
            if !status.limitWindows.isEmpty {
                VStack(alignment: .leading, spacing: FleetRowMetrics.quotaLineSpacing) {
                    ForEach(status.limitWindows) { window in
                        if status.providerID == AntigravityProfile.providerID, window.quotaGroup == nil {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(window.label).font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(color).lineLimit(1)
                                LimitWindowLine(window: window, status: status, isActive: status.hasCurrentQuotaMeasurement || status.isBrieflyRateLimited, showsLabel: false)
                            }
                        } else {
                            LimitWindowLine(window: window, status: status, isActive: status.hasCurrentQuotaMeasurement || status.isBrieflyRateLimited)
                        }
                    }
                }
                .padding(.leading, FleetRowMetrics.detailIndent)
            } else {
                Text(presentation.detail)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(color).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, FleetRowMetrics.detailIndent)
            }
        }
        .contentShape(Rectangle())
        .onHover { isRowHovered = $0 }
    }

    private var connectionPolicy: ConnectionActionPolicy {
        ConnectionActionPolicy.resolve(account: entry.account, connection: entry.connection,
                                       status: status, isCurrentCLI: entry.isCurrentCLI,
                                       isSetup: entry.isSetup, codex: codexProfiles,
                                       launch: providerLaunch, service: service)
    }

    private var actionDisabled: Bool {
        actionsBusy || (entry.usesAccountLogin && codexProfiles.refreshing)
    }

    private var quickSwitchEligible: Bool {
        !entry.isSetup && !entry.account.badge.isEmpty && !actionDisabled && connectionPolicy.canSwitch
    }

    private func performQuickSwitch() {
        if let switched = FleetActions.switchAccount(entry.account, providerID: status.providerID,
                                                     observed: status, confirmTerminalSetup: confirmTerminalSwitchSetup) {
            onSwitched(switched)
        }
    }

    /// Email and plan for this connection, shown at the top of its actions menu.
    private var subscription: String {
        entry.account.tooltip(for: entry.connection, status: status)
            .split(separator: "\n").joined(separator: " · ")
    }

    private var identityLines: [String] {
        let email = status.account?.email ?? entry.account.email
        var lines = email.isEmpty ? [] : [email]
        if let plan = status.account?.planLabel { lines.append("(\(plan))") }
        return lines
    }

    private var actionsBusy: Bool { FleetActions.isBusy }

    /// The native menu acts on the provider and account from this row.
    private func showActions() {
        let menu = accountActions()
        withExtendedLifetime(menu) { menu.popUp(below: nameFrame) }
    }

    private var providerUpdates: [VendorUpdate] { vendorUpdates.updates(for: status.providerID) }

    /// A quiet arrow for an available CLI update; a clock while it waits for sessions.
    @ViewBuilder private func updateMark(_ update: VendorUpdate) -> some View {
        if let sessions = vendorUpdates.waitingSessions(for: status.providerID) {
            Image(systemName: "clock")
                .font(.system(size: 9, weight: .regular))
                .foregroundColor(FleetPalette.faint)
                .help(sessions > 0
                      ? "\(update.providerName) \(update.versions) installs after \(sessions) running session\(sessions == 1 ? "" : "s") end."
                      : "\(update.providerName) \(update.versions) is queued.")
                .accessibilityLabel("Update waiting for sessions")
        } else {
            Image(systemName: "arrow.up")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(FleetPalette.update)
                .help("\(update.providerName) \(update.versions) is available. Click the name to update.")
                .accessibilityLabel("Update available")
        }
    }

    func accountActions() -> ActionMenu {
        let busy = actionsBusy
        var items: [ActionMenu.Item?] = identityLines.map { ActionMenu.Item(title: $0, enabled: false) {} }
        if !items.isEmpty { items.append(nil) }
        // One update serves every account: they all run the same installed CLI.
        let updates = providerUpdates
        if !updates.isEmpty {
            for update in updates {
                items.append(.init(title: vendorUpdates.title(for: update), enabled: !vendorUpdates.isPending(update)) {
                    vendorUpdates.install([update])
                })
            }
            items.append(nil)
        }
        let policy = connectionPolicy
        let actionDisabled = self.actionDisabled
        switch policy.primaryAuth {
        case .setup:
            items.append(.init(title: "Set up connection", enabled: !busy) {
                SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
            })
        case .setAPIKey(let canRemoveKey):
            items.append(.init(title: "Set API key…", enabled: !busy) {
                SettingsNavigation.shared.editCodingPlan(for: entry.account.id); openSettings()
            })
            if canRemoveKey {
                items.append(.init(title: "Remove API key", enabled: !busy) {
                    FleetActions.signOut(entry.account, providerID: status.providerID)
                })
            }
        case .signIn(let title):
            items.append(.init(title: title, enabled: !actionDisabled) {
                if entry.account.badge.isEmpty && (entry.usesAccountLogin || status.providerID == AntigravityProfile.providerID) {
                    SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
                } else {
                    FleetActions.signIn(entry.account, providerID: status.providerID)
                }
            })
        case .signOut:
            items.append(.init(title: "Sign out", enabled: !actionDisabled) {
                FleetActions.signOut(entry.account, providerID: status.providerID)
            })
        case .signInAgainAndSignOut:
            items.append(.init(title: "Sign in again", enabled: !actionDisabled) {
                FleetActions.signIn(entry.account, providerID: status.providerID)
            })
            items.append(.init(title: "Sign out", enabled: !actionDisabled) {
                FleetActions.signOut(entry.account, providerID: status.providerID)
            })
        }
        if policy.canSwitch {
            items.append(.init(title: switchActionTitle(provider: status.name, badge: entry.account.badge), enabled: !actionDisabled) {
                if entry.account.badge.isEmpty {
                    SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
                } else if let switched = FleetActions.switchAccount(entry.account, providerID: status.providerID,
                                                                    observed: status, confirmTerminalSetup: confirmTerminalSwitchSetup) {
                    onSwitched(switched)
                }
            })
        }
        if !entry.isSetup {
            if AccountTerminalLaunch.supports(status.providerID) {
                items.append(.init(title: "Launch in Terminal", enabled: !busy && policy.canLaunch) {
                    Task { await providerLaunch.launchInTerminal(accountID: entry.account.id, connection: entry.connection) }
                })
            }
            if policy.canRemove {
                items.append(.init(title: "Remove…", enabled: !busy && !codexProfiles.refreshing) {
                    if confirmProviderRemoval(status.name, badge: entry.account.badge) { removeConnection() }
                })
            }
        }
        return ActionMenu(items: items)
    }

    private func removeConnection() {
        guard let account = accounts.accounts.first(where: { $0.id == entry.account.id }),
              account.connection(for: status.providerID)?.id == entry.connection.id else { return }
        _ = FleetActions.disconnect(providerID: status.providerID, from: account)
    }
}

@MainActor
func confirmTerminalSwitchSetup() -> Bool {
    let alert = NSAlert()
    alert.messageText = "Terminals are not following Switch yet"
    alert.informativeText = """
        AI Fleet never changes PATH or your shell files. Add this line to your zsh configuration, \
        then open a new terminal. Terminals pick up later switches at their next prompt.

        \(ShellLaunchEnvironment.sourceLine)

        Switch is saved either way; Launch in Terminal works without this line.
        """
    alert.addButton(withTitle: "Switch")
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor
func confirmProviderRemoval(_ provider: String, badge: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Remove \(provider) (\(badge)) from this account?"
    alert.informativeText = "AI Fleet removes this provider link. Credentials, history and running sessions stay on this Mac."
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Remove").hasDestructiveAction = true
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    return alert.runModal() == .alertSecondButtonReturn
}

struct QuotaResetLabel: View {
    let resetAt: Date?
    var now: Date = .now
    var calendar: Calendar = .autoupdatingCurrent
    var blocked = false
    var fixedWidth: CGFloat? = nil
    @State private var hovered = false

    var body: some View {
        let state = QuotaResetState(resetAt: resetAt, now: now)
        let date = blocked ? "-" : state.dateLabel(now: now, calendar: calendar)
        let canCountDown: Bool = {
            if case .upcoming = state { return !blocked }
            return false
        }()
        let showsCountdown = hovered && canCountDown
        Text(date)
        .opacity(showsCountdown ? 0 : 1)
        .frame(width: fixedWidth, alignment: .leading)
        .overlay(alignment: .leading) {
            if showsCountdown {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("⏱ " + QuotaResetState(resetAt: resetAt, now: context.date).text(now: context.date))
                        .fixedSize()
                }
            }
        }
        .font(FleetRowMetrics.quotaFont)
        .lineLimit(1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date)
    }
}

/// "≈157M": whole millions or billions with one decimal under ten; an estimate needs no more.
func estimatedTokensText(_ tokens: Int) -> String {
    let value = Double(max(0, tokens))
    for (scale, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where value >= scale {
        let scaled = value / scale
        return "≈" + (scaled < 10 ? String(format: "%.1f", scaled) : String(format: "%.0f", scaled)) + unit
    }
    return "≈\(Int(value))"
}

struct LimitWindowLine: View {
    let window: ProviderLimitWindow
    let status: ProviderStatus
    var isActive = true
    var showsLabel = true
    @State private var valueHovered = false
    private var grouped: Bool { window.quotaGroup != nil }
    private var menuLabel: String { grouped ? AntigravityUsage.compactMenuLabel(window.label) : window.label }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FleetRowMetrics.quotaColumnSpacing) {
            // Fixed columns keep periods, values and reset dates aligned across providers.
            labelText
                .foregroundColor(windowColor)
                .lineLimit(1)
                .minimumScaleFactor(grouped ? 0.85 : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: FleetRowMetrics.quotaLabelWidth, alignment: .leading)
                .help(grouped ? menuLabel : "")

            // Hovering swaps the percentage for the estimated tokens left in place, like the reset
            // countdown: the estimate is an overlay, so the columns never move.
            let estimate = blockingWindow == nil ? window.estimatedTokensLeft.map(estimatedTokensText) : nil
            let showsEstimate = valueHovered && estimate != nil
            Text(windowValueText)
                .font(FleetRowMetrics.quotaFont)
                .foregroundColor(windowColor)
                .lineLimit(1)
                .fixedSize()
                .opacity(showsEstimate ? 0 : 1)
                .frame(width: FleetRowMetrics.quotaValueWidth, alignment: .trailing)
                .overlay(alignment: .trailing) {
                    if showsEstimate, let estimate {
                        Text(estimate)
                            .font(FleetRowMetrics.quotaFont)
                            .foregroundColor(windowColor)
                            .fixedSize()
                    }
                }
                .contentShape(Rectangle())
                .onHover { valueHovered = $0 }
                .transaction { $0.animation = nil }
                .help(estimate.map { "\($0) tokens left (estimate from this Mac's usage)" } ?? "")

            QuotaResetLabel(resetAt: window.resetAt, blocked: blockingWindow != nil, fixedWidth: FleetRowMetrics.resetWidth)
                .foregroundColor(resetColor)
                .padding(.leading, FleetRowMetrics.resetInset)

            Spacer(minLength: 0)
        }
    }

    /// A qualifier such as "(Fable)" stays smaller than the period it narrows.
    private var labelText: Text {
        guard showsLabel else { return Text("") }
        let label = menuLabel
        guard let split = label.range(of: " (") else { return Text(label).font(FleetRowMetrics.quotaFont) }
        return Text(label[..<split.lowerBound]).font(FleetRowMetrics.quotaFont)
            + Text(label[split.lowerBound...]).font(.system(size: 9, weight: .medium, design: .monospaced))
    }

    private var blockingWindow: ProviderLimitWindow? {
        status.blockingWindow(for: window)
    }

    private var windowValueText: String {
        if blockingWindow != nil {
            return "-"
        }
        return formattedNumber(window.remainingPercent.rounded(.toNearestOrAwayFromZero), fractionDigits: 0) + "%"
    }

    private var resetColor: Color {
        if !isActive { return FleetPalette.muted }
        return blockingWindow == nil ? FleetPalette.muted : FleetPalette.faint
    }

    private var windowColor: Color {
        if !isActive { return FleetPalette.muted }
        if blockingWindow != nil {
            return FleetPalette.faint
        }
        if window.remainingPercent <= 10 {
            return FleetPalette.danger
        }
        if window.remainingPercent <= 25 {
            return FleetPalette.warning
        }
        return FleetPalette.value
    }
}

private func rowColor(for status: ProviderStatus) -> Color {
    if status.authentication.needsAccess || status.authentication == .notInstalled { return FleetPalette.faint }
    if status.authentication == .unknown { return FleetPalette.muted }
    if let remaining = status.remainingPercent {
        if remaining <= 10 { return FleetPalette.danger }
        if remaining <= 25 { return FleetPalette.warning }
    }
    return FleetPalette.value
}

/// Quota rows omit today's date. Credit expiries always include the day and disambiguate later years.
func formatResetTime(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                     includeDate: Bool = false) -> String {
    var clock = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    clock.calendar = calendar
    clock.timeZone = calendar.timeZone
    let time = date.formatted(clock)
    if !includeDate, calendar.isDate(date, inSameDayAs: now) { return time }
    var day = Date.FormatStyle.dateTime.day().month(.abbreviated)
    if includeDate, !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
    day.calendar = calendar
    day.timeZone = calendar.timeZone
    return date.formatted(day) + " " + time
}

extension QuotaResetState {
    func dateLabel(now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        switch self {
        case .notReported: return "—"
        case .due: return "due"
        case .upcoming(let date): return "↻ \(formatResetTime(date, now: now, calendar: calendar))"
        }
    }
}
