import Foundation
@preconcurrency import UserNotifications

enum FleetNotificationAction: Equatable {
    case openSession(String)
    case providers
    case accounts
    case menu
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
                    // Re-arm thresholds that this quota-window reset moved back above.
                    notifiedThresholds = Set(thresholds.filter { remaining <= Double($0).nextUp })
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
        guard notificationsAvailable, !sessionIDs.isEmpty else { return }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: sessionIDs.map(Self.agentIdentifier))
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

        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self, !isAgentAlert || AppSettings.shared.agentNotificationsEnabled else { return }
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
