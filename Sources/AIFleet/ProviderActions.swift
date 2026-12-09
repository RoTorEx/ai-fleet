import Foundation

/// Unified operation state and connection action policy shared across the menu bar and Settings.
/// Eliminates duplicated provider branching and multi-store busy/cancel checks.
@MainActor
enum FleetActions {
    static var isBusy: Bool {
        ProviderLaunchStore.shared.busy
            || StatusService.shared.signingOutProvider != nil
            || AccountStore.shared.signingInProviderID != nil
            || CodexMonitoringStore.shared.authenticatingID != nil
    }

    static var isAuthenticating: Bool {
        CodexMonitoringStore.shared.authenticatingID != nil
            || AccountStore.shared.signingInProviderID != nil
            || ProviderLaunchStore.shared.signingIn != nil
    }

    static func activeOperationTitle(accounts: AccountStore? = nil,
                                     codex: CodexMonitoringStore? = nil,
                                     launch: ProviderLaunchStore? = nil,
                                     service: StatusService? = nil) -> String? {
        let accounts = accounts ?? .shared
        let codex = codex ?? .shared
        let launch = launch ?? .shared
        let service = service ?? .shared
        if let activeID = codex.authenticatingID,
           let profile = codex.profiles.first(where: { $0.id == activeID }) {
            let badge = accounts.accounts.first { $0.id == profile.accountID }?.badge
            let verb = codex.authenticationAction == .logout ? "Signing out" : "Signing in"
            return badge.map { "\(verb) Codex (\($0))…" } ?? "\(verb) Codex…"
        }
        if let provider = service.signingOutProvider {
            return "Signing out \(ProviderCatalog.definition(for: provider)?.name ?? provider)…"
        }
        if let provider = accounts.signingInProviderID {
            return "Signing in \(ProviderCatalog.definition(for: provider)?.name ?? provider)…"
        }
        if let pending = launch.signingIn {
            let name = ProviderCatalog.definition(for: pending.providerID)?.name ?? pending.providerID
            let badge = accounts.accounts.first { $0.id == pending.accountID }?.badge
            return "Signing in \(name)\(badge.map { " (\($0))" } ?? "")…"
        }
        return nil
    }

    static func cancelActiveOperation() {
        let codex = CodexMonitoringStore.shared
        let accounts = AccountStore.shared
        let launch = ProviderLaunchStore.shared
        if codex.authenticatingID != nil { codex.cancelAuthentication() }
        else if accounts.signingInProviderID != nil { accounts.cancelProviderSignIn() }
        else { launch.cancelSignIn() }
    }

    /// Whether a provider row supports switching right now (including auto-checkpointing a uniquely
    /// matched native Codex login so users never hit a manual "Save Login" prerequisite).
    static func canOfferSwitch(account: FleetAccount, providerID: String, status: ProviderStatus,
                               canSwitch: Bool, codex: CodexMonitoringStore? = nil,
                               service: StatusService? = nil) -> Bool {
        let codex = codex ?? .shared
        let service = service ?? .shared
        guard canSwitch else { return false }
        if providerID == "codex" {
            if codex.profile(for: account) != nil { return true }
            return service.codex.authentication == .signedIn && !account.email.isEmpty &&
                service.codex.account?.email?.caseInsensitiveCompare(account.email) == .orderedSame
        }
        guard ProviderTerminalLaunch.switchProviders.contains(providerID) else { return false }
        if providerID == AntigravityProfile.providerID {
            return status.authentication == .signedIn
        }
        return true
    }

    /// Performs a next-launch switch for any switchable provider. Returns the switched-to label on success.
    @discardableResult
    static func switchAccount(_ account: FleetAccount, providerID: String, observed: ProviderStatus? = nil,
                              confirmTerminalSetup: (() -> Bool)? = nil) -> String? {
        if providerID == "codex" {
            let codex = CodexMonitoringStore.shared
            codex.switchAccount(account, confirmTerminalSetup: confirmTerminalSetup)
            guard codex.error == nil, codex.nextLaunchAccountID == account.id else { return nil }
            return account.badge.isEmpty ? "Codex" : "Codex (\(account.badge))"
        }
        let launch = ProviderLaunchStore.shared
        let service = StatusService.shared
        launch.switchAccount(account, providerID: providerID, global: service.status(for: providerID),
                             observed: observed, confirmTerminalSetup: confirmTerminalSetup)
        guard !launch.messageIsError, launch.selected[providerID] == account.id else { return nil }
        let name = ProviderCatalog.definition(for: providerID)?.name ?? providerID
        return account.badge.isEmpty ? name : "\(name) (\(account.badge))"
    }

