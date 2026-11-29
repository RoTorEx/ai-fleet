import XCTest
@testable import AIFleet

final class MonitoringSettingsTests: XCTestCase {
    @MainActor
    func testPollingIntervalsPersistIndependentlyAndClampToTheSliderRange() throws {
        let suite = TestDefaults.suite("monitoring-intervals")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.quotaPollMinutes, 1)
        XCTAssertEqual(settings.agentPollSeconds, 2)

        settings.setQuotaPollMinutes(7)
        settings.setAgentPollSeconds(4)
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.quotaPollMinutes, 7)
        XCTAssertEqual(restored.agentPollSeconds, 4)

        restored.setQuotaPollMinutes(11)
        restored.setAgentPollSeconds(0)
        XCTAssertEqual(restored.quotaPollMinutes, 10)
        XCTAssertEqual(restored.agentPollSeconds, 1)
    }
}
