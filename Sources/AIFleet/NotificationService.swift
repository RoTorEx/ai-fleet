import Foundation
@preconcurrency import UserNotifications

enum FleetNotificationAction: Equatable {
    case openSession(String)
    case providers
    case accounts
    case menu
}

/// macOS can return notification settings after the session has moved on.
/// Keep only a token per pending banner. Never retain the prompt or reply here.
struct PendingAgentNotifications {
    private var latest: [String: UUID] = [:]

    mutating func begin(_ identifier: String) -> UUID {
        let token = UUID()
        latest[identifier] = token
        return token
    }

    mutating func consume(_ token: UUID, for identifier: String) -> Bool {
        guard latest[identifier] == token else { return false }
        latest.removeValue(forKey: identifier)
        return true
    }

    mutating func cancel(_ identifiers: [String]) {
        for id in identifiers { latest.removeValue(forKey: id) }
    }
}

@MainActor
final class NotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService(defaults: .standard, home: FileManager.default.homeDirectoryForCurrentUser)

    enum NotificationKind: String { case agent, quota, accountSignOut, test }
    private nonisolated static let agentSessionKey = "agentSessionID"
    private nonisolated static let kindKey = "kind"

    @Published var notificationStatusText = "Checking"
    @Published var notificationsEnabled = false
    @Published var lastError: String?
    var onNotificationAction: ((FleetNotificationAction) -> Void)?

    private let accountSignOutAlerts: AccountSignOutAlerts?
    private var expirySweepTimer: Timer?
    private var pendingAgents = PendingAgentNotifications()

    init(defaults: UserDefaults?, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        accountSignOutAlerts = defaults.map { AccountSignOutAlerts(defaults: $0, home: home) }
        super.init()
    }

    var notificationsAvailable: Bool {
        // UNUserNotificationCenter crashes when the binary runs outside an .app bundle.
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func configure() {
        guard notificationsAvailable else { return }
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.delegate = self
        notificationCenter.setNotificationCategories([])
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            Task { @MainActor in
                if error != nil {
                    self?.lastError = "Notification permission failed"
                }
                self?.refreshSettings()
            }
        }
        startExpirySweeper()
    }

    private func startExpirySweeper() {
        sweepExpiredNotifications()
        guard expirySweepTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sweepExpiredNotifications()
            }
        }
        timer.tolerance = 10
        expirySweepTimer = timer
    }

    func refreshSettings() {
        guard notificationsAvailable else {
            notificationStatusText = "Unavailable"
            notificationsEnabled = false
            return
        }

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.applySettings(settings)
            }
        }
    }

    func sendTestNotification() {
        send(
            identifier: "aifleet-test-\(UUID().uuidString)",
            text: FleetNotificationText(title: "🔔 AI Fleet · test", body: "Notifications are working."),
            kind: .test
        )
    }

    func resetThresholdState() {
        let defaults = UserDefaults.standard
        for key in notificationStateKeysToReset(defaults.dictionaryRepresentation().keys) {
            defaults.removeObject(forKey: key)
        }
    }

    func processDrainNotifications(statuses: [ProviderStatus]) {
        let settings = AppSettings.shared
        let thresholds = settings.notificationThresholds
        let defaults = UserDefaults.standard

        for provider in statuses where settings.isEnabled(provider.providerID) {
            guard provider.hasCurrentQuotaMeasurement else { continue }

            for window in provider.limitWindows {
                let remaining = max(0, min(100, window.remainingPercent))
                let keySuffix = "\(provider.notificationScope).\(window.id)"
                let lastRemainingKey = "notify.remainingLast.\(keySuffix)"
                let notifiedThresholdsKey = "notify.remainingNotifiedThresholds.\(keySuffix)"
                let previousRemaining = (defaults.object(forKey: lastRemainingKey) as? NSNumber)?.doubleValue ?? 101
                var notifiedThresholds = Set(defaults.array(forKey: notifiedThresholdsKey) as? [Int] ?? [])

                let identifier = Self.quotaIdentifier(scope: provider.notificationScope, windowID: window.id)
                if remaining > previousRemaining {
                    // Re-arm thresholds that a real reset/recovery moved clearly above (2% hysteresis
                    // prevents rolling-window ±1% jitter from re-firing the same threshold repeatedly).
                    let rearmed = thresholds.filter { threshold in
                        let target = Double(threshold)
                        return remaining >= 100 ? target < 100 : remaining >= target + 2
                    }
                    notifiedThresholds.subtract(rearmed)
                    defaults.set(Array(notifiedThresholds).sorted(by: >), forKey: notifiedThresholdsKey)
                    if notifiedThresholds.isEmpty {
                        removeDeliveredNotifications(identifiers: [identifier])
                    }
                }

                let crossedThresholds = thresholds.filter { threshold in
                    remaining <= Double(threshold).nextUp && !notifiedThresholds.contains(threshold)
                }

                if let threshold = crossedThresholds.min() {
                    let acceptedThresholds = Array(notifiedThresholds.union(crossedThresholds)).sorted(by: >)
                    send(
                        identifier: identifier,
                        text: limitNotification(
                            providerName: notificationName(for: provider),
                            threshold: threshold,
                            windowLabel: window.label,
                            resetAt: window.resetAt
                        ),
                        kind: .quota,
                        soundEvent: .quota
                    ) {
                        UserDefaults.standard.set(acceptedThresholds, forKey: notifiedThresholdsKey)
                    }
                }

                defaults.set(remaining, forKey: lastRemainingKey)
            }
        }
        sweepExpiredNotifications()
    }

    private func notificationName(for status: ProviderStatus) -> String {
        guard let account = AccountStore.shared.accounts.first(where: { $0.connections.contains { $0.statusID == status.id } }) else {
            return status.name
        }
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
        if status.authentication == .signedIn {
            removeDeliveredNotifications(identifiers: [Self.signOutIdentifier(scope: scope)])
        }
        guard let loss = accountSignOutAlerts.observe(status, scope: scope, accountID: accountID, polledAt: polledAt) else { return }
        let account = loss.accountID.flatMap { id in AccountStore.shared.accounts.first { $0.id == id } }
        if loss.accountID != nil && account?.connection(for: scope.provider) == nil { return }
        if scope.directory == nil, let account {
            if scope.provider == "codex" {
                let codex = CodexMonitoringStore.shared
                if codex.activeAccountID != account.id && codex.profile(for: account) != nil { return }
            } else if ProviderLaunchStore.shared.profile(scope.provider, accountID: account.id)?.native == false {
                return
            }
        }
        let name = ProviderCatalog.definition(for: scope.provider)?.name ?? status.name
        let title = account.map { $0.badge.isEmpty ? name : "\(name) (\($0.badge))" } ?? name
        send(
            identifier: Self.signOutIdentifier(scope: scope),
            text: FleetNotificationText(title: "\(title) signed out", body: "Open AI Fleet Accounts to sign in again."),
            kind: .accountSignOut,
            soundEvent: .accountSignOut
        )
    }

    func sendAgentNotification(_ alert: AgentAlert) {
        send(
            identifier: Self.agentIdentifier(alert.session.id),
            text: alert.text(showText: AppSettings.shared.agentNotificationsShowText),
            kind: .agent,
            soundEvent: NotificationSoundEvent(reason: alert.reason),
            thread: alert.session.project,
            userInfo: [Self.agentSessionKey: alert.session.id]
        )
    }

    func removeAgentNotifications(sessionIDs: [String]) {
        let identifiers = sessionIDs.map(Self.agentIdentifier)
        pendingAgents.cancel(identifiers)
        guard notificationsAvailable, !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    static func agentIdentifier(_ sessionID: String) -> String { "aifleet-agent-\(sessionID)" }
    static func quotaIdentifier(scope: String, windowID: String) -> String { "aifleet-quota-\(scope)-\(windowID)" }
    static func signOutIdentifier(scope: AccountLoginScope) -> String { "aifleet-signout-\(scope.key)" }

    /// Sweeps delivered `aifleet-agent-*` banners left over from a previous run whose session is no longer alerting.
    func pruneOrphanedAgentNotifications(activeSessionIDs: Set<String>) {
        guard notificationsAvailable else { return }
        let prefix = "aifleet-agent-"
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let stale = delivered.map(\.request.identifier).filter { id in
                guard id.hasPrefix(prefix) else { return false }
                let sessionID = String(id.dropFirst(prefix.count))
                return !activeSessionIDs.contains(sessionID)
            }
            guard !stale.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    /// Removes every delivered `aifleet-agent-*` banner (used when the user disables agent alerts).
    func removeAllAgentNotifications() {
        pendingAgents = PendingAgentNotifications()
        guard notificationsAvailable else { return }
        let prefix = "aifleet-agent-"
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            guard !ids.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// Withdraws delivered notifications whose age reached their configured TTL, including banners
    /// left over across app restarts and legacy `aifleet-drain-*` UUID quota banners.
    func sweepExpiredNotifications(now: Date = Date()) {
        guard notificationsAvailable else { return }
        let settings = AppSettings.shared
        let agentTTL = TimeInterval(settings.agentAlertTTLMinutes * 60)
        let quotaTTL = TimeInterval(settings.quotaAlertTTLMinutes * 60)
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let entries = delivered.map { (identifier: $0.request.identifier, date: $0.date) }
            let stale = Self.expiredNotificationIdentifiers(
                delivered: entries,
                now: now,
                agentTTL: agentTTL,
                quotaTTL: quotaTTL
            )
            guard !stale.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    nonisolated static func expiredNotificationIdentifiers(
        delivered: [(identifier: String, date: Date)],
        now: Date,
        agentTTL: TimeInterval,
        quotaTTL: TimeInterval,
        testTTL: TimeInterval = 5 * 60
    ) -> [String] {
        delivered.compactMap { entry in
            let age = now.timeIntervalSince(entry.date)
            let id = entry.identifier
            if id.hasPrefix("aifleet-agent-") {
                return agentTTL > 0 && age >= agentTTL ? id : nil
            }
            if id.hasPrefix("aifleet-quota-") || id.hasPrefix("aifleet-signout-") {
                return quotaTTL > 0 && age >= quotaTTL ? id : nil
            }
            if id.hasPrefix("aifleet-drain-") {
                let limit = quotaTTL > 0 ? quotaTTL : 30 * 60
                return age >= limit ? id : nil
            }
            if id.hasPrefix("aifleet-test-") {
                return testTTL > 0 && age >= testTTL ? id : nil
            }
            return nil
        }
    }

    func removeDeliveredNotifications(identifiers: [String]) {
        guard notificationsAvailable, !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    private func applySettings(_ settings: UNNotificationSettings) {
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

    func send(
        identifier: String, text: FleetNotificationText, kind: NotificationKind,
        soundEvent: NotificationSoundEvent? = nil, thread: String? = nil, userInfo: [String: String] = [:],
        onAccepted: (() -> Void)? = nil
    ) {
        let isAgentAlert = kind == .agent
        guard notificationsAvailable else {
            if !isAgentAlert { lastError = "Notifications unavailable" }
            return
        }

        let token = isAgentAlert ? pendingAgents.begin(identifier) : nil
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self else { return }
                if let token {
                    guard self.pendingAgents.consume(token, for: identifier),
                          AppSettings.shared.agentNotificationsEnabled else { return }
                }
                self.applySettings(settings)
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
