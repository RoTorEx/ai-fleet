import XCTest
@testable import AIFleet

final class NotificationSoundsTests: XCTestCase {
    @MainActor
    func testSoundSelectionUsesTheEventAndKeepsSilentExplicit() {
        let done = NotificationSoundChoice(id: "agent/complete-felt-fifth.wav", title: "Agent done")
        let help = NotificationSoundChoice(id: "agent/help-chirp-pair.wav", title: "Agent needs you")
        let choices: [NotificationSoundChoice] = [.silent, .systemDefault, done, help]

        for reason in [AgentNotificationReason.approval, .question, .blocked] {
            let event = NotificationSoundEvent(reason: reason)
            XCTAssertEqual(NotificationSounds.choice(for: event, selectedID: nil, in: choices).id, help.id)
        }
        XCTAssertEqual(NotificationSounds.choice(for: .init(reason: .replyReady), selectedID: "removed", in: choices).id, done.id)
        let silent = NotificationSounds.choice(for: .quota, selectedID: "silent", in: choices)
        XCTAssertNil(NotificationSounds.notificationSound(for: silent))
    }

    func testSlowSettingsCallbacksNeverReplayReplacedOrWithdrawnAlerts() {
        var pending = PendingAgentNotifications()
        var delivered: [String] = []
        func deferDelivery(_ id: String, _ label: String) -> () -> Void {
            let token = pending.begin(id)
            return {
                if pending.consume(token, for: id) { delivered.append(label) }
            }
        }
        let old = deferDelivery("one", "old reply")
        let other = deferDelivery("two", "other pane")
        let help = deferDelivery("one", "help")
        old()
        help()
        help()
        other()
        let retired = deferDelivery("one", "retired")
        pending.cancel(["one"])
        retired()
        let disabled = deferDelivery("two", "disabled")
        pending = PendingAgentNotifications()
        let next = deferDelivery("two", "new reply")
        next()
        disabled()
        XCTAssertEqual(delivered, ["help", "other pane", "new reply"])
    }

    @MainActor
    func testCleanFleetProfileAndSilentAgentEvents() {
        let suite = TestDefaults.suite("silent-agent-events")
        let defaults = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite, from: defaults) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.agentNotificationsEnabled)
        let events: [NotificationSoundEvent] = [.done, .needsYou]
        for event in events { settings.setNotificationSound("silent", for: event) }
        let reopened = AppSettings(defaults: defaults)
        for event in events {
            let choice = NotificationSounds.choice(for: event, selectedID: reopened.notificationSoundIDs[event.rawValue],
                                                   in: [.silent, .systemDefault])
            XCTAssertEqual(choice.id, NotificationSoundChoice.silent.id)
            XCTAssertNil(NotificationSounds.notificationSound(for: choice))
        }
    }
}
