import AppKit
import Foundation

struct CodexMonitoringProfile: Codable, Identifiable, Equatable {
    let id: String
    var label: String
    var accountID: String? = nil
    var credentialHomeID: String? = nil
}

struct CodexMonitoringResult {
    let status: ProviderStatus
    let usage: CodexAccountUsage?
    let usageError: String?
    var usageIdentity: CodexCredentialSwitch.Identity? = nil

}

/// Independent, monitor-only logins. Never imports or overwrites the native home.
@MainActor
final class CodexMonitoringStore: ObservableObject {
    static let shared = CodexMonitoringStore(tracksAccountSignOuts: true, syncsShellEnvironment: true)
    private static let minimumQuotaInterval: TimeInterval = 5 * 60
    @Published private(set) var profiles: [CodexMonitoringProfile]
    @Published private(set) var results: [String: CodexMonitoringResult] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var authenticatingID: String?
    @Published private(set) var authenticationAction: CodexAuthenticationOperation.Action?
    @Published private(set) var errorProfileID: String?
    @Published private(set) var activeAccountID: String?
    @Published private(set) var nextLaunchAccountID: String?
    @Published private(set) var terminalSetupNotice = false
    @Published private(set) var switchBlockedProcessIDs: [Int32]?
    @Published var error: String? {
        didSet { switchBlockedProcessIDs = nil }
    }
    private let defaults: UserDefaults
    private let root: URL
    private let loginAccounts: AccountStore?
    private let tracksAccountSignOuts: Bool
    private let home: URL
    private let syncsShellEnvironment: Bool
    private var standard: URL { home.appendingPathComponent(".codex") }
    private var operation: CodexAuthenticationOperation?
    private var timer: Timer?
    private var quotaInterval = CodexMonitoringStore.minimumQuotaInterval
    private var refreshTask: Task<Void, Never>?
    private var lastRefresh: Date?
    private var lastReportRefresh: Date?
    private var fetchingReports = false
    private var reportRefreshPending = false
    private var pendingManualRequestID: UUID?
    private var isManualRefresh = false
    private var sharedSnapshots: [String: CodexSharedLimitSnapshot]
    private let measure: (URL, Bool, UUID?) async -> CodexMonitoringResult
    private let authenticate: @Sendable (CodexAuthenticationOperation, CodexAuthenticationOperation.Action, URL) throws -> Void

