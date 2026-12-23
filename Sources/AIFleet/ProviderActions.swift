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

    /// The account new sessions of a provider use now: the stored choice, or else the account whose
    /// email the provider's own login reports. Nil when Fleet cannot tell.
    static func launchAccount(providerID: String, accounts: [FleetAccount], global: ProviderStatus,
                              codex: CodexMonitoringStore? = nil, launch: ProviderLaunchStore? = nil) -> FleetAccount? {
        let chosen = providerID == "codex" ? (codex ?? .shared).nextLaunchAccountID
            : ProviderTerminalLaunch.switchProviders.contains(providerID) ? (launch ?? .shared).selected[providerID] : nil
        if let chosen { return accounts.first { $0.id == chosen } }
        guard global.authentication == .signedIn, let email = global.account?.email, !email.isEmpty else { return nil }
        return accounts.filter { $0.connection(for: providerID) != nil }.first { !$0.email.isEmpty && $0.email.caseInsensitiveCompare(email) == .orderedSame }
    }

    /// The one Switch behind the menu, the `ai-fleet` command and a confirmed MCP request: the same
    /// identity checks, then the next-launch selection, then a line in the local record.
    /// `global` is the provider-wide status and `observed` the status of the row being switched to;
    /// a caller that cannot vouch for them passes an unknown status and the checks then refuse or stay cautious.
    /// Returns the switched-to label on success; `switchFailure` then explains a nil.
    @discardableResult
    static func switchAccount(_ account: FleetAccount, providerID: String, observed: ProviderStatus? = nil,
                              global: ProviderStatus? = nil, source: SwitchSource = .menu,
                              requester: SwitchRequester? = nil,
                              codex: CodexMonitoringStore? = nil, launch: ProviderLaunchStore? = nil,
                              accounts: [FleetAccount]? = nil,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              confirmTerminalSetup: (() -> Bool)? = nil) -> String? {
        let accounts = accounts ?? AccountStore.shared.accounts
        let global = global ?? StatusService.shared.status(for: providerID)
        let name = ProviderCatalog.definition(for: providerID)?.name ?? providerID
        let before = launchAccount(providerID: providerID, accounts: accounts, global: global, codex: codex, launch: launch)
        let switched: Bool
        if providerID == "codex" {
            let codex = codex ?? .shared
            codex.switchAccount(account, interactive: source == .menu, confirmTerminalSetup: confirmTerminalSetup)
            switched = codex.error == nil && codex.nextLaunchAccountID == account.id
        } else {
            let launch = launch ?? .shared
            // Only the running app refreshes limits; a command leaves that to the app it signals.
            launch.switchAccount(account, providerID: providerID, global: global, observed: observed,
                                 accounts: accounts, environment: environment, refreshStatus: source != .cli,
                                 confirmTerminalSetup: confirmTerminalSetup)
            switched = !launch.messageIsError && launch.selected[providerID] == account.id
        }
        let failure = switched ? nil : switchFailure(providerID: providerID, codex: codex, launch: launch)
        // A Switch the person cancelled at the terminal-setup note is neither a switch nor a failure.
        if switched || failure != nil {
            SwitchLog.append(SwitchRecord(at: Date(), provider: providerID, from: before.map(SwitchRecord.Party.init),
                to: .init(account), source: source, outcome: switched ? .switched : .failed, detail: failure,
                requester: requester), home: home)
        }
        guard switched else { return nil }
        return account.badge.isEmpty ? name : "\(name) (\(account.badge))"
    }

    /// Why the last Switch of this provider did not happen, when the stores recorded a reason.
    static func switchFailure(providerID: String, codex: CodexMonitoringStore? = nil,
                              launch: ProviderLaunchStore? = nil) -> String? {
        if providerID == "codex" { return (codex ?? .shared).error }
        let launch = launch ?? .shared
        return launch.messageIsError && launch.messageProviderID == providerID ? launch.message : nil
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
