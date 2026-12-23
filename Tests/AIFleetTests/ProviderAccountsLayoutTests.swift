import AppKit
import SwiftUI
import XCTest
@testable import AIFleet

final class ProviderAccountsLayoutTests: XCTestCase {
    private var captureSets: [(String, [MenuAccountConnection])] {
        [("4", ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)),
         ("8", ProviderMenuFixture.rows(ProviderMenuFixture.eightAccounts)),
         ("stress", ProviderMenuFixture.rows(ProviderMenuFixture.stress, setup: []))]
    }
    private let contentWidth = FleetMenuLayout.width - 36

    private func foldDefaults() throws -> (UserDefaults, () -> Void) {
        let suite = TestDefaults.suite("fold-layout")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, { TestDefaults.remove(suite, from: defaults) })
    }

    private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { descendants(of: $0, type) }
    }

    @MainActor
    private func settle(_ view: NSView) {
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testNestedProviderRowsKeepEveryQuotaColumnInsideTheMenu() {
        let quotaLine = FleetRowMetrics.resetColumnLeading + FleetRowMetrics.resetWidth
        XCTAssertLessThanOrEqual(AccountRowMetrics.indent + quotaLine, contentWidth)
        XCTAssertEqual(AccountRowMetrics.indent, AccountRowMetrics.foldWidth + FleetRowMetrics.markSpacing,
                       "Provider marks sit under the account badge")
    }

    @MainActor
    func testResetBalanceStaysOnTheResetColumnInsideAnAccount() throws {
        let (defaults, cleanup) = try foldDefaults()
        defer { cleanup() }
        let connections = ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)
        let host = NSHostingView(rootView: ProviderAccountsList(
            connections: connections, hideSignedOut: false, folds: AccountFoldState(defaults: defaults),
            openSettings: {}).frame(width: contentWidth))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        settle(host)
        let counts = descendants(of: host, ResetCreditHoverView.self)
        // Personal, Work and Lab start open; every signed-in provider in them shows a balance.
        XCTAssertEqual(counts.count, 8)
        for count in counts {
            XCTAssertEqual(count.convert(count.bounds, to: host).minX,
                           AccountRowMetrics.indent + FleetRowMetrics.resetColumnLeading, accuracy: 0.5,
                           "The hourglass starts where the reset dates of its own provider start")
        }
        func height(_ width: CGFloat) throws -> [CGFloat] {
            try connections.map { entry in
                let row = ProviderLimitRow(entry: entry, mark: "→", openSettings: {}, showsAccountScope: false)
                return try XCTUnwrap(ImageRenderer(content: row.frame(width: width)).nsImage).size.height
            }
        }
        XCTAssertEqual(try height(contentWidth - AccountRowMetrics.indent), try height(contentWidth),
                       "No provider row wraps at the nested width")
    }

    /// The list with every account folded by hand.
    @MainActor
    private func foldedList(_ accounts: [(name: String, links: [ProviderMenuFixture.Link])], defaults: UserDefaults)
        -> (ProviderAccountsList, [MenuAccountConnection]) {
        let connections = ProviderMenuFixture.rows(accounts, setup: [])
        defaults.set(Dictionary(uniqueKeysWithValues: accounts.indices.map { ("account-\($0)", false) }),
                     forKey: AccountFoldState.key)
        return (ProviderAccountsList(connections: connections, hideSignedOut: false,
                                     folds: AccountFoldState(defaults: defaults), openSettings: {}), connections)
    }

    @MainActor
    func testEveryFoldedAccountTakesOneLineWhateverItHolds() throws {
        let (defaults, cleanup) = try foldDefaults()
        defer { cleanup() }
        func height(_ accounts: [(name: String, links: [ProviderMenuFixture.Link])], width: CGFloat) throws -> CGFloat {
            let list = foldedList(accounts, defaults: defaults).0
            return try XCTUnwrap(ImageRenderer(content: list.frame(width: width)).nsImage).size.height
        }
        typealias Fixture = ProviderMenuFixture
        let one: [(name: String, links: [Fixture.Link])] = [("One", [Fixture.live("claude", [("5h", 64, 1)])])]
        let line = try height(one, width: contentWidth)
        XCTAssertLessThan(line, 24, "A folded account is one line of text")
        // One to nine providers with every mark and long names, at the menu's width and at a narrower one.
        for width in [contentWidth, contentWidth - 80] {
            for (index, account) in Fixture.oneToNine.enumerated() {
                XCTAssertEqual(try height([account], width: width), line, accuracy: 0.5,
                               "\(index + 1) providers at width \(width) take the height of one")
            }
            // Nine accounts under the line of the control that opens or folds them all.
            let all = try height(Fixture.oneToNine, width: width)
            XCTAssertEqual(all, AccountRowMetrics.foldAllHeight + 9 * line + 9 * AccountRowMetrics.accountSpacing, accuracy: 0.5)
        }
    }

    @MainActor
    func testFoldingAndUnfoldingKeepTheScrollPosition() throws {
        let (defaults, cleanup) = try foldDefaults()
        defer { cleanup() }
        let folds = AccountFoldState(defaults: defaults)
        let connections = ProviderMenuFixture.rows(ProviderMenuFixture.eightAccounts)
        let host = NSHostingController(rootView: MenuRowsViewport(maxHeight: 300) {
            ProviderAccountsList(connections: connections, hideSignedOut: false, folds: folds, openSettings: {})
                .padding(.horizontal, 10)
        }.frame(width: FleetMenuLayout.width - 16))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: FleetMenuLayout.width - 16, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        defer { window.contentViewController = nil }
        settle(host.view)
        let scroll = try XCTUnwrap(descendants(of: host.view, NSScrollView.self).first)
        let document = try XCTUnwrap(scroll.documentView)
        let start = document.frame.height
        XCTAssertGreaterThan(start, 600, "Eight accounts with four open scroll inside the viewport")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 260))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(host.view)
        let origin = scroll.contentView.bounds.origin
        XCTAssertEqual(origin.y, 260, accuracy: 0.5)

        // Studio starts folded and Work open; each is toggled both ways while the list is scrolled.
        for (account, grows) in [("account-2", true), ("account-2", false), ("account-1", false), ("account-1", true)] {
            let before = document.frame.height
            folds.toggle(account, inUse: account == "account-1")
            settle(host.view)
            XCTAssertEqual(scroll.contentView.bounds.origin, origin, "Toggling \(account) moved the list")
            if grows { XCTAssertGreaterThan(document.frame.height, before) }
            else { XCTAssertLessThan(document.frame.height, before) }
        }
        XCTAssertEqual(document.frame.height, start, accuracy: 0.5, "Folding and unfolding returns the same layout")
    }

    @MainActor
    func testAccountRowTogglesOnClickAndNestedProviderNamesStillOpenTheirMenu() async throws {
        let (defaults, cleanup) = try foldDefaults()
        defer { cleanup() }
        let folds = AccountFoldState(defaults: defaults)
        typealias Fixture = ProviderMenuFixture
        let connections = Fixture.rows([("First", [Fixture.live("claude", [("5h", 64, 1)], current: true)])], setup: [])
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let host = NSHostingController(rootView: ProviderAccountsList(
            connections: connections, hideSignedOut: false, folds: folds, openSettings: {})
            .padding(10).frame(width: contentWidth + 20, height: 120, alignment: .topLeading))
        let panel = FleetMenuPanel(content: host.view)
        panel.layout(contentSize: NSSize(width: contentWidth + 20, height: 120),
                     below: NSRect(x: screen.minX + 180, y: screen.midY, width: 18, height: 20), in: screen)
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        settle(host.view)
        func location(x: CGFloat, fromTop y: CGFloat) -> NSPoint {
            host.view.convert(NSPoint(x: x, y: host.view.isFlipped ? y : host.view.bounds.height - y), to: nil)
        }
        func click(_ point: NSPoint) throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            }
            // AppKit controls can consume the matching up event inside mouseDown.
            let press = try event(.leftMouseDown)
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            NSApp.sendEvent(press)
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(up)
            }
        }

        // The provider name sits on the second line, under the account name.
        let opened = expectation(description: "A nested provider name opens its actions")
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                           object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
                XCTAssertEqual(menu.items.first?.title, connections[0].account.email)
                XCTAssertTrue(menu.items.contains { $0.title == "Launch in Terminal" })
                opened.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try click(location(x: 10 + AccountRowMetrics.indent + 40, fromTop: 10 + 30))
        await fulfillment(of: [opened], timeout: 2)
        XCTAssertTrue(folds.chosen.isEmpty, "Opening a provider menu is not a fold choice")

        // The whole account row folds and unfolds, and the choice is saved at once.
        for expected in [false, true] {
            try click(location(x: 10 + 60, fromTop: 10 + 8))
            settle(host.view)
            XCTAssertEqual(folds.chosen, ["account-0": expected])
            XCTAssertEqual(defaults.dictionary(forKey: AccountFoldState.key) as? [String: Bool], ["account-0": expected])
        }
    }

    @MainActor
    func testCaptureAccountsList() throws {
        guard let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"] else {
            throw XCTSkip("Set FLEET_UI_CAPTURE_DIR to write captures")
        }
        let suite = TestDefaults.suite("fold-capture")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { TestDefaults.remove(suite, from: defaults) }
        for (name, connections) in captureSets {
            for scheme in [ColorScheme.light, .dark] {
                let list = ProviderAccountsList(connections: connections, hideSignedOut: false,
                                                folds: AccountFoldState(defaults: defaults), openSettings: {})
                try captureProvidersPage(list, summary: MonitoringSummary(rows: connections, monitoring: true), scheme: scheme,
                            to: "\(directory)/accounts-\(name)-\(scheme == .dark ? "dark" : "light").png")
            }
        }
        // Folded accounts with one to nine providers, and warnings at the end of a long account.
        for (name, accounts) in [("folded-1-to-9", ProviderMenuFixture.oneToNine), ("folded-warnings-last", ProviderMenuFixture.warningsLast)] {
            for scheme in [ColorScheme.light, .dark] {
                let (list, rows) = foldedList(accounts, defaults: defaults)
                try captureProvidersPage(list, summary: MonitoringSummary(rows: rows, monitoring: true), scheme: scheme,
                            to: "\(directory)/accounts-\(name)-\(scheme == .dark ? "dark" : "light").png")
            }
        }
        // All folded, all open, and all open on a small screen, where the rows scroll past 90% of it.
        for (name, open, visible) in [("all-collapsed", false, 949.0), ("all-expanded", true, 949), ("above-90-percent", true, 715)] {
            for scheme in [ColorScheme.light, .dark] {
                let rows = ProviderMenuFixture.rows(ProviderMenuFixture.fiveProviders, setup: [])
                let folds = AccountFoldState(defaults: defaults)
                folds.setAll((0..<4).map { "account-\($0)" }, open: open)
                let list = ProviderAccountsList(connections: rows, hideSignedOut: false, folds: folds, openSettings: {})
                try captureProvidersPage(list, summary: MonitoringSummary(rows: rows, monitoring: true), scheme: scheme,
                                         limit: FleetMenuLayout.heightLimit(visibleHeight: visible),
                                         to: "\(directory)/menu-\(name)-\(scheme == .dark ? "dark" : "light").png")
            }
        }
        defaults.removeObject(forKey: AccountFoldState.key)
        // The account that holds every provider, unfolded by hand.
        let connections = ProviderMenuFixture.rows(ProviderMenuFixture.stress, setup: [])
        let folds = AccountFoldState(defaults: defaults)
        folds.toggle("account-2", inUse: false)
        for scheme in [ColorScheme.light, .dark] {
            let list = ProviderAccountsList(connections: connections, hideSignedOut: false, folds: folds, openSettings: {})
            try captureProvidersPage(list, summary: MonitoringSummary(rows: connections, monitoring: true), scheme: scheme,
                        to: "\(directory)/accounts-stress-open-\(scheme == .dark ? "dark" : "light").png")
        }
    }
}

