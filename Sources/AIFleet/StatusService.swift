import Foundation
import Combine
import CryptoKit
@preconcurrency import UserNotifications

@MainActor
final class StatusService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = StatusService()
    private static let kimiCodeClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
    private static let claudeAuthorization = ClaudeQuotaAuthorization()

    @Published var kimi: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.kimi)
    @Published var codex: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.codex)
    @Published var claude: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.claude)
    @Published var subscriptions: [ProviderStatus] = []
    @Published private(set) var globalAccountIDs: [String: String] = [:]
    @Published var gemini: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.gemini)
    @Published var antigravity: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.antigravity)
    @Published var qwen: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.qwen)
    @Published var grok: ProviderStatus = StatusService.initialStatus(for: ProviderCatalog.grok)
    @Published var lastError: String?
    @Published private(set) var isRefreshing = false
    /// Only a refresh the user asked for spins the menu's Refresh icon; the
    /// Automatic quota polls and the refresh on menu open stay quiet.
    @Published private(set) var isManualRefresh = false
    @Published private(set) var isMonitoring = false
    private var refreshID: UUID?
    private var pendingManualRequestID: UUID?
    @Published var notificationStatusText = "Checking"
    @Published var notificationsEnabled = false

    private var timer: Timer?
    private var task: Task<Void, Never>?
    private let session: URLSession
    private let codexQuotaPoller: QuotaRequestPoller
    private var codexCreditDetailsRetryAt: [String: Date] = [:]
    private let kimiQuotaPoller: QuotaRequestPoller
    private var kimiProfiles: [String: (endpoint: URL, tokenDigest: SHA256.Digest, identity: ProviderAccountIdentity)] = [:]
    private let connectionCheck: ((ProviderConnection) async -> ProviderStatus)?
    private let accountSignOutAlerts: AccountSignOutAlerts?
    @Published private(set) var signingOutProvider: String?
    @Published private(set) var signOutFailedProvider: String?
    private let iso8601 = ISO8601DateFormatter()
    private let iso8601Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private struct LimitCandidate {
        let id: String
        let label: String
        let remaining: Double
        let resetAt: Date?
        let usedCount: Int?
        let limitCount: Int?
        let unit: String?

        var providerWindow: ProviderLimitWindow {
            ProviderLimitWindow(
                id: id,
                label: label,
                remainingPercent: remaining,
                resetAt: resetAt,
                usedCount: usedCount,
                limitCount: limitCount,
                unit: unit
            )
        }
    }

    private override init() {
        session = URLSession(configuration: .ephemeral)
        connectionCheck = nil
        codexQuotaPoller = QuotaRequestPoller(provider: ProviderCatalog.codex, reuseInterval: QuotaRequestPoller.codexReuseInterval)
        kimiQuotaPoller = QuotaRequestPoller(provider: ProviderCatalog.kimi, reuseInterval: 0)
        accountSignOutAlerts = AccountSignOutAlerts(defaults: .standard, home: FileManager.default.homeDirectoryForCurrentUser)
        super.init()
    }

    init(session: URLSession, connectionCheck: ((ProviderConnection) async -> ProviderStatus)? = nil) {
        self.session = session
        self.connectionCheck = connectionCheck
        codexQuotaPoller = QuotaRequestPoller(defaults: nil, provider: ProviderCatalog.codex,
                                             reuseInterval: QuotaRequestPoller.codexReuseInterval)
        kimiQuotaPoller = QuotaRequestPoller(defaults: nil, provider: ProviderCatalog.kimi, reuseInterval: 0)
        accountSignOutAlerts = nil
        super.init()
    }

    private static func initialStatus(for provider: ProviderDefinition) -> ProviderStatus {
        if ProviderCatalog.isInstalled(provider) {
            return ProviderStatus(
                id: provider.id,
                name: provider.name,
                state: .offline,
                detail: "Checking",
                lastUpdated: nil
            )
        }
        return notInstalledStatus(for: provider)
    }

    private static func notInstalledStatus(for provider: ProviderDefinition) -> ProviderStatus {
        ProviderStatus(
            id: provider.id,
            name: provider.name,
            state: .notInstalled,
            detail: "Not installed",
            lastUpdated: nil
        )
    }

    private static func disabledStatus(for provider: ProviderDefinition) -> ProviderStatus {
        ProviderStatus(
            id: provider.id,
            name: provider.name,
            state: .ok,
            detail: "Disabled",
            lastUpdated: nil,
            authentication: .unknown
        )
    }

    private static func unavailableStatus(for provider: ProviderDefinition) -> ProviderStatus {
        ProviderStatus(
            id: provider.id,
            name: provider.name,
            state: .noKey,
            detail: "Sign in required",
            lastUpdated: Date()
        )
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
        case ProviderCatalog.codex.id:
            return codex
        case ProviderCatalog.kimi.id:
            return kimi
        case ProviderCatalog.claude.id:
            return claude
        case ProviderCatalog.gemini.id:
            return gemini
        case ProviderCatalog.antigravity.id:
            return antigravity
        case ProviderCatalog.qwen.id:
            return qwen
        case ProviderCatalog.grok.id:
            return grok
        case ProviderCatalog.glm.id:
            return GLMCodingPlan.setup
        default:
            return ProviderStatus(
                id: providerID,
                name: providerID,
                state: .notInstalled,
                detail: "Not installed",
                lastUpdated: nil
            )
        }
    }

    private var notificationsAvailable: Bool {
        // UNUserNotificationCenter crashes when the binary runs outside an .app bundle.
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func start(pollEvery interval: TimeInterval) {
        guard !isMonitoring else { return }
        isMonitoring = true
        if notificationsAvailable {
            configureNotifications()
        }
        refresh()
        scheduleQuotaChecks(every: interval)
    }

    func scheduleQuotaChecks(every interval: TimeInterval) {
        guard isMonitoring else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard self?.timer === timer else { return }
                self?.refresh()
            }
        }
        timer?.tolerance = 5
    }

    func refreshNotificationSettings() {
        guard notificationsAvailable else {
            notificationStatusText = "Unavailable"
            notificationsEnabled = false
            return
        }

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.applyNotificationSettings(settings)
            }
        }
    }

    func sendTestNotification() {
        sendNotification(
            identifier: "aifleet-test-\(UUID().uuidString)",
            text: FleetNotificationText(title: "🔔 AI Fleet · test", body: "Notifications are working."),
            kind: .test
        )
    }

    func resetNotificationThresholdState() {
        let defaults = UserDefaults.standard
        for key in notificationStateKeysToReset(defaults.dictionaryRepresentation().keys) {
            defaults.removeObject(forKey: key)
        }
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
        guard SwitchCoordinator.shared.active.isEmpty else { return }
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
            await withTaskGroup(of: ProviderStatus.self) { group in
                for connection in connections {
                    group.addTask { await self.checkConnection(connection, manualRequestID: manualRequestID) }
                }
                for await result in group { results.append(result) }
            }
            guard !Task.isCancelled else { return }
            let accounts = AccountStore.shared
            applyGlobalStatuses(results, accounts: accounts)
            // Raw observations retain the native credential source. Saved rows can contain
            // synthetic "not signed in globally" placeholders for other accounts.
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
            processDrainNotifications()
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
        // A cached reading shown during a brief 429 must pass the same identity check as a fresh one.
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
        guard !SwitchCoordinator.shared.active.contains(providerID), signingOutProvider == nil,
              let provider = ProviderCatalog.definition(for: providerID) else { return }
        let accounts = suppliedAccounts ?? AccountStore.shared
        guard !accounts.codexSigningIn else { return }
        signingOutProvider = providerID
        signOutFailedProvider = nil
        accounts.launchError = nil
        defer { signingOutProvider = nil }
        // Join all earlier refreshes before deleting credentials: token renewal must not restore them.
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
                // A preflight refusal must preserve confirmed identity/quota and retry controls.
                switch authError {
                case .busy, .activeProcesses, .inventoryUnavailable, .unavailable:
                    return
                default: break
                }
            } else if case ProviderLogout.Failure.qwenAPIKey = error {
                // Refused before touching anything: the login and its limits stay as they are.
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
        gemini = results.first { $0.providerID == "gemini" } ?? Self.initialStatus(for: ProviderCatalog.gemini)
        antigravity = results.first { $0.providerID == "antigravity" } ?? Self.initialStatus(for: ProviderCatalog.antigravity)
        qwen = results.first { $0.providerID == "qwen" } ?? Self.initialStatus(for: ProviderCatalog.qwen)
        grok = results.first { $0.providerID == "grok" } ?? Self.initialStatus(for: ProviderCatalog.grok)
    }

    private func checkConnection(_ connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        if let connectionCheck { return await connectionCheck(connection) }
        guard let provider = ProviderCatalog.definition(for: connection.providerID) else {
            return connection.status(from: LocalProviderAuth.unknown.status(for: ProviderCatalog.claude))
        }
        guard ProviderCatalog.isInstalled(provider) else { return connection.status(from: Self.notInstalledStatus(for: provider)) }
        guard AppSettings.shared.isEnabled(provider.id) else { return connection.status(from: Self.disabledStatus(for: provider)) }
        let result: ProviderStatus
        switch provider.id {
        case GLMCodingPlan.providerID: result = await GLMCodingPlan.check(connection, manualRequestID: manualRequestID)
        case "gemini":
            result = await GeminiQuota.check(home: connection.configDirectory.map {
                URL(fileURLWithPath: $0).deletingLastPathComponent()
            } ?? FileManager.default.homeDirectoryForCurrentUser, manualRequestID: manualRequestID)
        case "antigravity":
            if let directory = connection.configDirectory {
                result = await AntigravityQuota.check(directory: URL(fileURLWithPath: directory), manualRequestID: manualRequestID)
            } else {
                result = await AntigravityQuota.check(manualRequestID: manualRequestID)
            }
        case "claude":
            result = await Self.checkClaudeProfile(connection.claudeProfile, executableURL: ProviderCatalog.executableURL(for: provider),
                                                   manualRequestID: manualRequestID)
        case "codex": result = await checkCodex(connection: connection, manualRequestID: manualRequestID)
        case "kimi": result = await checkKimi(connection: connection, manualRequestID: manualRequestID)
        case "grok": result = await GrokResetCredits.check(connection, manualRequestID: manualRequestID)
        case "qwen":
            if let directory = connection.configDirectory {
                result = QwenAuthReader.read(directory: URL(fileURLWithPath: directory)).status(for: provider)
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".qwen")
                let data = try? Data(contentsOf: home.appendingPathComponent("settings.json"))
                let settings = data.flatMap { QwenAuthReader.decodeSettings($0, dotenv: (try? String(contentsOf: home.appendingPathComponent(".env"),
                                                                                                   encoding: .utf8)) ?? "") }
                let auth = settings ?? QwenAuthReader.read(urls: ProviderCatalog.credentialURLs(for: provider))
                // A Token Plan key's monthly quota is read through the Bailian CLI; other logins stay unsupported.
                if auth == .signedIn, let data, QwenTokenPlan.isTokenPlan(settings: data) {
                    result = await QwenTokenPlan.check(settings: data, manualRequestID: manualRequestID)
                } else {
                    result = auth.status(for: provider)
                }
            }
        default: result = LocalProviderAuth.unknown.status(for: provider)
        }
        return connection.status(from: result)
    }

    static func checkClaudeProfile(_ profile: ClaudeProfile, executableURL: URL?,
                                   quotaSession: URLSession? = nil, forceAuth: Bool = false,
                                   manualRequestID: UUID? = nil) async -> ProviderStatus {
        var (snapshot, resolution) = await claudeAuthorization.check(profile, executable: executableURL,
                                                                    force: forceAuth || manualRequestID != nil || quotaSession != nil)
        // An account no session uses keeps an expired access token; renew it as Claude Code would.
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
            // The native login still exists, but only a new sign-in restores its limits.
            status = ClaudeQuota.unavailable("Limits access expired · sign in again", reason: .credentialsExpired)
        } else {
            status = ClaudeQuota.unavailable(resolution.detail, reason: resolution.reason)
        }
        if status.authentication == .signInRequired {
            claudeAuthorization.reject(profile, executable: executableURL, resolution: resolution)
        }
        // A failed usage endpoint does not undo a successful native auth check.
        // Only an explicit credential rejection invalidates the confirmed login.
        let checked = snapshot.auth == .signedIn && status.authentication != .signInRequired
            ? status.withAuthentication(.signedIn) : status
        return profile.status(from: checked, account: snapshot.account)
    }

    // MARK: - Drain notifications

    private func configureNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.delegate = self
        // No buttons: a click on the banner is the only action. Clears the category 1.5 registered.
        notificationCenter.setNotificationCategories([])
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            Task { @MainActor in
                if error != nil {
                    self?.lastError = "Notification permission failed"
                }
                self?.refreshNotificationSettings()
            }
        }
    }

    private func applyNotificationSettings(_ settings: UNNotificationSettings) {
        switch settings.authorizationStatus {
        case .authorized:
            notificationsEnabled = true
            notificationStatusText = "Allowed"
        case .provisional:
            notificationsEnabled = true
            notificationStatusText = "Allowed quietly"
        case .denied:
            notificationsEnabled = false
            notificationStatusText = "Denied in macOS"
        case .notDetermined:
            notificationsEnabled = false
            notificationStatusText = "Not asked"
        @unknown default:
            notificationsEnabled = false
            notificationStatusText = "Unknown"
        }
    }

    private func processDrainNotifications() {
        let settings = AppSettings.shared
        let thresholds = settings.notificationThresholds
        let defaults = UserDefaults.standard

        for provider in providerStatuses where settings.isEnabled(provider.providerID) {
            guard provider.hasCurrentQuotaMeasurement else {
                continue
            }

            for window in provider.limitWindows {
                let remaining = max(0, min(100, window.remainingPercent))
                let keySuffix = "\(provider.notificationScope).\(window.id)"
                let lastRemainingKey = "notify.remainingLast.\(keySuffix)"
                let notifiedThresholdsKey = "notify.remainingNotifiedThresholds.\(keySuffix)"
                let previousRemaining = (defaults.object(forKey: lastRemainingKey) as? NSNumber)?.doubleValue ?? 101
                var notifiedThresholds = Set(defaults.array(forKey: notifiedThresholdsKey) as? [Int] ?? [])

                if remaining > previousRemaining {
                    // Re-arm thresholds that this quota-window reset moved back above.
                    notifiedThresholds = Set(thresholds.filter { remaining <= Double($0).nextUp })
                    defaults.set(Array(notifiedThresholds).sorted(by: >), forKey: notifiedThresholdsKey)
                }

                let crossedThresholds = thresholds.filter { threshold in
                    remaining <= Double(threshold).nextUp && !notifiedThresholds.contains(threshold)
                }

                if let threshold = crossedThresholds.min() {
                    let acceptedThresholds = Array(notifiedThresholds.union(crossedThresholds)).sorted(by: >)
                    sendLimitNotification(
                        providerName: notificationName(for: provider),
                        windowLabel: window.label,
                        threshold: threshold,
                        resetAt: window.resetAt,
                        notifiedThresholdsKey: notifiedThresholdsKey,
                        acceptedThresholds: acceptedThresholds
                    )
                }

                defaults.set(remaining, forKey: lastRemainingKey)
            }
        }
    }

    private func notificationName(for status: ProviderStatus) -> String {
        guard let account = AccountStore.shared.accounts.first(where: { $0.connections.contains { $0.statusID == status.id } }) else { return status.name }
        return "\(status.name) \(account.badge)"
    }

    func suppressAccountSignOut(_ scope: AccountLoginScope) {
        accountSignOutAlerts?.suppress(scope)
    }

    func observeAccountLogin(_ status: ProviderStatus, scope: AccountLoginScope, accountID: String?, polledAt: Date) {
        guard let accountSignOutAlerts, AppSettings.shared.isEnabled(scope.provider) else { return }
        if scope.directory != nil, let accountID, let identity = ConnectionIdentity(status: status),
           let expected = AccountStore.shared.accounts.first(where: { $0.id == accountID }),
           (!expected.email.isEmpty && ConnectionIdentity.normalize(expected.email) != identity.email ||
             expected.connection(for: scope.provider)?.verifiedIdentity.map { !$0.matches(identity) } == true) {
            accountSignOutAlerts.suppress(scope)
            return
        }
        guard let loss = accountSignOutAlerts.observe(status, scope: scope, accountID: accountID, polledAt: polledAt) else { return }
        let account = loss.accountID.flatMap { id in AccountStore.shared.accounts.first { $0.id == id } }
        if loss.accountID != nil && account?.connection(for: scope.provider) == nil { return }
        if scope.directory == nil, let account {
            // A saved profile has its own observation. The legacy Codex mirror uses the native home.
            if scope.provider == "codex" {
                let codex = CodexMonitoringStore.shared
                if codex.activeAccountID != account.id && codex.profile(for: account) != nil { return }
            } else if ProviderLaunchStore.shared.profile(scope.provider, accountID: account.id)?.native == false {
                return
            }
        }
        let name = ProviderCatalog.definition(for: scope.provider)?.name ?? status.name
        let title = account.map { $0.badge.isEmpty ? name : "\(name) (\($0.badge))" } ?? name
        sendNotification(
            identifier: "aifleet-signout-\(UUID().uuidString)",
            text: FleetNotificationText(title: "\(title) signed out", body: "Open AI Fleet Accounts to sign in again."),
            kind: .accountSignOut,
            soundEvent: .accountSignOut
        )
    }

    private func sendLimitNotification(
        providerName: String,
        windowLabel: String,
        threshold: Int,
        resetAt: Date?,
        notifiedThresholdsKey: String,
        acceptedThresholds: [Int]
    ) {
        sendNotification(
            identifier: "aifleet-drain-\(UUID().uuidString)",
            text: limitNotification(
                providerName: providerName,
                threshold: threshold,
                windowLabel: windowLabel,
                resetAt: resetAt
            ),
            kind: .quota,
            soundEvent: .quota
        ) {
            UserDefaults.standard.set(acceptedThresholds, forKey: notifiedThresholdsKey)
        }
    }

    func sendAgentNotification(_ alert: AgentAlert) {
        // One live banner per session: a newer event replaces the older one. Banners stack by project.
        sendNotification(
            identifier: Self.agentIdentifier(alert.session.id),
            text: alert.text(showText: AppSettings.shared.agentNotificationsShowText),
            kind: .agent,
            soundEvent: NotificationSoundEvent(reason: alert.reason),
            thread: alert.session.project,
            userInfo: [Self.agentSessionKey: alert.session.id]
        )
    }

    /// Withdraws alerts the user has dealt with from the screen and Notification Center.
    func removeAgentNotifications(sessionIDs: [String]) {
        guard notificationsAvailable, !sessionIDs.isEmpty else { return }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: sessionIDs.map(Self.agentIdentifier))
    }

    private static func agentIdentifier(_ sessionID: String) -> String { "aifleet-agent-\(sessionID)" }

    enum NotificationKind: String { case agent, quota, accountSignOut, test }
    private nonisolated static let agentSessionKey = "agentSessionID"
    private nonisolated static let kindKey = "kind"
    var onNotificationAction: ((FleetNotificationAction) -> Void)?

    private func sendNotification(
        identifier: String, text: FleetNotificationText, kind: NotificationKind,
        soundEvent: NotificationSoundEvent? = nil, thread: String? = nil, userInfo: [String: String] = [:],
        onAccepted: (() -> Void)? = nil
    ) {
        let isAgentAlert = kind == .agent
        guard notificationsAvailable else {
            if !isAgentAlert { lastError = "Notifications unavailable" }
            return
        }

        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self, !isAgentAlert || AppSettings.shared.agentNotificationsEnabled else { return }
                self.applyNotificationSettings(settings)
                guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                    if !isAgentAlert { self.lastError = "Notifications disabled in macOS" }
                    return
                }

                let content = UNMutableNotificationContent()
                content.title = text.title
                content.subtitle = text.subtitle
                content.body = text.body
                if let soundEvent {
                    let choice = NotificationSounds.choice(for: soundEvent,
                        selectedID: AppSettings.shared.notificationSoundIDs[soundEvent.rawValue], in: NotificationSounds.choices())
                    content.sound = NotificationSounds.notificationSound(for: choice)
                } else {
                    content.sound = .default
                }
                if let thread { content.threadIdentifier = thread }
                content.userInfo = userInfo.merging([Self.kindKey: kind.rawValue]) { current, _ in current }
                let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                do {
                    try await notificationCenter.add(request)
                    if !isAgentAlert { self.lastError = nil }
                    onAccepted?()
                } catch {
                    if !isAgentAlert { self.lastError = "Notification failed" }
                }
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        guard let action = Self.notificationAction(
            identifier: response.actionIdentifier, kind: info[Self.kindKey] as? String,
            sessionID: info[Self.agentSessionKey] as? String
        ) else {
            completionHandler()
            return
        }
        Task { @MainActor in
            self.onNotificationAction?(action)
            completionHandler()
        }
    }

    /// Opens the corresponding session, provider list, account settings, or menu on a click.
    nonisolated static func notificationAction(
        identifier: String, kind: String?, sessionID: String?
    ) -> FleetNotificationAction? {
        guard identifier == UNNotificationDefaultActionIdentifier else { return nil }
        if let sessionID, !sessionID.isEmpty { return .openSession(sessionID) }
        switch kind.flatMap(NotificationKind.init(rawValue:)) {
        case .quota: return .providers
        case .accountSignOut: return .accounts
        case .test: return .menu
        case .agent, nil: return nil
        }
    }

    // MARK: - Kimi

    func checkKimi(connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        // 1. Prefer Kimi Code subscription credentials.
        if let auth = readKimiCodeAuth(connection: connection),
           let credential = [auth.refreshToken, auth.accessToken].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            let source = kimiEnvironment(connection).usagesURL.absoluteString + "\u{0}" + credential
            let key = SHA256.hash(data: Data(source.utf8)).description
            let result = await kimiQuotaPoller.status(key: key, manualRequestID: manualRequestID) {
                await self.checkKimiCode(auth: auth, connection: connection)
            }
            if result.state != .noKey {
                return result
            }
        }

        // 2. Fall back to Open Platform API key balance.
        guard connection.configDirectory == nil, let key = AppConfig.load().resolvedKimiKey, !key.isEmpty else {
            return Self.unavailableStatus(for: ProviderCatalog.kimi)
        }
        let digest = SHA256.hash(data: Data(("balance\u{0}" + key).utf8)).description
        return await kimiQuotaPoller.status(key: digest, manualRequestID: manualRequestID) {
            await self.fetchKimiBalance(key: key)
        }
    }

    private func fetchKimiBalance(key: String) async -> QuotaFetchResult {
        let url = URL(string: "https://api.moonshot.ai/v1/users/me/balance")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return kimiQuotaFailure(response)
            }
            let decoded = try JSONDecoder().decode(KimiBalanceResponse.self, from: data)
            guard let balance = decoded.data?.availableBalance else {
                return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline,
                    detail: "Bad response", lastUpdated: Date(), quotaFailure: .invalidResponse))
            }
            let state: ProviderStatus.State = balance > 0 ? .ok : .limited
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: state,
                detail: String(format: "$%.2f", balance), lastUpdated: Date(), quotaState: balance <= 0 ? .exhausted : nil))
        } catch {
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Offline",
                lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func checkKimiCode(auth: KimiCodeAuth, connection: ProviderConnection) async -> QuotaFetchResult {
        var activeAuth = auth
        if auth.needsRefresh {
            switch await refreshKimiCodeAuth(auth: auth, connection: connection) {
            case .refreshed(let refreshed):
                activeAuth = refreshed
            case .unauthorized:
                return .init(status: Self.unavailableStatus(for: ProviderCatalog.kimi))
            case .failed(let reason, let retryAt):
                return kimiRefreshFailure(reason, retryAt: retryAt)
            }
        }

        guard let token = activeAuth.accessToken, !token.isEmpty else {
            return .init(status: Self.unavailableStatus(for: ProviderCatalog.kimi))
        }

        let result = await fetchKimiCodeStatus(accessToken: token, connection: connection)
        if result.status.state != .noKey {
            return result
        }

        switch await refreshKimiCodeAuth(auth: activeAuth, connection: connection) {
        case .refreshed(let refreshed):
            guard let token = refreshed.accessToken else { return result }
            return await fetchKimiCodeStatus(accessToken: token, connection: connection)
        case .unauthorized:
            return .init(status: Self.unavailableStatus(for: ProviderCatalog.kimi))
        case .failed(let reason, let retryAt):
            return kimiRefreshFailure(reason, retryAt: retryAt)
        }
    }

    private func kimiRefreshFailure(_ reason: ProviderStatus.QuotaFailure, retryAt: Date?) -> QuotaFetchResult {
        .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Refresh failed",
                                     lastUpdated: Date(), quotaFailure: reason),
              rateLimited: reason == .rateLimited, retryAt: retryAt)
    }

    private func kimiQuotaFailure(_ response: URLResponse) -> QuotaFetchResult {
        let http = response as? HTTPURLResponse
        let limited = http?.statusCode == 429
        let reason: ProviderStatus.QuotaFailure = limited ? .rateLimited : (http?.statusCode == 403 ? .accessDenied : .unavailable)
        return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Unavailable",
                                            lastUpdated: Date(), quotaFailure: reason),
                     rateLimited: limited, retryAt: limited ? QuotaFetchResult.retryDate(http?.value(forHTTPHeaderField: "Retry-After"), now: Date()) : nil)
    }

    private func kimiEnvironment(_ connection: ProviderConnection) -> KimiCodeEnvironment {
        KimiCodeEnvironment(root: connection.credentialURL()!.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func fetchKimiCodeStatus(accessToken token: String, connection: ProviderConnection) async -> QuotaFetchResult {
        let url = kimiEnvironment(connection).usagesURL
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                    return .init(status: Self.unavailableStatus(for: ProviderCatalog.kimi))
                }
                return kimiQuotaFailure(response)
            }
            let decoded = try decoder.decode(KimiCodeUsageResponse.self, from: data)

            var candidates: [LimitCandidate] = []
            if let usage = decoded.usage,
               let candidate = kimiLimitCandidate(from: usage, id: "weekly", label: "7d") {
                candidates.append(candidate)
            }
            for (index, limit) in (decoded.limits ?? []).enumerated() {
                guard let detail = limit.detail else { continue }
                let label = kimiWindowLabel(for: limit.window) ?? "window"
                if let candidate = kimiLimitCandidate(
                    from: detail,
                    id: "rolling-\(index)-\(label)",
                    label: label
                ) {
                    candidates.append(candidate)
                }
            }
            if let usages = decoded.usages {
                if !candidates.contains(where: { durationSeconds(for: $0.label) == 5 * 3600 }),
                   let short = kimiPlanCandidate(usages.limit5h, id: "rolling-0-5h", label: "5h") {
                    candidates.append(short)
                }
                if !candidates.contains(where: { durationSeconds(for: $0.label) == QuotaPace.weekSeconds }),
                   let week = kimiPlanCandidate(usages.limit7d, id: "weekly", label: "7d") {
                    candidates.append(week)
                }
                if let month = kimiPlanCandidate(usages.tightestMonth, id: "monthly", label: "1m") {
                    candidates.append(month)
                }
            }
            guard let selected = candidates.min(by: { $0.remaining < $1.remaining }) else {
                return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .ok,
                    detail: "No usage data", lastUpdated: Date()))
            }

            let state: ProviderStatus.State = selected.remaining <= 10 ? .limited : .ok
            let measuredAt = Date()
            let windows = candidates.map(\.providerWindow)
            let identity = windows.contains { $0.isQuotaCycle }
                ? await kimiIdentity(accessToken: token, usagesURL: url, connectionID: connection.id) : nil
            return .init(status: ProviderStatus(
                id: "kimi",
                name: "Kimi",
                state: state,
                detail: "\(quotaPercent(selected.remaining)) left",
                lastUpdated: measuredAt,
                remainingPercent: selected.remaining,
                windowLabel: selected.label,
                resetAt: selected.resetAt,
                limitWindows: windows,
                account: identity
            ))
        } catch {
            return .init(status: ProviderStatus(id: "kimi", name: "Kimi", state: .offline, detail: "Offline",
                lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func kimiPlanCandidate(_ window: KimiCodeUsageResponse.PlanWindow?, id: String, label: String) -> LimitCandidate? {
        guard let window, let used = window.usedRatio, used.isFinite else { return nil }
        let remaining = remainingPercent(usedPercent: min(1, max(0, used)) * 100)
        return LimitCandidate(id: id, label: label, remaining: remaining, resetAt: parseISO8601(window.resetTime),
                              usedCount: nil, limitCount: nil, unit: nil)
    }

    private func kimiIdentity(accessToken: String, usagesURL: URL, connectionID: String) async -> ProviderAccountIdentity? {
        let url = usagesURL.deletingLastPathComponent().appendingPathComponent("me")
        let digest = SHA256.hash(data: Data(accessToken.utf8))
        if let cached = kimiProfiles[connectionID], cached.endpoint == url, cached.tokenDigest == digest {
            return cached.identity
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        struct Profile: Decodable {
            let userId: String
            let email: String?
        }
        guard let (data, response) = try? await session.data(for: request, delegate: QuotaRedirectGuard()),
              let http = response as? HTTPURLResponse, http.url == url, (200..<300).contains(http.statusCode),
              let profile = try? decoder.decode(Profile.self, from: data), !profile.userId.isEmpty,
              let host = url.host else { return nil }
        let identity = ProviderAccountIdentity(email: profile.email, organizationID: nil,
            organizationName: nil, subscriptionType: nil, providerUserID: "\(host)\u{0}\(profile.userId)")
        kimiProfiles[connectionID] = (url, digest, identity)
        return identity
    }

    private enum KimiRefreshResult {
        case refreshed(KimiCodeAuth)
        case unauthorized
        case failed(ProviderStatus.QuotaFailure, retryAt: Date? = nil)
    }

    private func refreshKimiCodeAuth(auth: KimiCodeAuth, connection: ProviderConnection) async -> KimiRefreshResult {
        guard let refreshToken = auth.refreshToken, !refreshToken.isEmpty else {
            return .unauthorized
        }

        let url = kimiEnvironment(connection).tokenURL
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in kimiDeviceHeaders(connection: connection) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.timeoutInterval = 15

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: Self.kimiCodeClientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken)
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed(.invalidResponse) }
            // OAuth rejects expired/revoked grants with 400, not only 401/403.
            // Inspect the structured code without exposing server text or tokens.
            let oauthError = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if http.statusCode == 401 || http.statusCode == 403 ||
                (http.statusCode == 400 && oauthError?["error"] as? String == "invalid_grant") {
                return .unauthorized
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 429 {
                    return .failed(.rateLimited, retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
                }
                return .failed(.unavailable)
            }

            let refresh = try decoder.decode(KimiOAuthRefreshResponse.self, from: data)
            let nextAuth = KimiCodeAuth(
                accessToken: refresh.accessToken,
                refreshToken: refresh.refreshToken ?? refreshToken,
                expiresAt: Date().timeIntervalSince1970 + TimeInterval(refresh.expiresIn),
                expiresIn: refresh.expiresIn,
                scope: refresh.scope ?? auth.scope,
                tokenType: refresh.tokenType ?? auth.tokenType
            )
            saveKimiCodeAuth(nextAuth, connection: connection)
            return .refreshed(nextAuth)
        } catch {
            return .failed(error is DecodingError ? .invalidResponse : .network)
        }
    }

    // MARK: - Codex

    func checkCodex(connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        guard let credentials = readCodexCredentials(connection: connection) else {
            return Self.unavailableStatus(for: ProviderCatalog.codex)
        }
        // The same authorization can be measured by both the native and saved profile schedules.
        let source = (credentials.accountID ?? "") + "\u{0}" + credentials.accessToken
        let key = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        let status = await codexQuotaPoller.status(key: key, manualRequestID: manualRequestID) {
            await self.fetchCodexStatus(credentials: credentials, key: key)
        }
        return status.withAccount(credentials.identity)
    }

    private func fetchCodexStatus(credentials: (accessToken: String, accountID: String?, identity: ProviderAccountIdentity?), key: String) async -> QuotaFetchResult {
        let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountId = credentials.accountID {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request, delegate: QuotaRedirectGuard())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                    return QuotaFetchResult(status: Self.unavailableStatus(for: ProviderCatalog.codex))
                }
                if let http = response as? HTTPURLResponse, http.statusCode == 429 {
                    let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "Quota update paused",
                                                lastUpdated: nil, quotaFailure: .rateLimited)
                    return QuotaFetchResult(status: status, rateLimited: true,
                        retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
                }
                return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .offline,
                                         detail: "Unavailable", lastUpdated: Date()))
            }
            let decoded = try decoder.decode(CodexUsageResponse.self, from: data)
            let credits = await codexResetCredits(for: request, key: key, summary: decoded.rateLimitResetCredits)
            let candidates = [
                ("primary", decoded.rateLimit?.primaryWindow),
                ("secondary", decoded.rateLimit?.secondaryWindow)
            ]
                .compactMap { id, window in
                    window.flatMap { codexLimitCandidate(from: $0, id: id) }
                }
            guard let selected = candidates.min(by: { $0.remaining < $1.remaining }) else {
                return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .ok,
                                         detail: "No limit data", lastUpdated: Date(), resetCredits: credits))
            }

            let state: ProviderStatus.State = selected.remaining <= 10 ? .limited : .ok
            return QuotaFetchResult(status: ProviderStatus(
                id: "codex",
                name: "Codex",
                state: state,
                detail: "\(quotaPercent(selected.remaining)) left",
                lastUpdated: Date(),
                remainingPercent: selected.remaining,
                windowLabel: selected.label,
                resetAt: selected.resetAt,
                limitWindows: candidates.map(\.providerWindow),
                resetCredits: credits
            ))
        } catch {
            return QuotaFetchResult(status: ProviderStatus(id: "codex", name: "Codex", state: .offline,
                detail: "Offline", lastUpdated: Date(), quotaFailure: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private func codexResetCredits(for usageRequest: URLRequest, key: String,
                                   summary: CodexResetCreditReport?) async -> ResetCredits? {
        let fallback = summary?.balance(at: Date(), parseDate: parseISO8601)
        if fallback?.availableCount == 0 { return fallback }
        if let retryAt = codexCreditDetailsRetryAt[key], retryAt > Date() { return fallback }
        codexCreditDetailsRetryAt.removeValue(forKey: key)

        var request = usageRequest
        request.url = usageRequest.url?.deletingLastPathComponent().appendingPathComponent("rate-limit-reset-credits")
        request.timeoutInterval = 5
        guard let (data, response) = try? await session.data(for: request, delegate: QuotaRedirectGuard()),
              let http = response as? HTTPURLResponse else { return fallback }
        if http.statusCode == 429 {
            let now = Date()
            let retry = QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: now)
            codexCreditDetailsRetryAt = codexCreditDetailsRetryAt.filter { $0.value > now }
            codexCreditDetailsRetryAt[key] = max(now.addingTimeInterval(QuotaRequestPoller.initialBackoff), retry ?? now)
            return fallback
        }
        guard (200..<300).contains(http.statusCode),
              let details = try? decoder.decode(CodexResetCreditReport.self, from: data) else { return fallback }
        return details.balance(at: Date(), parseDate: parseISO8601) ?? fallback
    }

    // MARK: - Auth readers

    private func readCodexCredentials(connection: ProviderConnection) -> (accessToken: String, accountID: String?, identity: ProviderAccountIdentity?)? {
        guard let url = connection.credentialURL() else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let auth = object as? [String: Any] else {
            return nil
        }

        let nestedTokens = auth["tokens"] as? [String: Any]
        let token = auth["access_token"] as? String ?? nestedTokens?["access_token"] as? String
        let accountID = auth["account_id"] as? String ?? nestedTokens?["account_id"] as? String

        guard let accessToken = token?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
              !accessToken.isEmpty else {
            return nil
        }
        return (accessToken, accountID, CodexProfileIdentity.read(auth: auth, accountID: accountID))
    }

    private func readKimiCodeAuth(connection: ProviderConnection) -> KimiCodeAuth? {
        let url = connection.credentialURL()!
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(KimiCodeAuth.self, from: data)
    }

    private func saveKimiCodeAuth(_ auth: KimiCodeAuth, connection: ProviderConnection) {
        do {
            let url = connection.credentialURL()!
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(auth)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // The next refresh will retry; do not surface credential write details in UI.
        }
    }

    private func kimiDeviceHeaders(connection: ProviderConnection) -> [String: String] {
        let home = connection.credentialURL()!.deletingLastPathComponent().deletingLastPathComponent()
        let deviceIDURL = home.appendingPathComponent("device_id")
        let rawDeviceID = (try? String(contentsOf: deviceIDURL))?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let deviceID = rawDeviceID?.isEmpty == false ? rawDeviceID! : UUID().uuidString

        return [
            "User-Agent": "AI-Fleet/1.0",
            "X-Msh-Platform": "kimi_code_cli",
            "X-Msh-Version": "1.0",
            "X-Msh-Device-Name": Host.current().localizedName ?? "Mac",
            "X-Msh-Device-Model": "Mac",
            "X-Msh-Os-Version": ProcessInfo.processInfo.operatingSystemVersionString,
            "X-Msh-Device-Id": deviceID
        ]
    }

    private func remainingPercent(usedPercent: Double) -> Double {
        max(0, min(100, 100 - usedPercent))
    }

    private func kimiLimitCandidate(
        from window: KimiCodeUsageResponse.UsageWindow,
        id: String,
        label: String
    ) -> LimitCandidate? {
        let remaining: Double
        let usedCount: Int?
        let limitCount: Int?
        if let limit = window.limit, let used = window.used, limit > 0 {
            remaining = remainingPercent(usedPercent: Double(used) / Double(limit) * 100)
            usedCount = used
            limitCount = limit
        } else if let limit = window.limit, let remainingCount = window.remaining, limit > 0 {
            remaining = max(0, min(100, Double(remainingCount) / Double(limit) * 100))
            usedCount = max(0, limit - remainingCount)
            limitCount = limit
        } else if let remainingCount = window.remaining {
            remaining = Double(max(0, min(100, remainingCount)))
            usedCount = nil
            limitCount = nil
        } else {
            return nil
        }

        return LimitCandidate(
            id: id,
            label: label,
            remaining: remaining,
            resetAt: parseISO8601(window.resetTime),
            usedCount: usedCount,
            limitCount: limitCount,
            unit: usedCount == nil ? nil : "quota"
        )
    }

    private func codexLimitCandidate(from window: CodexUsageResponse.Window, id: String) -> LimitCandidate? {
        guard let used = window.usedPercent, used.isFinite else { return nil }
        let label = compactDurationLabel(seconds: window.limitWindowSeconds) ?? "window"
        return LimitCandidate(
            id: id,
            label: label,
            remaining: remainingPercent(usedPercent: used),
            resetAt: window.resetAt.map { Date(timeIntervalSince1970: $0) },
            usedCount: nil,
            limitCount: nil,
            unit: nil
        )
    }

    private func kimiWindowLabel(for window: KimiCodeUsageResponse.RateLimitWindow.WindowMeta?) -> String? {
        guard let duration = window?.duration, let unit = window?.timeUnit else { return nil }

        let seconds: Double
        switch unit {
        case "TIME_UNIT_SECOND":
            seconds = Double(duration)
        case "TIME_UNIT_MINUTE":
            seconds = Double(duration * 60)
        case "TIME_UNIT_HOUR":
            seconds = Double(duration * 60 * 60)
        case "TIME_UNIT_DAY":
            seconds = Double(duration * 60 * 60 * 24)
        default:
            return nil
        }
        return compactDurationLabel(seconds: seconds)
    }

    private func compactDurationLabel(seconds: Double?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let rounded = Int(seconds.rounded())
        let day = 60 * 60 * 24
        let hour = 60 * 60
        let minute = 60

        if rounded >= day, rounded % day == 0 {
            return "\(rounded / day)d"
        }
        if rounded >= hour, rounded % hour == 0 {
            return "\(rounded / hour)h"
        }
        if rounded >= minute, rounded % minute == 0 {
            return "\(rounded / minute)m"
        }
        return "\(rounded)s"
    }

    private func parseISO8601(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso8601Fractional.date(from: value) ?? iso8601.date(from: value)
    }
}

final class QuotaRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum FleetNotificationAction: Equatable {
    case openSession(String)
    case providers
    case accounts
    case menu
}

/// Title names the account and the crossed threshold, the subtitle the window, the body the reset.
func limitNotification(
    providerName: String,
    threshold: Int,
    windowLabel: String,
    resetAt: Date? = nil,
    now: Date = Date(),
    calendar: Calendar = .current
) -> FleetNotificationText {
    func text(_ body: String) -> FleetNotificationText {
        // A drained battery only once little is left: at 90% it would read as an alarm.
        FleetNotificationText(title: "\(threshold > 25 ? "🔋" : "🪫") \(providerName) · \(threshold)% left",
                              subtitle: "\(windowLabel) window", body: body)
    }
    guard let resetAt else { return text("Reset time unknown") }

    let seconds = resetAt.timeIntervalSince(now)
    guard seconds > 0 else { return text("Resets now") }

    let totalMinutes = max(1, Int(ceil(seconds / 60)))
    let days = totalMinutes / (24 * 60)
    let hours = (totalMinutes % (24 * 60)) / 60
    let minutes = totalMinutes % 60
    let relative: String
    if days > 0 {
        relative = hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
    } else if hours > 0 {
        relative = minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
    } else {
        relative = "\(minutes)m"
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "MMM d 'at' HH:mm"
    return text("Resets in \(relative) · \(formatter.string(from: resetAt))")
}

func notificationStateKeysToReset<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
    let prefixes = [
        "notify.remainingLast.",
        "notify.remainingNotifiedThresholds."
    ]
    return keys.filter { key in
        prefixes.contains { key.hasPrefix($0) }
    }
}
