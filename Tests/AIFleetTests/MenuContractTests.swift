import AppKit
import SwiftUI
import XCTest
@testable import AIFleet

final class MenuContractTests: XCTestCase {
    @MainActor
    func testOptionsNativeItemsHaveTheRequestedOrderAndShortcuts() {
        let view = AIFleetMenuView(openSettings: {}, openLogs: {},
                                   screen: FleetMenuScreen(), agents: AgentSessionsService())
        let owner = view.optionsActions()
        let items = owner.makeMenu().items
        XCTAssertEqual(items.map(\.title), ["Integrations", "Logs", "Settings…", "Quit"])
        XCTAssertEqual(items.map(\.keyEquivalent), ["", "", ",", "q"])
        XCTAssertEqual(items[0].submenu?.items.map(\.title), ["Lens", "Grist"])
        XCTAssertEqual(items.suffix(2).map(\.keyEquivalentModifierMask), [.command, .command])
    }

    @MainActor
    func testProviderMenuKeepsSwitchAndOneOffLaunchSeparate() {
        let connection = ProviderConnection.global("claude")
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 0, name: "Personal", email: "saved@example.test",
                                   connections: [connection])
        let status = ProviderStatus(id: "claude", name: "Claude", state: .ok, detail: "Fixture",
                                    lastUpdated: nil, authentication: .signedIn)
        for isCurrent in [false, true] {
            let entry = MenuAccountConnection(account: account, connection: connection, status: status,
                                              isSelected: true, isCurrentCLI: isCurrent)
            let row = ProviderLimitRow(entry: entry, mark: "", openSettings: {})
            let items = row.accountActions().makeMenu().items
            XCTAssertEqual(items.first { $0.title == "Switch to Claude (α)" }?.isEnabled, isCurrent ? nil : true)
            XCTAssertEqual(items.first { $0.title == "Launch in Terminal" }?.isEnabled, true)
        }
    }

    @MainActor
    func testAntigravityMenuOffersActionsForTheObservedLoginState() {
        let connection = ProviderConnection.global("antigravity")
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 0, name: "Personal", email: "saved@example.test",
                                   connections: [connection])
        for signedIn in [false, true] {
            let status = ProviderStatus(id: "antigravity", name: "Antigravity", state: signedIn ? .ok : .noKey,
                                        detail: "Fixture", lastUpdated: nil,
                                        authentication: signedIn ? .signedIn : .signInRequired)
            let entry = MenuAccountConnection(account: account, connection: connection, status: status,
                                              isSelected: signedIn, isCurrentCLI: signedIn)
            let items = ProviderLimitRow(entry: entry, mark: "", openSettings: {}).accountActions().makeMenu().items
            XCTAssertEqual(items.first { $0.title == "Sign out" }?.isEnabled, signedIn ? true : nil)
            XCTAssertEqual(items.first { $0.title == "Sign in with Google" }?.isEnabled, signedIn ? nil : true)
            XCTAssertEqual(items.first { $0.title == "Launch in Terminal" }?.isEnabled, signedIn)
            XCTAssertEqual(items.first { $0.title == "Remove…" }?.isEnabled, true)
        }
    }

    @MainActor
    func testAntigravitySwitchAndTheFleetDefaultLaunchAreAvailableSeparately() {
        let connection = ProviderConnection(id: UUID().uuidString, providerID: "antigravity",
                                            configDirectory: "/tmp/fleet-profile/antigravity-cli")
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 1, name: "Work", email: "work@example.test",
                                   connections: [connection])
        let status = ProviderStatus(id: "antigravity", name: "Antigravity", state: .ok, detail: "Fixture",
                                    lastUpdated: .now, authentication: .signedIn)
        let entry = MenuAccountConnection(account: account, connection: connection, status: status,
                                          isSelected: true, isCurrentCLI: false)
        let actions = ProviderLimitRow(entry: entry, mark: "", openSettings: {}).accountActions().makeMenu().items
        XCTAssertTrue(actions.contains { $0.title == "Switch to Antigravity (β)" })
        XCTAssertTrue(actions.contains { $0.title == "Launch in Terminal" })
        let view = AIFleetMenuView(openSettings: {}, openLogs: {},
                                   screen: FleetMenuScreen(), agents: AgentSessionsService())
        var current = entry
        current.isCurrentCLI = true
        XCTAssertEqual(view.optionsActions(antigravity: current).makeMenu().items.first?.title,
                       "Launch Antigravity (β) in Terminal")
    }

    @MainActor
    func testOptionsOmitAntigravityLaunchForTheNativeLogin() {
        // Plain `agy` already opens the native login, so the options menu adds nothing for it.
        let connection = ProviderConnection.global("antigravity")
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: 0, name: "Personal", email: "native@example.test",
                                   connections: [connection])
        let status = ProviderStatus(id: "antigravity", name: "Antigravity", state: .ok, detail: "Fixture",
                                    lastUpdated: .now, authentication: .signedIn)
        let entry = MenuAccountConnection(account: account, connection: connection, status: status,
                                          isSelected: true, isCurrentCLI: true)
        let view = AIFleetMenuView(openSettings: {}, openLogs: {},
                                   screen: FleetMenuScreen(), agents: AgentSessionsService())
        XCTAssertEqual(view.optionsActions(antigravity: entry).makeMenu().items.map(\.title),
                       ["Integrations", "Logs", "Settings…", "Quit"])
    }

    @MainActor
    func testOptionsListProviderCLIUpdates() {
        let updates = [
            VendorUpdate(providerID: "codex", package: .cask("codex"), installed: "0.174.0", latest: "0.175.0"),
            VendorUpdate(providerID: "kimi", package: .formula("kimi-code"), installed: "2.8.1", latest: "2.9.1"),
        ]
        let view = AIFleetMenuView(openSettings: {}, openLogs: {},
                                   screen: FleetMenuScreen(), agents: AgentSessionsService())
        let first = view.optionsActions(updates: updates).makeMenu().items.first
        XCTAssertEqual(first?.title, "CLI Updates (2)")
        XCTAssertEqual(first?.submenu?.items.map(\.title),
                       ["Update Codex 0.174.0 → 0.175.0", "Update Kimi 2.8.1 → 2.9.1", "Update All"])
    }

    @MainActor
    func testBadgesFollowOrderAcrossRemovalReorderAndRestart() throws {
        let suite = TestDefaults.suite("stage5")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountStore(defaults: defaults, homeDirectory: root)
        let accounts = (0..<10).map { store.add(name: "Account \($0)", email: "a\($0)@example.test") }
        XCTAssertEqual(accounts.map(\.badge), Array("αβγδεζηθικ").map(String.init))
        store.remove(accounts[4].id)
        let restarted = AccountStore(defaults: defaults, homeDirectory: root)
        let remaining = accounts.filter { $0.id != accounts[4].id }.map(\.id)
        XCTAssertEqual(restarted.visibleAccounts.map(\.id), remaining, "Removal keeps the order")
        XCTAssertEqual(restarted.visibleAccounts.map(\.badge), Array("αβγδεζηθι").map(String.init), "and closes the gap")
        XCTAssertEqual(restarted.add().badge, "κ")

        // Dragging the last account to the top makes it α and shifts the rest down.
        let last = restarted.visibleAccounts.last!
        restarted.moveAccounts(from: IndexSet(integer: restarted.visibleAccounts.count - 1), to: 0)
        let reordered = AccountStore(defaults: defaults, homeDirectory: root)
        XCTAssertEqual(reordered.visibleAccounts.first?.id, last.id)
        XCTAssertEqual(reordered.visibleAccounts.first?.badge, "α")
        XCTAssertEqual(reordered.visibleAccounts.dropFirst().first?.id, remaining.first)
        XCTAssertEqual(reordered.visibleAccounts.dropFirst().first?.badge, "β")
    }

    @MainActor
    func testPanelContentFollowsEveryResize() {
        let panel = FleetMenuPanel(content: NSView())
        let screen = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let anchor = NSRect(x: 800, y: 980, width: 0, height: 0)
        for height in [1, 300, 620, 240] as [CGFloat] {
            panel.layout(contentSize: NSSize(width: 354, height: height), below: anchor, in: screen)
            XCTAssertEqual(panel.hostingView.frame.size, NSSize(width: 354, height: height))
        }
    }

    @MainActor
    func testNativeActionMenuResolvesOutsideClicksBeforeClosingProviders() {
        let panel = FleetMenuPanel(content: NSView())
        let row = CGRect(x: 24, y: 260, width: 100, height: 14)
        var dismissals = 0
        for selected in [true, false] {
            let menu = ActionMenuTrackingFixture {
                panel.handleOutsideClick { dismissals += 1 }
                XCTAssertEqual(dismissals, 0, "The click may be over a native menu command")
                return selected
            }
            panel.popUpActionMenu(menu, below: row)
            XCTAssertEqual(dismissals, selected ? 0 : 1)
        }
        panel.handleOutsideClick { dismissals += 1 }
        XCTAssertEqual(dismissals, 2, "Regular outside clicks still close the panel")
    }

    @MainActor
    func testProviderRemovalConfirmationIsAboveThePanelAndRequiresRemove() throws {
        let app = NSApplication.shared
        let panel = FleetMenuPanel(content: NSView())
        panel.setFrame(CGRect(x: 100, y: 100, width: 354, height: 300), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        for (title, confirmed) in [("Cancel", false), ("Remove", true)] {
            let click = Timer(timeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated {
                    func button(in view: NSView) -> NSButton? {
                        if let button = view as? NSButton, button.title == title { return button }
                        return view.subviews.lazy.compactMap(button(in:)).first
                    }
                    guard let window = app.modalWindow, let content = window.contentView,
                          let response = button(in: content) else {
                        XCTFail("Provider removal must present a native confirmation with \(title)")
                        app.abortModal()
                        return
                    }
                    XCTAssertTrue(window.isVisible)
                    XCTAssertGreaterThan(window.level.rawValue, panel.level.rawValue)
                    response.performClick(nil)
                }
            }
            RunLoop.main.add(click, forMode: .modalPanel)
            XCTAssertEqual(confirmProviderRemoval("Claude", badge: "β"), confirmed)
            click.invalidate()
            XCTAssertTrue(panel.isVisible)
        }
    }

    @MainActor
    func testMarksUseProviderNameMetricsWithoutIncreasingLineHeight() {
        let reference = NSHostingView(rootView: Text("Codex").font(.system(size: 12, weight: .medium)))
        let expected = reference.fittingSize.height
        for mark in ["", "→", "↓", "×", "?"] {
            let view = NSHostingView(rootView: RowMark(mark: mark))
            XCTAssertEqual(view.fittingSize.height, expected, accuracy: 0.1,
                           "A mark must draw inside the provider-name line metrics")
        }
    }

    @MainActor
    func testChangingAccountMarksKeepsEveryProviderBlockInPlace() async throws {
        let state = MarkerLayoutState()
        let host = NSHostingController(rootView: MarkerLayoutFixture(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 354, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil }
        var reference: [Int: CGRect]?
        for marks in [["↓", "→", "", "→"], ["→", "", "↓", "→"],
                      ["→", "↓", "", "→"], ["×", "?", "", "→"]] {
            state.marks = marks
            try await Task.sleep(nanoseconds: 80_000_000)
            host.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(state.frames.count, 4)
            if let reference {
                for index in 0..<4 {
                    let before = try XCTUnwrap(reference[index])
                    let after = try XCTUnwrap(state.frames[index])
                    XCTAssertEqual(after.minY, before.minY, accuracy: 0.1, "Provider \(index) moved after account selection")
                    XCTAssertEqual(after.height, before.height, accuracy: 0.1, "A marker changed provider row height")
                }
            } else { reference = state.frames }
        }
    }

    func testMonthLabelIsNotReadAsMinutes() {
        let month = ProviderLimitWindow(id: "monthly", label: "1m", remainingPercent: 98, resetAt: nil)
        let minute = ProviderLimitWindow(id: "primary", label: "1m", remainingPercent: 98, resetAt: nil)
        XCTAssertEqual(month.durationSeconds, 2_592_000)
        XCTAssertEqual(minute.durationSeconds, 60)
    }

    func testUnavailableProviderRowsSinkAndEachHalfKeepsItsOrder() {
        func row(_ provider: String, _ state: ProviderStatus.State) -> MenuAccountConnection {
            let account = FleetAccount(id: provider, badgeIndex: 0, name: "", email: "", connections: [])
            return MenuAccountConnection(account: account, connection: .global(provider),
                                         status: ProviderStatus(id: provider, name: provider, state: state, detail: "", lastUpdated: Date(),
                                                                remainingPercent: state == .ok || state == .limited ? 50 : nil), isSelected: false)
        }
        let rows = [row("claude", .noKey), row("codex", .ok), row("qwen", .notInstalled), row("kimi", .limited)]
        XCTAssertEqual(menuRowsAvailableFirst(rows).map(\.connection.providerID), ["codex", "kimi", "claude", "qwen"])
    }

    func testHidingSignedOutAccountsKeepsOtherStatusesAndAccounts() {
        func row(_ id: String, authentication: ProviderStatus.Authentication) -> MenuAccountConnection {
            let connection = ProviderConnection(id: id, providerID: "claude", globalAssociation: true)
            let account = FleetAccount(id: id, badgeIndex: 0, name: "", email: "", connections: [connection])
            let status = ProviderStatus(id: id, name: "Claude", state: .offline, detail: "", lastUpdated: nil,
                                        remainingPercent: authentication == .signedIn ? 50 : nil,
                                        authentication: authentication)
            return MenuAccountConnection(account: account, connection: connection, status: status, isSelected: false)
        }
        let rows = [
            row("signed-out", authentication: .signInRequired),
            row("active", authentication: .signedIn),
            row("unknown", authentication: .unknown),
            row("denied", authentication: .accessDenied),
        ]
        XCTAssertEqual(menuRowsAvailableFirst(rows).map(\.connection.id), ["active", "signed-out", "unknown", "denied"])
        XCTAssertEqual(menuRowsAvailableFirst(rows, hideSignedOut: true).map(\.connection.id), ["active", "unknown", "denied"])
    }

    func testRelaunchBelongsToABannerClickJustBeforeOrAfterItAndToNothingElse() {
        let relaunch = Date(timeIntervalSince1970: 1_000)
        var gate = RelaunchGate()
        XCTAssertFalse(gate.isClick(relaunchAt: relaunch), "Spotlight or Finder: the menu opens")
        gate.clicked(at: relaunch.addingTimeInterval(-RelaunchGate.before - 0.1))
        XCTAssertFalse(gate.isClick(relaunchAt: relaunch), "An old click does not swallow a later relaunch")
        gate.clicked(at: relaunch.addingTimeInterval(-0.2))
        XCTAssertTrue(gate.isClick(relaunchAt: relaunch), "The click arrived first")
        gate = RelaunchGate()
        gate.clicked(at: relaunch.addingTimeInterval(RelaunchGate.grace / 2))
        XCTAssertTrue(gate.isClick(relaunchAt: relaunch), "The click arrived during the wait")
    }

    @MainActor
    func testSetupRowsHaveNoSavedAccountAndDoNotCount() throws {
        let suite = TestDefaults.suite("stage5")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        let codex = CodexMonitoringStore(defaults: defaults)
        let rows = menuProviderRows(accounts: [], enabled: { $0 != "qwen" }, global: {
            LocalProviderAuth.unknown.status(for: ProviderCatalog.definition(for: $0)!)
        }, statusForConnection: { _ in nil }, codex: codex)
        XCTAssertEqual(rows.map { $0.status.name }, ["Antigravity", "Claude", "Codex", "GLM", "Grok", "Kimi"])
        XCTAssertTrue(rows.allSatisfy { $0.isSetup && $0.account.badge.isEmpty })
        XCTAssertTrue(rows.allSatisfy { $0.accountScope == "Unassigned" })
        XCTAssertEqual(MonitoringSummary(rows: rows, monitoring: true).total, 0)
        let account = FleetAccount(id: "test", badgeIndex: 9, name: "Test", email: "", connections: [])
        let zero = ProviderStatus(id: "kimi", name: "Kimi", state: .limited, detail: "", lastUpdated: Date(), remainingPercent: 0)
        let saved = MenuAccountConnection(account: account, connection: .global("kimi"), status: zero, isSelected: false)
        XCTAssertEqual(saved.accountScope, "κ")
        let summary = MonitoringSummary(rows: rows + [saved], monitoring: false)
        XCTAssertEqual(summary.total, 1)
        XCTAssertEqual(summary.measured, 1)
    }

    func testResetBoundariesAndReasonSurviveAccountMapping() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(QuotaResetState(resetAt: nil, now: now).text(now: now), "Not reported")
        XCTAssertEqual(QuotaResetState(resetAt: now, now: now).text(now: now), "Reset due")
        XCTAssertEqual(QuotaResetState(resetAt: now.addingTimeInterval(0.1), now: now).text(now: now), "1s")
        XCTAssertEqual(QuotaResetState(resetAt: now.addingTimeInterval(90061), now: now).text(now: now), "1d 1h 1m 1s")
        XCTAssertEqual(QuotaResetState(resetAt: now.addingTimeInterval(7205), now: now).text(now: now), "2h 0m 5s")
        XCTAssertEqual(QuotaResetState(resetAt: now.addingTimeInterval(86400), now: now).text(now: now), "1d 0h 0m 0s")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9))!
        let laterToday = calendar.date(byAdding: .hour, value: 2, to: morning)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: laterToday)!
        XCTAssertFalse(formatResetTime(laterToday, now: morning, calendar: calendar).contains("Nov"))
        XCTAssertTrue(formatResetTime(tomorrow, now: morning, calendar: calendar).contains("Nov"))
        let status = ClaudeQuota.unavailable("arbitrary provider text", reason: .rateLimited).withAuthentication(.signedIn)
        let mapped = ProviderConnection.global("claude").status(from: status).withAccount(nil)
        XCTAssertEqual(mapped.quotaFailureReason, .rateLimited)
        XCTAssertEqual(MenuConnectionState(status: mapped).detail, "Quota requests limited")
    }

    func testResetCreditCountsAndDeadlinesStayIndependentOfQuotaWindows() throws {
        let now = Date(timeIntervalSince1970: 0)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func balance(_ json: String) throws -> ResetCredits? {
            let report = try decoder.decode(CodexResetCreditReport.self, from: Data(json.utf8))
            let formatter = ISO8601DateFormatter()
            return report.balance(at: now) { $0.flatMap(formatter.date(from:)) }
        }
        let partial = try XCTUnwrap(balance(#"""
        {"available_count":4,"credits":[
          {"id":"a","status":"available","expires_at":"1970-01-03T00:00:00Z"},
          {"id":"a","status":"available","expires_at":"1970-01-03T00:00:00Z"},
          {"id":"b","status":"available","expires_at":null},
          {"id":"c","status":"available","expires_at":"not a date"},
          {"id":"d","status":"available","expires_at":"1969-12-31T23:59:59Z"},
          {"id":"e","status":"redeeming","expires_at":"1970-01-02T00:00:00Z"},17]}
        """#))
        let first = try XCTUnwrap(partial.earliestExpiry)
        XCTAssertEqual(partial.expirations, [now.addingTimeInterval(2 * QuotaPace.daySeconds)])
        let text = ResetCreditText(partial, now: now)
        XCTAssertEqual(text.count, "4")
        XCTAssertTrue(text.detail.contains("Reset 1 · "))
        XCTAssertTrue(text.detail.contains("3 expiries unknown"))
        XCTAssertEqual(text.hint.components(separatedBy: "\n").last, "3 expiries unknown")
        XCTAssertTrue(text.urgent)
        XCTAssertEqual(ResetCreditText(partial, now: first).count, "—")
        XCTAssertFalse(ResetCreditText(partial, now: first).urgent)
        XCTAssertTrue(ResetCreditText(partial, now: first.addingTimeInterval(-3600)).urgent)
        XCTAssertEqual(ResetCreditText(try balance(#"{"available_count":0}"#), now: now).count, "0")
        let countOnly = ResetCreditText(try balance(#"{"available_count":1,"credits":"invalid"}"#), now: now)
        XCTAssertEqual(countOnly.count, "1")
        XCTAssertTrue(countOnly.detail.contains("1 expiry unknown"))
        XCTAssertFalse(countOnly.urgent)
        XCTAssertEqual(ResetCreditText(nil, now: now).count, "—")
        XCTAssertEqual(ResetCreditText(nil, now: now).hint, "Balance unknown")
        XCTAssertNil(try balance(#"{"available_count":-1}"#))
        let oldPayload = #"{"rate_limit":{"primary_window":{"used_percent":55}},"rate_limit_reset_credits":"invalid"}"#
        let usage = try decoder.decode(CodexUsageResponse.self, from: Data(oldPayload.utf8))
        XCTAssertNil(usage.rateLimitResetCredits)
        XCTAssertEqual(usage.rateLimit?.primaryWindow?.usedPercent, 55)
    }

    func testResetTooltipOrdersEveryExpiryAndWarnsStrictlyInsideFiveDays() throws {
        let now = Date(timeIntervalSince1970: 0)
        let first = now.addingTimeInterval(5 * 24 * 3600)
        let later = first.addingTimeInterval(3600)
        let balance = ResetCredits(availableCount: 3, expirations: [later, first, later])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        var format = Date.FormatStyle(date: .long, time: .shortened)
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        let text = ResetCreditText(balance, now: now, calendar: calendar)
        XCTAssertEqual(text.count, "3")
        XCTAssertEqual(text.detail.components(separatedBy: "\n"), [
            "3 resets available.", "Reset 1 · \(first.formatted(format))",
            "Reset 2 · \(later.formatted(format))", "Reset 3 · \(later.formatted(format))"
        ])
        XCTAssertFalse(text.urgent)
        XCTAssertEqual(text.hint.components(separatedBy: "\n"), [first, later, later].enumerated().map {
            "#\($0.offset + 1)  \(formatResetTime($0.element, now: now, calendar: calendar, includeDate: true))"
        })
        let nextYear = try XCTUnwrap(calendar.date(byAdding: .year, value: 1, to: later))
        let nextYearText = ResetCreditText(.init(availableCount: 1, expirations: [nextYear]), now: now, calendar: calendar)
        var year = Date.FormatStyle.dateTime.year()
        year.calendar = calendar
        year.timeZone = calendar.timeZone
        XCTAssertTrue(nextYearText.hint.contains(nextYear.formatted(year)))
        XCTAssertTrue(ResetCreditText(balance, now: now.addingTimeInterval(1)).urgent)
        let afterFirst = ResetCreditText(balance, now: first, calendar: calendar)
        XCTAssertTrue(afterFirst.urgent)
        XCTAssertEqual(afterFirst.count, "—")
        XCTAssertFalse(afterFirst.detail.contains("Reset 1 · "))
        XCTAssertTrue(afterFirst.detail.contains("Reset 2 · "))
        XCTAssertFalse(ResetCreditText(balance, now: later).urgent)
    }

    func testReadsResetBalanceFromAnExistingCodexQuotaCache() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let credits = ResetCredits(availableCount: 3, expirations: [date])
        let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "", lastUpdated: date, resetCredits: credits)
        let encoded = try JSONEncoder().encode(status)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var balance = try XCTUnwrap(old["codexResetCredits"] as? [String: Any])
        balance.removeValue(forKey: "grants")
        old["codexResetCredits"] = balance
        let restored = try JSONDecoder().decode(ProviderStatus.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(restored.resetCredits, credits)
    }
}

private final class ActionMenuTrackingFixture: NSMenu {
    let track: () -> Bool

    init(track: @escaping () -> Bool) {
        self.track = track
        super.init(title: "Provider actions")
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
        track()
    }
}

@MainActor
private final class MarkerLayoutState: ObservableObject {
    @Published var marks = ["↓", "→", "", "→"]
    var frames: [Int: CGRect] = [:]
}

private struct MarkerFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

@MainActor
private struct MarkerLayoutFixture: View {
    @ObservedObject var state: MarkerLayoutState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<4) { index in
                let provider = ["claude", "codex", "codex", "kimi"][index]
                let connection = ProviderConnection(id: "fixture-\(index)", providerID: provider)
                let account = FleetAccount(id: "fixture-\(index)", badgeIndex: index, name: "Fixture", email: "fixture@example.test", connections: [connection])
                let status = ProviderStatus(id: provider, name: provider.capitalized, state: .ok,
                    detail: "Fixture", lastUpdated: nil, remainingPercent: 80,
                    limitWindows: [ProviderLimitWindow(id: "weekly", label: "7d", remainingPercent: 80, resetAt: nil)])
                ProviderLimitRow(entry: MenuAccountConnection(account: account, connection: connection,
                    status: status, isSelected: true), mark: state.marks[index], openSettings: {})
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: MarkerFramesKey.self,
                            value: [index: geometry.frame(in: .named("provider-blocks"))])
                    })
            }
        }
        .coordinateSpace(name: "provider-blocks")
        .frame(width: 354, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(MarkerFramesKey.self) { state.frames = $0 }
    }
}