/// Renders Providers-tab content inside the menu's tab page at the menu's real width.
@MainActor
private func captureProvidersPage<Content: View>(_ content: Content, summary: MonitoringSummary, scheme: ColorScheme,
                                                 limit: CGFloat? = nil, to path: String) throws {
    let saved = UserDefaults.standard.string(forKey: "menu.tab")
    defer { UserDefaults.standard.set(saved, forKey: "menu.tab") }
    let screen = FleetMenuScreen()
    screen.tab = .providers
    let page = MenuTabBar(screen: screen, tabs: [
        .init(tab: .providers, title: "Providers", count: "\(summary.measured)/\(summary.total)", attention: false),
        .init(tab: .agents, title: "Agents", count: "0", attention: false),
        .init(tab: .processes, title: "Processes", count: "0", attention: false),
    ]) {
        // With a limit, the rows sit in the menu's own viewport and scroll past it.
        if limit == nil {
            content.padding(.horizontal, 10).padding(.vertical, 10)
        } else {
            MenuRowsViewport { content.padding(.horizontal, 10) }.padding(.vertical, 10)
        }
    }
    .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 8)
    .frame(width: FleetMenuLayout.width)
    .menuHeightLimit(limit ?? .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(\.colorScheme, scheme)
    let host = NSHostingView(rootView: page)
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = host.appearance
    window.contentView = host
    defer { window.contentView = nil }
    for _ in 0..<5 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        window.setContentSize(host.fittingSize)
    }
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
}
