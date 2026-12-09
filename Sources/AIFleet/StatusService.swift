import Foundation
import Combine

@MainActor
final class StatusService: ObservableObject {
    static let shared = StatusService()
    private static let claudeAuthorization = ClaudeQuotaAuthorization()

    @Published var kimi: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.kimi)
    @Published var codex: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.codex)
    @Published var claude: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.claude)
    @Published var subscriptions: [ProviderStatus] = []
    @Published private(set) var globalAccountIDs: [String: String] = [:]
    @Published var antigravity: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.antigravity)
    @Published var qwen: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.qwen)
    @Published var grok: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.grok)
    @Published var lastError: String?
    @Published private(set) var isRefreshing = false
    /// Only a refresh the user asked for spins the menu's Refresh icon;
    /// automatic quota polls and the refresh on menu open stay quiet.
    @Published private(set) var isManualRefresh = false
    @Published private(set) var isMonitoring = false
    @Published var notificationStatusText = "Checking"
    @Published var notificationsEnabled = false
    @Published private(set) var signingOutProvider: String?
    @Published private(set) var signOutFailedProvider: String?

    let notifications: NotificationService
    private var notificationObservers = Set<AnyCancellable>()
    private var refreshID: UUID?
    private var pendingManualRequestID: UUID?
    private var timer: Timer?
    private var quotaInterval: TimeInterval = 60
    private var task: Task<Void, Never>?
    private let codexQuota: CodexQuotaClient
    private let kimiQuota: KimiQuotaClient
    private let connectionCheck: ((ProviderConnection) async -> ProviderStatus)?

    var onNotificationAction: ((FleetNotificationAction) -> Void)? {
        get { notifications.onNotificationAction }
        set { notifications.onNotificationAction = newValue }
    }

    private init() {
        let session = URLSession.quotaSession(delegate: QuotaRedirectGuard())
        connectionCheck = nil
        codexQuota = CodexQuotaClient(session: session, defaults: .standard)
        kimiQuota = KimiQuotaClient(session: session, defaults: .standard)
        notifications = NotificationService.shared
        bindNotifications()
    }

    init(session: URLSession, connectionCheck: ((ProviderConnection) async -> ProviderStatus)? = nil) {
        self.connectionCheck = connectionCheck
        codexQuota = CodexQuotaClient(session: session, defaults: nil)
        kimiQuota = KimiQuotaClient(session: session, defaults: nil)
        notifications = NotificationService(defaults: nil)
        bindNotifications()
    }

    private func bindNotifications() {
        notifications.$notificationStatusText
            .assign(to: &$notificationStatusText)
        notifications.$notificationsEnabled
            .assign(to: &$notificationsEnabled)
        notifications.$lastError
            .dropFirst()
            .sink { [weak self] error in self?.lastError = error }
            .store(in: &notificationObservers)
    }

    private static func initialStatus(for provider: ProviderDefinition) -> ProviderStatus {
        if ProviderCatalog.isInstalled(provider) {
            return ProviderStatus(id: provider.id, name: provider.name, state: .offline, detail: "Checking", lastUpdated: nil)
        }
        return notInstalledStatus(for: provider)
    }

    private static func notInstalledStatus(for provider: ProviderDefinition) -> ProviderStatus {
        ProviderStatus(id: provider.id, name: provider.name, state: .notInstalled, detail: "Not installed", lastUpdated: nil)
    }

    private static func disabledStatus(for provider: ProviderDefinition) -> ProviderStatus {
        ProviderStatus(id: provider.id, name: provider.name, state: .ok, detail: "Disabled", lastUpdated: nil, authentication: .unknown)
    }

    var providerStatuses: [ProviderStatus] {
        let configured = Set(AccountStore.shared.accounts.flatMap { $0.connections.map(\.statusID) })
        return subscriptions.filter { configured.contains($0.id) }
    }

    func status(for connection: ProviderConnection) -> ProviderStatus? {
        providerStatuses.first { $0.id == connection.statusID }
    }

    func codingPlanKeyChanged(for connection: ProviderConnection) {
        subscriptions.removeAll { $0.id == connection.statusID }
        refresh()
    }

    func status(for providerID: String) -> ProviderStatus {
        switch providerID {
        case ProviderCatalog.codex.id: return codex
        case ProviderCatalog.kimi.id: return kimi
        case ProviderCatalog.claude.id: return claude
        case ProviderCatalog.antigravity.id: return antigravity
        case ProviderCatalog.qwen.id: return qwen
        case ProviderCatalog.grok.id: return grok
        case ProviderCatalog.glm.id: return GLMCodingPlan.setup
        default:
            return ProviderStatus(id: providerID, name: providerID, state: .notInstalled, detail: "Not installed", lastUpdated: nil)
        }
    }

    // MARK: - Lifecycle & polling

    func start(pollEvery interval: TimeInterval) {
        guard !isMonitoring else { return }
        isMonitoring = true
        quotaInterval = interval
        notifications.configure()
        refresh()
        scheduleQuotaChecks(every: interval)
    }

    func scheduleQuotaChecks(every interval: TimeInterval) {
        guard isMonitoring else { return }
        quotaInterval = interval
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard self?.timer === timer else { return }
                self?.refresh()
            }
        }
        timer?.tolerance = 5
    }

    func stop() {
        isMonitoring = false
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
        refreshID = nil
        pendingManualRequestID = nil
        isRefreshing = false
        isManualRefresh = false
    }

    func refreshAll() {
        guard !isManualRefresh else { return }
        let requestID = UUID()
        refresh(manualRequestID: requestID)
        if AppSettings.shared.isEnabled("codex") {
            CodexMonitoringStore.shared.refresh(force: true, manualRequestID: requestID)
        }
    }

    func refresh(manualRequestID: UUID? = nil) {
        guard signingOutProvider == nil, !ProviderLaunchStore.shared.busy else { return }
        if isRefreshing {
            if let manualRequestID, !isManualRefresh {
                pendingManualRequestID = manualRequestID
                isManualRefresh = true
            }
            return
        }
        let id = UUID()
        let polledAt = Date()
        refreshID = id
        isManualRefresh = manualRequestID != nil
        isRefreshing = true
        task = Task { @MainActor in
            defer {
                if refreshID == id {
                    let pending = pendingManualRequestID
                    pendingManualRequestID = nil
                    isRefreshing = false
                    isManualRefresh = false
                    if !Task.isCancelled, let pending { refresh(manualRequestID: pending) }
                }
            }
            guard !Task.isCancelled else { return }
            lastError = nil
            let connections = ProviderCatalog.all.filter { !$0.executableNames.isEmpty }.map { ProviderConnection.global($0.id) }
                + AccountStore.shared.visibleAccounts.compactMap { $0.connection(for: GLMCodingPlan.providerID) }
            var results: [ProviderStatus] = []
            await QuotaRefreshBatch.run(connections, measure: {
                await self.checkConnection($0, manualRequestID: manualRequestID)
            }) { _, result in
                results.append(result)
            }
            guard !Task.isCancelled else { return }
            let accounts = AccountStore.shared
            applyGlobalStatuses(results, accounts: accounts)
            for status in results where status.id == status.providerID {
                observeAccountLogin(status, scope: AccountLoginScope(provider: status.providerID),
                                    accountID: globalAccountIDs[status.providerID], polledAt: polledAt)
            }
            let privateConnections = ProviderLaunchStore.shared.profiles.compactMap { profile -> (ProviderConnection, ProviderConnection)? in
                guard let source = ProviderLaunchStore.shared.connection(profile, accounts: AccountStore.shared.accounts),
                      let original = AccountStore.shared.accounts.first(where: { $0.id == profile.accountID })?.connection(for: profile.providerID) else { return nil }
                return (source, original)
            }
            @MainActor func applyPrivateStatus(connection: ProviderConnection, original: ProviderConnection, result: ProviderStatus) {
                guard let account = accounts.accounts.first(where: { $0.connection(for: connection.providerID)?.id == connection.id }) else { return }
                let status = applyScopedStatus(result, connection: connection, expectedEmail: account.email, presentation: original)
                observeAccountLogin(status, scope: AccountLoginScope(provider: connection.providerID, directory: connection.configDirectory),
                                    accountID: account.id, polledAt: polledAt)
            }
            let claudeConnections = privateConnections.filter { $0.0.providerID == "claude" }
            await QuotaRefreshBatch.run(claudeConnections, measure: { await self.checkConnection($0.0, manualRequestID: manualRequestID) }) { pair, result in
                applyPrivateStatus(connection: pair.0, original: pair.1, result: result)
            }
            guard !Task.isCancelled else { return }
            for (connection, original) in privateConnections where connection.providerID != "claude" {
                let result = await checkConnection(connection, manualRequestID: manualRequestID)
                guard !Task.isCancelled else { return }
                applyPrivateStatus(connection: connection, original: original, result: result)
            }
            CodexMonitoringStore.shared.observeSharedLogin(codex, accounts: AccountStore.shared.accounts)
            // Drive Codex saved-profile monitoring from the single quota schedule (respecting its 5m floor).
            if manualRequestID == nil, AppSettings.shared.isEnabled("codex") {
                CodexMonitoringStore.shared.refresh()
            }
            notifications.processDrainNotifications(statuses: providerStatuses)
        }
    }

    func joinRefreshBeforeAccountAuth() async {
        task?.cancel()
        await task?.value
        // A submitted token exchange finishes and saves even though its refresh was cancelled.
        await ClaudeTokenRefresh.waitForRunning()
    }

    static func invalidateClaudeQuota(directory: String?) {
        claudeAuthorization.invalidate(directory: directory)
    }

    @discardableResult
    func applyScopedStatus(_ result: ProviderStatus, connection: ProviderConnection, expectedEmail: String?,
                           presentation: ProviderConnection? = nil) -> ProviderStatus {
        let presented = presentation ?? connection
        let displayed: ProviderStatus
        let identityMismatch = (result.remainingPercent != nil || !result.limitWindows.isEmpty || result.resetCredits != nil) && presented.verifiedIdentity.map { expected in
            ConnectionIdentity(status: result).map { !expected.matches($0) } ?? true
        } == true
        if identityMismatch {
            displayed = presented.status(from: ProviderStatus(id: connection.providerID, name: result.name,
                state: .offline, detail: "Account identity unavailable or changed · reconnect", lastUpdated: result.lastUpdated,
                authentication: .unknown, quotaState: .unavailable))
        } else if let email = result.account?.email, let expectedEmail, !expectedEmail.isEmpty,
           email.caseInsensitiveCompare(expectedEmail) != .orderedSame {
            displayed = presented.status(from: ProviderStatus(id: connection.providerID, name: result.name,
                state: .offline, detail: "Account mismatch · check native sign-in", lastUpdated: result.lastUpdated,
                authentication: .unknown, quotaState: .unavailable))
        } else { displayed = presented.status(from: result) }
        subscriptions.removeAll { $0.id == presented.statusID }
        subscriptions.append(displayed)
        return displayed
    }

    func signOutGlobally(_ providerID: String, accounts suppliedAccounts: AccountStore? = nil,
                         logout: ProviderLogout = ProviderLogout()) async {
        guard signingOutProvider == nil,
              let provider = ProviderCatalog.definition(for: providerID) else { return }
        let accounts = suppliedAccounts ?? AccountStore.shared
        signingOutProvider = providerID
        signOutFailedProvider = nil
        accounts.launchError = nil
        defer { signingOutProvider = nil }
        task?.cancel()
        await task?.value
        task = nil
        await ClaudeTokenRefresh.waitForRunning()
        suppressAccountSignOut(AccountLoginScope(provider: providerID))
        if providerID == "claude" { Self.invalidateClaudeQuota(directory: nil) }
        let replacement: ProviderStatus
        do {
            try await Task.detached(priority: .userInitiated) { try logout.signOut(providerID) }.value
            replacement = LocalProviderAuth.signedOut.status(for: provider)
        } catch {
            if let authError = error as? CodexAuthenticationError {
                accounts.launchError = authError.localizedDescription
                switch authError {
                case .busy, .activeProcesses, .inventoryUnavailable, .unavailable:
                    return
                default: break
                }
            } else if case ProviderLogout.Failure.qwenAPIKey = error {
                accounts.launchError = error.localizedDescription
                return
            } else {
                accounts.launchError = "Sign-out could not complete. Some credentials may already be removed. \(error is ProviderLogout.Failure ? error.localizedDescription : "Check local credential access and retry.")"
            }
            signOutFailedProvider = providerID
            replacement = LocalProviderAuth.unknown.status(for: provider)
        }
        let results = ProviderCatalog.all.map { $0.id == providerID ? replacement : status(for: $0.id) }
        applyGlobalStatuses(results, accounts: accounts)
    }

    func applyGlobalStatuses(_ results: [ProviderStatus], accounts: AccountStore) {
        let scopedIDs = Set(ProviderLaunchStore.shared.profiles.compactMap { profile -> String? in
            guard !profile.native else { return nil }
            return accounts.accounts.first { $0.id == profile.accountID }?.connection(for: profile.providerID)?.statusID
        })
        let retainedScoped = subscriptions.filter { scopedIDs.contains($0.id) }
        let globalResults = results.filter { $0.id == $0.providerID }
        let glmResults = results.filter { $0.providerID == GLMCodingPlan.providerID && $0.id != $0.providerID }
        var owners: [String: String] = [:]
        for result in globalResults {
            owners[result.providerID] = accounts.globalAccount(for: result)
        }
        globalAccountIDs = owners
        subscriptions = accounts.accounts.flatMap { account in
            account.connections.compactMap { connection -> ProviderStatus? in
                if connection.providerID == GLMCodingPlan.providerID {
                    return glmResults.first { $0.id == connection.statusID }
                        ?? subscriptions.first { $0.id == connection.statusID }
                        ?? connection.status(from: GLMCodingPlan.setup)
                }
                guard let result = globalResults.first(where: { $0.providerID == connection.providerID }) else { return nil }
                if owners[connection.providerID] == account.id { return connection.status(from: result) }
                let ambiguous = owners[connection.providerID] == nil && result.account?.email.map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
                        account.email.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                } == true
                return connection.status(from: ProviderStatus(id: connection.providerID, name: result.name,
                    state: ambiguous ? .offline : .noKey,
                    detail: ambiguous ? "Global identity ambiguous" : "Not signed in globally", lastUpdated: result.lastUpdated,
                    providerID: connection.providerID, authentication: ambiguous ? .unknown : .signInRequired, quotaState: .unknown))
            }
        }
        for status in retainedScoped {
            subscriptions.removeAll { $0.id == status.id }
            subscriptions.append(status)
        }
        codex = results.first { $0.providerID == "codex" } ?? Self.initialStatus(for: ProviderCatalog.codex)
        kimi = results.first { $0.providerID == "kimi" } ?? Self.initialStatus(for: ProviderCatalog.kimi)
        claude = results.first { $0.providerID == "claude" } ?? Self.initialStatus(for: ProviderCatalog.claude)
        antigravity = results.first { $0.providerID == "antigravity" } ?? Self.initialStatus(for: ProviderCatalog.antigravity)
        qwen = results.first { $0.providerID == "qwen" } ?? Self.initialStatus(for: ProviderCatalog.qwen)
        grok = results.first { $0.providerID == "grok" } ?? Self.initialStatus(for: ProviderCatalog.grok)
    }

    // MARK: - Provider dispatch

    func checkCodex(connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        await codexQuota.check(connection: connection, manualRequestID: manualRequestID)
    }

    func checkKimi(connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        await kimiQuota.check(connection: connection, manualRequestID: manualRequestID, quotaInterval: quotaInterval)
    }

    private func checkConnection(_ connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        if let connectionCheck { return await connectionCheck(connection) }
        guard let provider = ProviderCatalog.definition(for: connection.providerID) else {
            return connection.status(from: LocalProviderAuth.unknown.status(for: ProviderCatalog.claude))
        }
        guard AppSettings.shared.isEnabled(provider.id) else { return connection.status(from: Self.disabledStatus(for: provider)) }
        guard ProviderCatalog.isInstalled(provider) else { return connection.status(from: Self.notInstalledStatus(for: provider)) }
        let result: ProviderStatus
        switch provider.id {
        case GLMCodingPlan.providerID:
            result = await GLMCodingPlan.check(connection, manualRequestID: manualRequestID)
        case "antigravity":
            if let directory = connection.configDirectory {
                result = await AntigravityQuota.check(directory: URL(fileURLWithPath: directory), manualRequestID: manualRequestID)
            } else {
                result = await AntigravityQuota.check(manualRequestID: manualRequestID)
            }
        case "claude":
            result = await Self.checkClaudeProfile(connection.claudeProfile, executableURL: ProviderCatalog.executableURL(for: provider),
                                                   manualRequestID: manualRequestID)
        case "codex":
            result = await checkCodex(connection: connection, manualRequestID: manualRequestID)
        case "kimi":
            result = await checkKimi(connection: connection, manualRequestID: manualRequestID)
        case "grok":
            result = await GrokResetCredits.check(connection, manualRequestID: manualRequestID)
        case "qwen":
            if let directory = connection.configDirectory {
                result = QwenAuthReader.read(directory: URL(fileURLWithPath: directory)).status(for: provider)
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".qwen")
                let data = ProviderFile.read(home.appendingPathComponent("settings.json"))
                let settings = data.flatMap { QwenAuthReader.decodeSettings($0, dotenv: ProviderFile.text(home.appendingPathComponent(".env")) ?? "") }
                let auth = settings ?? QwenAuthReader.read(urls: ProviderCatalog.credentialURLs(for: provider))
                if auth == .signedIn, let data, QwenTokenPlan.isTokenPlan(settings: data) {
                    result = await QwenTokenPlan.check(settings: data, manualRequestID: manualRequestID)
                } else {
                    result = auth.status(for: provider)
                }
            }
        default:
            result = LocalProviderAuth.unknown.status(for: provider)
        }
        return connection.status(from: result)
    }

    static func checkClaudeProfile(_ profile: ClaudeProfile, executableURL: URL?,
                                   quotaSession: URLSession? = nil, forceAuth: Bool = false,
                                   manualRequestID: UUID? = nil) async -> ProviderStatus {
        var (snapshot, resolution) = await claudeAuthorization.check(profile, executable: executableURL,
                                                                    force: forceAuth || manualRequestID != nil || quotaSession != nil)
        var renewal: ClaudeTokenRefresh.Outcome?
        if quotaSession == nil, snapshot.auth == .signedIn, resolution.reason == .credentialsExpired {
            renewal = await ClaudeTokenRefresh.refresh(profile, source: resolution.source)
            if renewal != .failed && renewal != .rejected {
                (snapshot, resolution) = await claudeAuthorization.check(profile, executable: executableURL, force: true)
            }
        }
        let status: ProviderStatus
        if snapshot.auth != .signedIn {
            status = snapshot.auth.status(for: ProviderCatalog.claude)
        } else if let credential = resolution.credential {
            if let quotaSession {
                status = await ClaudeQuota.fetch(credential: credential, session: quotaSession)
            } else {
                let key = ClaudeQuota.requestKey(profile: profile, identity: snapshot.account, credential: credential)
                status = await QuotaRequestPoller.claude.status(key: key, manualRequestID: manualRequestID) {
                    let version = await ClaudeQuota.installedVersion(executableURL)
                    return await ClaudeQuota.request(credential: credential, cliVersion: version)
                }
            }
        } else if renewal == .rejected {
            status = ClaudeQuota.unavailable("Limits access expired · sign in again", reason: .credentialsExpired)
        } else {
            status = ClaudeQuota.unavailable(resolution.detail, reason: resolution.reason)
        }
        if status.authentication == .signInRequired {
            claudeAuthorization.reject(profile, executable: executableURL, resolution: resolution)
        }
        let checked = snapshot.auth == .signedIn && status.authentication != .signInRequired
            ? status.withAuthentication(.signedIn) : status
        return profile.status(from: checked, account: snapshot.account)
    }

    // MARK: - Notification forwarding

    func refreshNotificationSettings() { notifications.refreshSettings() }
    func sendTestNotification() { notifications.sendTestNotification() }
    func resetNotificationThresholdState() { notifications.resetThresholdState() }
    func suppressAccountSignOut(_ scope: AccountLoginScope) { notifications.suppressAccountSignOut(scope) }
    func observeAccountLogin(_ status: ProviderStatus, scope: AccountLoginScope, accountID: String?, polledAt: Date) {
        notifications.observeAccountLogin(status, scope: scope, accountID: accountID, polledAt: polledAt)
    }
    func sendAgentNotification(_ alert: AgentAlert) { notifications.sendAgentNotification(alert) }
    func removeAgentNotifications(sessionIDs: [String]) { notifications.removeAgentNotifications(sessionIDs: sessionIDs) }

    nonisolated static func notificationAction(
        identifier: String, kind: String?, sessionID: String?
    ) -> FleetNotificationAction? {
        NotificationService.notificationAction(identifier: identifier, kind: kind, sessionID: sessionID)
    }
}

final class QuotaRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