    static func signIn(_ account: FleetAccount, providerID: String) {
        if providerID == "codex" {
            let codex = CodexMonitoringStore.shared
            codex.signIn(codex.ensureProfile(for: account))
        } else {
            ProviderLaunchStore.shared.signIn(account, providerID: providerID)
        }
    }

    static func signOut(_ account: FleetAccount, providerID: String) {
        if providerID == "codex", let profile = CodexMonitoringStore.shared.profile(for: account) {
            CodexMonitoringStore.shared.signOut(profile)
        } else {
            ProviderLaunchStore.shared.signOut(account, providerID: providerID)
        }
    }

    static func disconnect(providerID: String, from account: FleetAccount) -> Bool {
        guard !isBusy else { return false }
        if providerID == "codex" {
            guard CodexMonitoringStore.shared.forgetAccount(account) else { return false }
        } else {
            do { try ProviderLaunchStore.shared.forgetProvider(providerID, accountID: account.id) }
            catch { return false }
        }
        AccountStore.shared.detach(providerID, from: account.id)
        StatusService.shared.refresh()
        return true
    }

    static func canLaunchInTerminal(account: FleetAccount, providerID: String, status: ProviderStatus,
                                    launch: ProviderLaunchStore? = nil) -> Bool {
        let launch = launch ?? .shared
        guard AccountTerminalLaunch.supports(providerID), status.authentication == .signedIn else { return false }
        if providerID == "codex" { return true }
        return (try? launch.terminalProfile(for: account, providerID: providerID)) != nil
    }
}

/// Shared descriptor of available actions for one account/provider connection row.
/// Used by both `ProviderLimitRow` (menu bar) and `ConnectionRow` (Settings → Accounts).
struct ConnectionActionPolicy {
    enum PrimaryAuth: Equatable {
        case setup
        case setAPIKey(canRemove: Bool)
        case signIn(title: String)
        case signOut
        case signInAgainAndSignOut
    }

    let primaryAuth: PrimaryAuth
    let canSwitch: Bool
    let canLaunch: Bool
    let canSaveCodexLogin: Bool
    let canRemove: Bool

    @MainActor
    static func resolve(account: FleetAccount, connection: ProviderConnection, status: ProviderStatus,
                        isCurrentCLI: Bool?, isSetup: Bool,
                        codex: CodexMonitoringStore? = nil,
                        launch: ProviderLaunchStore? = nil,
                        service: StatusService? = nil) -> Self {
        let codex = codex ?? .shared
        let launch = launch ?? .shared
        let service = service ?? .shared
        if isSetup {
            return Self(primaryAuth: .setup, canSwitch: false, canLaunch: false, canSaveCodexLogin: false, canRemove: false)
        }
        let providerID = connection.providerID
        let signedIn = status.authentication == .signedIn
        let isCurrent = status.authentication == .signedIn && isCurrentCLI == true
        let switchEligible = FleetActions.canOfferSwitch(account: account, providerID: providerID, status: status,
                                                         canSwitch: !isCurrent, codex: codex, service: service)
        let launchEligible = FleetActions.canLaunchInTerminal(account: account, providerID: providerID,
                                                              status: status, launch: launch)

        if providerID == GLMCodingPlan.providerID {
            return Self(primaryAuth: .setAPIKey(canRemove: status.lastUpdated != nil),
                        canSwitch: false, canLaunch: false, canSaveCodexLogin: false, canRemove: true)
        }
        if providerID == "codex" {
            let profile = codex.profile(for: account)
            let canSave = profile == nil && !account.email.isEmpty &&
                service.codex.account?.email?.caseInsensitiveCompare(account.email) == .orderedSame
            let auth: PrimaryAuth = (profile != nil && signedIn) ? .signOut : .signIn(title: "Sign in")
            return Self(primaryAuth: auth, canSwitch: switchEligible, canLaunch: launchEligible,
                        canSaveCodexLogin: canSave, canRemove: true)
        }
        if providerID == AntigravityProfile.providerID {
            let auth: PrimaryAuth = signedIn ? .signOut : .signIn(title: "Sign in with Google")
            return Self(primaryAuth: auth, canSwitch: switchEligible, canLaunch: launchEligible,
                        canSaveCodexLogin: false, canRemove: true)
        }
        let signOutFailed = service.signOutFailedProvider == providerID && service.globalAccountIDs[providerID] == account.id
        let auth: PrimaryAuth
        if signedIn {
            auth = status.quotaFailure == .credentialsExpired ? .signInAgainAndSignOut : .signOut
        } else if signOutFailed {
            auth = .signOut
        } else {
            auth = .signIn(title: "Sign in")
        }
        return Self(primaryAuth: auth, canSwitch: switchEligible, canLaunch: launchEligible,
                    canSaveCodexLogin: false, canRemove: true)
    }
}
