import Foundation

func quotaAvailabilityText(_ statuses: [ProviderStatus]) -> String {
    statuses.isEmpty ? "none installed" : "\(statuses.filter(\.hasCurrentQuota).count)/\(statuses.count) loaded"
}

/// Names the target so the command reads on its own; a blank badge is an unlabeled connection.
func switchActionTitle(provider: String, badge: String) -> String {
    "Switch to \(provider)" + (badge.isEmpty ? "" : " (\(badge))")
}

/// Lowest quota is meaningful only among the accounts selected for provider commands.
func lowestCurrentQuotaConnectionID(in rows: [MenuAccountConnection]) -> String? {
    rows.filter { $0.isCurrentAccount && $0.status.hasCurrentQuota && ($0.status.remainingPercent ?? 0) > 0 }
        .min { ($0.status.remainingPercent ?? 101) < ($1.status.remainingPercent ?? 101) }?.id
}

func menuConnectionMark(_ entry: MenuAccountConnection, lowestID: String?) -> String {
    let state = MenuConnectionState(status: entry.status)
    guard state.available else { return state.marker }
    guard entry.isCurrentAccount else { return "" }
    return entry.id == lowestID ? "↓" : "→"
}

struct MenuConnectionState {
    let status: ProviderStatus
    var available: Bool { status.hasCurrentQuota || status.isBrieflyRateLimited }
    var marker: String { available ? "○" : status.authentication.needsAccess ? "×" : "?" }
    var detail: String {
        if status.providerID == GLMCodingPlan.providerID || status.providerID == "antigravity" && status.quotaFailure == .credentialsExpired
            || status.providerID == "qwen" && [.cliMissing, .credentialsUnavailable].contains(status.quotaFailure) {
            return status.detail
        }
        switch status.quotaFailureReason {
        case .cliMissing: return "CLI not installed"
        case .signInRequired: return "Sign in required"
        case .identityUnverified: return "Login status unknown"
        case .credentialsUnavailable: return "Quota credentials unavailable"
        case .credentialsExpired: return "Quota credentials expired"
        case .accessDenied: return "Quota access denied"
        case .accountVerification: return "Google account needs verification"
        case .rateLimited: return "Quota requests limited"
        case .network: return "Quota network error"
        case .invalidResponse: return "Invalid quota response"
        case .unsupported: return "Limit tracking not supported"
        case .unavailable: return status.quotaState == .stale ? "Last known limits · update pending" : "Limits unavailable"
        case nil: return status.detail
        }
    }
}

struct MenuOperationStatus {
    let title: String
    var detail: String? = nil
    var failed = false

    static func resolve(update: UpdateService.State, refreshing: Bool, signingIn: String? = nil,
                        monitoring: Bool = true) -> Self {
        switch update {
        case .checking: return Self(title: "Checking for updates…")
        case .downloading(let version): return Self(title: "Downloading v\(version)…")
        case .installing(let version): return Self(title: "Installing v\(version)…")
        case .failed(let message): return Self(title: "Update failed", detail: message, failed: true)
        case .idle, .upToDate:
            if let signingIn { return Self(title: signingIn) }
            if refreshing { return Self(title: "Updating limits…") }
            let detail: String?
            if case .upToDate = update { detail = "Latest version installed" } else { detail = nil }
            return Self(title: monitoring ? "Active" : "Paused", detail: detail)
        }
    }
}

/// Tool groups and Greek badges remain stable when the selected account changes.
func sortedAccountProviderRows(_ rows: [MenuAccountConnection]) -> [MenuAccountConnection] {
    rows.sorted { lhs, rhs in
        let toolOrder = lhs.status.name.localizedCaseInsensitiveCompare(rhs.status.name)
        if toolOrder != .orderedSame { return toolOrder == .orderedAscending }
        if lhs.account.badgeIndex != rhs.account.badgeIndex {
            return lhs.account.badgeIndex < rhs.account.badgeIndex
        }
        return lhs.id < rhs.id
    }
}

/// The badge always identifies a Fleet account, regardless of credential storage.
@MainActor
func accountProviderRows(accounts: [FleetAccount], providerID: String, global: ProviderStatus,
                         statusForConnection: (ProviderConnection) -> ProviderStatus?,
                         codex: CodexMonitoringStore) -> [MenuAccountConnection] {
    let linked = accounts.filter { $0.connection(for: providerID) != nil }
    let named = linked.filter { $0.id != FleetAccount.defaultID || !$0.email.isEmpty }
    let shown = named.isEmpty ? linked : named
    return shown.compactMap { account in
        guard let connection = account.connection(for: providerID) else { return nil }
        let status = providerID == "codex" ? connection.status(from: codex.status(for: account, global: global, accounts: accounts))
            : statusForConnection(connection) ?? connection.status(from: LocalProviderAuth.unknown.status(for: ProviderCatalog.definition(for: providerID)!))
        // A stored selection for a provider without Switch (Qwen) no longer reaches any shell.
        let futureDefault = providerID == "codex" ? codex.nextLaunchAccountID
            : ProviderTerminalLaunch.switchProviders.contains(providerID) ? ProviderLaunchStore.shared.selected[providerID] : nil
        // A provider that reports no identity can only be matched when one account is linked.
        let reportsIdentity = !(global.account?.email ?? "").isEmpty
        let currentCLI = futureDefault != nil ? futureDefault == account.id :
            global.authentication == .signedIn && (reportsIdentity
                ? !account.email.isEmpty && global.account?.email?.caseInsensitiveCompare(account.email) == .orderedSame
                : shown.count == 1)
        return MenuAccountConnection(account: account, connection: connection, status: status,
            isSelected: status.authentication == .signedIn,
            isCurrentCLI: currentCLI, usesAccountLogin: providerID == "codex")
    }
}