    init(defaults: UserDefaults = .standard, root: URL? = nil, loginAccounts: AccountStore? = nil,
         tracksAccountSignOuts: Bool = false, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         syncsShellEnvironment: Bool = false,
         measure: ((URL, Bool) async -> CodexMonitoringResult)? = nil,
         authenticate: @escaping @Sendable (CodexAuthenticationOperation, CodexAuthenticationOperation.Action, URL) throws -> Void = {
             try $0.run($1, timeout: $1 == .login ? 600 : 30, profileDirectory: $2)
         }) {
        self.defaults = defaults
        self.loginAccounts = loginAccounts
        self.tracksAccountSignOuts = tracksAccountSignOuts
        self.home = home
        self.syncsShellEnvironment = syncsShellEnvironment
        sharedSnapshots = defaults.data(forKey: "codex.sharedLimitSnapshots")
            .flatMap { try? JSONDecoder().decode([String: CodexSharedLimitSnapshot].self, from: $0) } ?? [:]
        self.root = (root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AI Fleet/CodexProfiles", isDirectory: true)).standardizedFileURL
        self.authenticate = authenticate
        if let measure {
            self.measure = { directory, includeReports, _ in await measure(directory, includeReports) }
        } else {
            self.measure = Self.measureProfile
        }
        var ids = Set<String>()
        profiles = (defaults.data(forKey: "codex.monitoringProfiles")
            .flatMap { try? JSONDecoder().decode([CodexMonitoringProfile].self, from: $0) } ?? [])
            .filter { UUID(uuidString: $0.id) != nil && ids.insert($0.id.uppercased()).inserted }
        activeAccountID = defaults.string(forKey: "codex.activeAccountID")
        nextLaunchAccountID = defaults.string(forKey: CodexTerminalLaunch.selectionKey)
        terminalSetupNotice = nextLaunchAccountID != nil &&
            !ShellLaunchEnvironment.isHookLoaded(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    private static func measureProfile(_ directory: URL, includeReports: Bool, manualRequestID: UUID?) async -> CodexMonitoringResult {
        let auth = directory.appendingPathComponent("auth.json")
        let identity = try? CodexCredentialSwitch.identity(at: auth)
        let connection = ProviderConnection(id: directory.lastPathComponent, providerID: "codex", configDirectory: directory.path)
        var status = await StatusService.shared.checkCodex(connection: connection, manualRequestID: manualRequestID)

        if status.authentication == .signInRequired, let identity, !Task.isCancelled,
           (try? CodexCredentialSwitch.identity(at: auth)) == identity {
            let renewed = await Task.detached(priority: .utility) {
                (try? CodexAccountUsageReader(profileDirectory: directory).refreshAuthentication()) != nil
            }.value
            if renewed, (try? CodexCredentialSwitch.identity(at: auth)) == identity {
                status = await StatusService.shared.checkCodex(connection: connection, manualRequestID: manualRequestID)
            }
        }
        guard includeReports, !Task.isCancelled else {
            return CodexMonitoringResult(status: status, usage: nil, usageError: nil)
        }
        let identityError = "Profile identity changed or is unavailable; refresh again."
        guard let identity, (try? CodexCredentialSwitch.identity(at: auth)) == identity else {
            return CodexMonitoringResult(status: status, usage: nil, usageError: identityError)
        }
        let usage = await Task.detached(priority: .utility) {
            try? CodexAccountUsageReader(profileDirectory: directory).read()
        }.value
        let sameIdentity = identity == (try? CodexCredentialSwitch.identity(at: auth))
        return CodexMonitoringResult(status: status, usage: sameIdentity ? usage : nil,
            usageError: !sameIdentity ? identityError
                : usage == nil ? "Account tokens unavailable; quota is shown independently." : nil,
            usageIdentity: sameIdentity && usage != nil ? identity : nil)
    }

    func directory(for profile: CodexMonitoringProfile) throws -> URL {
        guard UUID(uuidString: profile.id) != nil else { throw CodexAuthenticationError.failed }
        let homeID = profile.credentialHomeID ?? profile.id
        guard UUID(uuidString: homeID) != nil else { throw CodexAuthenticationError.failed }
        let directory = root.appendingPathComponent(homeID, isDirectory: true)
        for url in [directory, directory.appendingPathComponent("auth.json"), directory.appendingPathComponent("config.toml")] {
            guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path ||
                    CodexTerminalLaunch.isSharedConfig(url) else {
                throw ProviderLogout.Failure.unsafePath
            }
        }
        return directory
    }

    @discardableResult
    func add(label: String) -> CodexMonitoringProfile {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = CodexMonitoringProfile(id: UUID().uuidString, label: clean.isEmpty ? "Codex account" : clean)
        profiles.append(profile)
        save()
        return profile
    }

    func profile(for account: FleetAccount) -> CodexMonitoringProfile? {
        profiles.first { $0.accountID == account.id }
    }

    @discardableResult
    func ensureProfile(for account: FleetAccount) -> CodexMonitoringProfile {
        if let existing = profile(for: account) { return existing }
        let profile = CodexMonitoringProfile(id: UUID().uuidString, label: account.name, accountID: account.id)
        profiles.append(profile)
        save()
        return profile
    }

    /// Adopt metadata only; credential directories and stable account badges never move.
    func synchronizeAccounts(_ accounts: AccountStore) {
        var changed = false
        for index in profiles.indices where profiles[index].accountID == nil {
            let label = profiles[index].label.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = accounts.accounts.filter {
                (!$0.email.isEmpty && $0.email.caseInsensitiveCompare(label) == .orderedSame) ||
                $0.name.caseInsensitiveCompare(label) == .orderedSame
            }
            let account: FleetAccount
            if matches.count == 1 { account = matches[0] }
            else { account = accounts.add(name: label, email: label.contains("@") ? label : "") }
            guard !profiles.contains(where: { $0.accountID == account.id }) else { continue }
            accounts.attachGlobal("codex", to: account.id)
            profiles[index].accountID = account.id
            changed = true
        }
        if changed { save() }
    }

    func canForgetAccount(_ account: FleetAccount) -> Bool {
        let hasState = profile(for: account) != nil || nextLaunchAccountID == account.id ||
            activeAccountID == account.id || sharedSnapshots[account.id] != nil
        return !hasState || (!refreshing && authenticatingID == nil && !SwitchCoordinator.shared.active.contains("codex"))
    }

    @discardableResult
    func forgetAccount(_ account: FleetAccount) -> Bool {
        guard canForgetAccount(account) else { return false }
        if nextLaunchAccountID == account.id {
            do {
                let url = CodexTerminalLaunch.selectionURL(home: FileManager.default.homeDirectoryForCurrentUser)
                try CodexTerminalLaunch.checkPath(url)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                nextLaunchAccountID = nil
                defaults.removeObject(forKey: CodexTerminalLaunch.selectionKey)
                try ShellLaunchEnvironment.write(home: FileManager.default.homeDirectoryForCurrentUser)
            } catch { self.error = error.localizedDescription; return false }
        }
        if activeAccountID == account.id { activeAccountID = nil; defaults.removeObject(forKey: "codex.activeAccountID") }
        if let profile = profile(for: account) { remove(profile) }
        if sharedSnapshots.removeValue(forKey: account.id) != nil { saveSnapshots() }
        return true
    }

    func observeSharedLogin(_ status: ProviderStatus, accounts: [FleetAccount]) {
        guard let snapshot = CodexSharedLimitSnapshot(status: status) else { return }
        let matching = accounts.filter {
            $0.connection(for: "codex") != nil && !$0.email.isEmpty &&
            $0.email.caseInsensitiveCompare(snapshot.email) == .orderedSame
        }
        guard matching.count == 1, let account = matching.first, profile(for: account) == nil else { return }
        sharedSnapshots[account.id] = snapshot
        saveSnapshots()
    }

    private func saveSnapshots() {
        defaults.set(try? JSONEncoder().encode(sharedSnapshots), forKey: "codex.sharedLimitSnapshots")
    }

    func saveCurrentLogin(_ account: FleetAccount) {
        guard !refreshing, authenticatingID == nil, !SwitchCoordinator.shared.active.contains("codex") else { return }
        do {
            let shared = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            guard try CodexCredentialSwitch.identity(at: shared.appendingPathComponent("auth.json")).email
                .caseInsensitiveCompare(account.email) == .orderedSame else { throw CodexCredentialSwitch.Failure.wrongAccount }
            let profile = ensureProfile(for: account)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try CodexCredentialSwitch.checkpoint(shared: shared, saved: directory(for: profile), expectedEmail: account.email)
            activeAccountID = account.id
            defaults.set(account.id, forKey: "codex.activeAccountID")
            error = nil
            errorProfileID = nil
        } catch { errorProfileID = profile(for: account)?.id; self.error = error.localizedDescription }
    }

    private func launchTarget(for account: FleetAccount, home: URL) throws -> (selection: CodexLaunchSelection, directory: URL) {
        let profile = profile(for: account)
        let standard = home.appendingPathComponent(".codex")
        var usesStandard = true
        if let profile {
            // Decided by what the standard home holds, never by remembered state: its saved
            // copy has a spent refresh token, and using it signs the standard login out.
            let current = CodexTerminalLaunch.login(in: standard)
            if current == .unreadable { throw CodexTerminalLaunch.Failure.standardLoginUnreadable }
            let saved = try? CodexCredentialSwitch.identity(at: self.directory(for: profile).appendingPathComponent("auth.json"))
            usesStandard = current.holds(email: account.email, accountID: saved?.accountID)
        }
        let directory = if let profile, !usesStandard { try self.directory(for: profile) } else { standard }
        let identity = try CodexCredentialSwitch.identity(at: directory.appendingPathComponent("auth.json"))
        guard identity.email.caseInsensitiveCompare(account.email) == .orderedSame else { throw SwitchRecoveryError.identity }
        return (CodexLaunchSelection(accountID: account.id, profileID: profile?.credentialHomeID ?? profile?.id ?? account.id,
            email: account.email, workspaceID: identity.accountID, usesStandardHome: usesStandard), directory)
    }

    func terminalSelection(for account: FleetAccount, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> CodexLaunchSelection {
        guard let connection = account.connection(for: "codex") else { throw CodexTerminalLaunch.Failure.invalidSelection }
        let (selection, _) = try launchTarget(for: account, home: home)
        let identity = ConnectionIdentity(email: selection.email, organizationID: selection.workspaceID)
        guard connection.verifiedIdentity?.matches(identity) != false else { throw SwitchRecoveryError.identity }
        return selection
    }

    func switchAccount(_ account: FleetAccount, interactive: Bool = true, confirmTerminalSetup: (() -> Bool)? = nil) {
        guard !refreshing, authenticatingID == nil, !SwitchCoordinator.shared.active.contains("codex") else { return }
        do {
            guard profile(for: account) != nil else { throw CodexCredentialSwitch.Failure.missingLogin }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let (selection, directory) = try launchTarget(for: account, home: home)
            let validate = { try CodexTerminalLaunch.validateIdentity(selection, directory: directory) }
            if !interactive {
                // Preserve the supported synchronous next-launch CLI; never show a stop dialog here.
                let transition = try ProviderTransitionLock(provider: "codex", home: home, exclusive: true)
                defer { withExtendedLifetime(transition) {} }
                try validate()
                try CodexTerminalLaunch.choose(selection, home: home)
                nextLaunchAccountID = account.id
                defaults.set(account.id, forKey: CodexTerminalLaunch.selectionKey)
                error = nil
                errorProfileID = nil
                return
            }
            if !ShellLaunchEnvironment.isHookLoaded(home: home), let confirmTerminalSetup, !confirmTerminalSetup() { return }
            SwitchCoordinator.shared.perform(provider: "codex", current: nextLaunchAccountID ?? activeAccountID,
                validate: {
                    try validate()
                    guard let executable = CodexTerminalLaunch.nativeExecutable() else { throw SwitchRecoveryError.identity }
                    var environment = ProcessInfo.processInfo.environment
                    for key in ProviderConnection.global("codex").overrideKeys { environment.removeValue(forKey: key) }
                    environment["CODEX_HOME"] = directory.path
                    let scoped = environment
                    let result = await Task.detached(priority: .utility) {
                        LocalCommandReader.read(executableURL: executable,
                            arguments: ["-c", "cli_auth_credentials_store=\"file\"", "login", "status"], environment: scoped)
                    }.value
                    guard result?.exitCode == 0 else { throw SwitchRecoveryError.identity }
                    try validate()
                }, commit: { [self] in
                try CodexTerminalLaunch.choose(selection, home: home)
                nextLaunchAccountID = account.id
                defaults.set(account.id, forKey: CodexTerminalLaunch.selectionKey)
                terminalSetupNotice = !ShellLaunchEnvironment.isHookLoaded(home: home)
                error = nil
                errorProfileID = nil
            }, resolved: { [weak self] in
                guard let self, self.error == SwitchRecoveryError.unknownProcesses.localizedDescription ||
                    self.error == SwitchRecoveryError.timedOut.localizedDescription else { return }
                self.error = nil
                self.errorProfileID = nil
            }, failure: { [weak self] error in
                self?.errorProfileID = self?.profile(for: account)?.id
                self?.error = error.localizedDescription
            })
        } catch {
            errorProfileID = profile(for: account)?.id
            self.error = error.localizedDescription
        }
    }

    /// Recovery-only shared credential replacement; the UI selects future launches instead.
    func replaceSharedLogin(_ account: FleetAccount,
                       sharedDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
                       inventory: () throws -> [Int32] = { try CodexProcessInventory().runningPIDs() }) {
        guard !refreshing, authenticatingID == nil, !SwitchCoordinator.shared.active.contains("codex") else { return }
        do {
            guard let profile = profile(for: account) else { throw CodexCredentialSwitch.Failure.missingLogin }
            let incoming = try directory(for: profile)
            let shared = sharedDirectory
            try CodexCredentialAccess.perform {
                try CodexCredentialSwitch.activate(incoming: incoming, expectedEmail: account.email, shared: shared, inventory: inventory) { email in
                    let matches = AccountStore.shared.accounts.filter { $0.email.caseInsensitiveCompare(email) == .orderedSame }
                    guard matches.count == 1, let previous = matches.first,
                          let saved = self.profile(for: previous) else { return nil }
                    return try self.directory(for: saved)
                }
            }
            activeAccountID = account.id
            defaults.set(account.id, forKey: "codex.activeAccountID")
            error = nil
            errorProfileID = nil
            StatusService.shared.refresh()
        } catch {
            errorProfileID = profile(for: account)?.id
            self.error = error.localizedDescription
            if case CodexAuthenticationError.activeProcesses(let pids) = error {
                switchBlockedProcessIDs = pids
            }
        }
    }

    /// The standard home owns token refresh whenever it holds this profile's identity, whatever
    /// Fleet remembered: Codex refresh tokens are single-use, so spending the saved copy's
    /// token would sign the standard login out. The saved copy is then only checkpointed.
    private func measurementDirectory(for profile: CodexMonitoringProfile) throws -> URL {
        let saved = try directory(for: profile)
        switch CodexTerminalLaunch.login(in: standard) {
        case .unreadable:
            // Codex may be rewriting its login; never fall back to the saved copy meanwhile.
            throw CodexMeasurementDeferred()
        case .holds(let current)
            where (try? CodexCredentialSwitch.identity(at: saved.appendingPathComponent("auth.json"))) == current:
            if let accountID = profile.accountID, activeAccountID != accountID {
                activeAccountID = accountID
                defaults.set(accountID, forKey: "codex.activeAccountID")
            }
            return standard
        default:
            if let activeAccountID, profile.accountID == activeAccountID {
                self.activeAccountID = nil
                defaults.removeObject(forKey: "codex.activeAccountID")
            }
            return saved
        }
    }

    func status(for account: FleetAccount, global: ProviderStatus, accounts: [FleetAccount]) -> ProviderStatus {
        let status: ProviderStatus
        if let profile = profile(for: account) {
            status = results[profile.id]?.status ?? ProviderStatus(id: "codex", name: "Codex", state: .noKey,
                detail: "Sign in required", lastUpdated: nil, authentication: .signInRequired)
        } else if let email = global.account?.email, !account.email.isEmpty,
                  account.email.caseInsensitiveCompare(email) == .orderedSame,
                  accounts.filter({ !$0.email.isEmpty && $0.email.caseInsensitiveCompare(email) == .orderedSame }).count == 1 {
            status = global
        } else {
            if let snapshot = sharedSnapshots[account.id], snapshot.email.caseInsensitiveCompare(account.email) == .orderedSame {
                status = snapshot.status
            } else {
                status = ProviderStatus(id: "codex", name: "Codex", state: .offline,
                    detail: "Connection not saved", lastUpdated: nil, authentication: .unknown)
            }
        }
        if status.authentication == .signedIn, !account.email.isEmpty,
           status.account?.email?.caseInsensitiveCompare(account.email) != .orderedSame {
            return ProviderStatus(id: "codex", name: "Codex", state: .offline,
                detail: "Account mismatch · sign in with the expected email", lastUpdated: status.lastUpdated,
                account: status.account, authentication: .unknown, quotaState: .unavailable)
        }
        return status
    }

    func usage(for account: FleetAccount, global: ProviderStatus, accounts: [FleetAccount]) -> CodexAccountUsage? {
        guard status(for: account, global: global, accounts: accounts).authentication == .signedIn else { return nil }
        if let profile = profile(for: account) { return results[profile.id]?.usage }
        // The old shared statistics cache has no account identity. Never assign it to a badge.
        return nil
    }

    func remove(_ profile: CodexMonitoringProfile) {
        guard authenticatingID == nil, !refreshing else { return }
        profiles.removeAll { $0.id == profile.id }
        results.removeValue(forKey: profile.id)
        if activeAccountID == profile.accountID {
            activeAccountID = nil
            defaults.removeObject(forKey: "codex.activeAccountID")
        }
        // Forget metadata only. Never delete credentials or session history here.
        save()
    }

    func start(pollEvery interval: TimeInterval) {
        guard timer == nil else { return }
        quotaInterval = max(interval, Self.minimumQuotaInterval)
        refresh()
        scheduleQuotaTimer()
    }

    func scheduleQuotaChecks(every interval: TimeInterval) {
        let effectiveInterval = max(interval, Self.minimumQuotaInterval)
        guard effectiveInterval != quotaInterval else { return }
        quotaInterval = effectiveInterval
        if timer != nil { scheduleQuotaTimer() }
    }

    private func scheduleQuotaTimer() {
        timer?.invalidate()
        let now = Date()
        let due = max(now, (lastRefresh ?? now).addingTimeInterval(quotaInterval))
        let next = Timer(fire: due, interval: quotaInterval, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard self?.timer === timer else { return }
                self?.refresh()
            }
        }
        next.tolerance = 5
        timer = next
        RunLoop.main.add(next, forMode: .default)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        reportRefreshPending = false
        pendingManualRequestID = nil
        operation?.cancel()
        refreshTask?.cancel()
    }

    func cancelAuthentication() { operation?.cancel() }

    func signIn(_ profile: CodexMonitoringProfile) { changeAuthentication(.login, profile: profile) }
    func signOut(_ profile: CodexMonitoringProfile) { changeAuthentication(.logout, profile: profile) }

    private func changeAuthentication(_ action: CodexAuthenticationOperation.Action, profile: CodexMonitoringProfile) {
        guard !SwitchCoordinator.shared.active.contains("codex"), authenticatingID == nil, !refreshing, profiles.contains(where: { $0.id == profile.id }) else { return }
        error = nil
        errorProfileID = profile.id
        var directory: URL
        var candidate = profile
        do {
            directory = try self.directory(for: profile)
            if action == .logout || profile.accountID == nil { try CodexCredentialSwitch.checkLegacyConsumers(directory) }
            if action == .logout, let activeAccountID, profile.accountID == activeAccountID {
                let pids = try CodexProcessInventory().runningPIDs()
                guard pids.isEmpty else { throw CodexAuthenticationError.activeProcesses(pids) }
                directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            }
            if action == .login, profile.accountID != nil {
                let key = "accounts.pendingCodex.\(profile.id)"
                candidate.credentialHomeID = defaults.string(forKey: key) ?? UUID().uuidString
                defaults.set(candidate.credentialHomeID, forKey: key)
                directory = try self.directory(for: candidate)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for url in [root, directory] {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
        } catch {
            self.error = error.localizedDescription
            return
        }
        let operation = CodexAuthenticationOperation()
        self.operation = operation
        authenticatingID = profile.id
        authenticationAction = action
        if tracksAccountSignOuts, action == .logout {
            let native = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            let scope = AccountLoginScope(provider: "codex", directory: directory == native ? nil : directory.path)
            StatusService.shared.suppressAccountSignOut(scope)
            if directory == native, let saved = try? self.directory(for: profile) {
                StatusService.shared.suppressAccountSignOut(AccountLoginScope(provider: "codex", directory: saved.path))
            }
        }
        let authenticate = self.authenticate
        let loginCandidate = candidate
        Task {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do { try authenticate(operation, action, directory); return nil }
                catch { return error.localizedDescription }
            }.value
            var outcome = failure
            if failure == nil {
                do {
                    let auth = directory.appendingPathComponent("auth.json")
                    if FileManager.default.fileExists(atPath: auth.path) {
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: auth.path)
                    } else if action == .login {
                        outcome = "Codex did not save this account's login. Retry native sign-in."
                    }
                } catch {
                    outcome = "Could not verify private permissions for this account's login."
                }
            }
            if outcome == nil, action == .login, let accountID = profile.accountID {
                do {
                    let identity = try CodexCredentialSwitch.identity(at: directory.appendingPathComponent("auth.json"))
                    guard let account = (self.loginAccounts ?? AccountStore.shared).accounts.first(where: { $0.id == accountID }),
                          (account.email.isEmpty || ConnectionIdentity.normalize(account.email) == identity.email),
                          let index = self.profiles.firstIndex(where: { $0.id == profile.id }) else {
                        throw SwitchRecoveryError.identity
                    }
                    let previous = try? CodexCredentialSwitch.identity(at: self.directory(for: profile).appendingPathComponent("auth.json"))
                    guard previous == nil || previous?.accountID == identity.accountID else { throw SwitchRecoveryError.identity }
                    guard (self.loginAccounts ?? AccountStore.shared).confirmIdentity(ConnectionIdentity(email: identity.email, organizationID: identity.accountID),
                        provider: "codex", accountID: accountID) else { throw SwitchRecoveryError.identity }
                    self.profiles[index] = loginCandidate
                    if self.activeAccountID == accountID {
                        self.activeAccountID = nil
                        self.defaults.removeObject(forKey: "codex.activeAccountID")
                    }
                    self.defaults.removeObject(forKey: "accounts.pendingCodex.\(profile.id)")
                    self.save()
                } catch { outcome = "Login identity could not be verified. Previous connection was preserved." }
            }
            if failure == nil, action == .logout, profile.accountID == self.activeAccountID {
                if let saved = try? self.directory(for: profile) { try? FileManager.default.removeItem(at: saved.appendingPathComponent("auth.json")) }
                self.activeAccountID = nil
                self.defaults.removeObject(forKey: "codex.activeAccountID")
            }
            self.operation = nil
            self.authenticatingID = nil
            self.authenticationAction = nil
            self.error = outcome
            self.errorProfileID = outcome == nil ? nil : profile.id
            // Even cancellation can race with native completion: discard old identity measurements.
            self.results.removeValue(forKey: profile.id)
            self.lastRefresh = nil
            self.refresh(force: true)
        }
    }

    func joinRefreshForSwitch() async {
        refreshTask?.cancel()
        await refreshTask?.value
    }

    func refreshReports(force: Bool = false) {
        guard force || lastReportRefresh.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        if refreshing && !fetchingReports {
            reportRefreshPending = true
            return
        }
        refresh(force: true, includeReports: true, manualRequestID: nil)
    }

    func refresh(force: Bool = false, manualRequestID: UUID? = nil) {
        refresh(force: force, includeReports: false, manualRequestID: manualRequestID)
    }

    private func refresh(force: Bool, includeReports: Bool, manualRequestID: UUID?) {
        guard !SwitchCoordinator.shared.active.contains("codex") else { return }
        if refreshing {
            if let manualRequestID, !isManualRefresh { pendingManualRequestID = manualRequestID }
            return
        }
        guard authenticatingID == nil, !profiles.isEmpty,
              force || lastRefresh.map({ Date().timeIntervalSince($0) >= quotaInterval }) ?? true else { return }
        refreshing = true
        isManualRefresh = manualRequestID != nil
        fetchingReports = includeReports
        let profiles = self.profiles
        let polledAt = Date()
        refreshTask = Task {
            var byHome: [URL: [CodexMonitoringProfile]] = [:]
            var homes: [URL] = []
            defer {
                if !Task.isCancelled {
                    let completedAt = Date()
                    self.lastRefresh = completedAt
                    self.timer?.fireDate = completedAt.addingTimeInterval(self.quotaInterval)
                    if includeReports { self.lastReportRefresh = completedAt }
                }
                self.refreshing = false
                self.isManualRefresh = false
                self.fetchingReports = false
                self.refreshTask = nil
                let pending = self.pendingManualRequestID
                self.pendingManualRequestID = nil
                if !Task.isCancelled, let pending {
                    self.refresh(force: true, manualRequestID: pending)
                } else if self.reportRefreshPending && !Task.isCancelled {
                    self.reportRefreshPending = false
                    self.refreshReports(force: true)
                }
            }
            for profile in profiles {
                guard !Task.isCancelled else { return }
                do {
                    let directory = try self.measurementDirectory(for: profile)
                    // An unconnected profile must not launch app-server or create credentials.
                    guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("auth.json").path) else {
                        let status = LocalProviderAuth.signedOut.status(for: ProviderCatalog.codex)
                        self.results[profile.id] = CodexMonitoringResult(status: status, usage: nil, usageError: nil)
                        self.observeAccountLogin(status, profile: profile, directory: directory, polledAt: polledAt)
                        continue
                    }
                    if byHome[directory] == nil { homes.append(directory) }
                    byHome[directory, default: []].append(profile)
                } catch is CodexMeasurementDeferred {
                    continue
                } catch {
                    self.recordMeasurementError(error, profile: profile)
                }
            }
            if self.syncsShellEnvironment, (try? CodexTerminalLaunch.readSelection(home: self.home)) != nil {
                // New terminals follow the account the standard home holds now.
                try? ShellLaunchEnvironment.write(home: self.home)
            }
            await QuotaRefreshBatch.run(homes, measure: { await self.measure($0, includeReports, manualRequestID) }) { directory, result in
                for profile in byHome[directory] ?? [] {
                    if !includeReports, result.usage == nil, let previous = self.results[profile.id],
                       let identity = previous.usageIdentity,
                       (try? CodexCredentialSwitch.identity(at: directory.appendingPathComponent("auth.json"))) == identity {
                        self.results[profile.id] = CodexMonitoringResult(status: result.status, usage: previous.usage,
                            usageError: previous.usageError, usageIdentity: identity)
                    } else {
                        self.results[profile.id] = result
                    }
                    self.observeAccountLogin(result.status, profile: profile, directory: directory, polledAt: polledAt)
                    guard let active = self.activeAccountID, profile.accountID == active else { continue }
                    do {
                        let saved = try self.directory(for: profile)
                        guard directory != saved else { continue }
                        let expected = try CodexCredentialSwitch.identity(at: saved.appendingPathComponent("auth.json")).email
                        try CodexCredentialSwitch.checkpoint(shared: directory, saved: saved, expectedEmail: expected)
                    } catch {
                        self.recordMeasurementError(error, profile: profile)
                    }
                }
            }
        }
    }

    private func observeAccountLogin(_ status: ProviderStatus, profile: CodexMonitoringProfile, directory: URL, polledAt: Date) {
        let native = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        guard tracksAccountSignOuts, directory != native, let accountID = profile.accountID else { return }
        StatusService.shared.observeAccountLogin(status, scope: AccountLoginScope(provider: "codex", directory: directory.path),
                                                 accountID: accountID, polledAt: polledAt)
    }

    private func recordMeasurementError(_ error: Error, profile: CodexMonitoringProfile) {
        results.removeValue(forKey: profile.id)
        self.error = error.localizedDescription
        errorProfileID = profile.id
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: "codex.monitoringProfiles")
    }
}

func codexMonitoringTokens(_ usage: CodexAccountUsage?, start: Date?, end: Date?) -> Int? {
    guard let usage else { return nil }
    if start == nil, end == nil { return usage.lifetimeTokens }
    // Missing daily coverage is unknown, never a claimed zero-token period.
    guard !usage.daily.isEmpty else { return nil }
    // These are provider-reported date buckets, not locally timestamped session days.
    return usage.daily.filter { (start == nil || $0.day >= start!) && (end == nil || $0.day <= end!) }
        .reduce(0) { $0 + $1.tokens }
}

private struct CodexMeasurementDeferred: Error {}

private func codexMonitoringIdentity(_ directory: URL) -> String? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("auth.json")),
          let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let tokens = auth["tokens"] as? [String: Any]
    guard let accountID = tokens?["account_id"] as? String ?? auth["account_id"] as? String,
          !accountID.isEmpty else { return nil }
    return accountID
}
