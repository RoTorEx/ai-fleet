import AppKit
import SwiftUI
import XCTest
@testable import AIFleet

final class MenuLayoutTests: XCTestCase {
    @MainActor
    func testOnlyTheResetCountShowsExpiriesAndProviderNamesOpenTheirMenusOnFirstClick() async throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let credits = ResetCredits(availableCount: 2, expirations: [
            Date(timeIntervalSinceNow: 86_400), Date(timeIntervalSinceNow: 172_800)
        ])
        let fable = try XCTUnwrap(ResetCredits(grants: [.init(kind: .fable, expiresAt: Date(timeIntervalSinceNow: 172_800))]))
        func row(_ name: String) -> some View {
            let id = name.lowercased()
            let connection = ProviderConnection.global(id)
            let account = FleetAccount(id: "test-\(id)", badgeIndex: 0, name: name,
                                       email: "\(id)@example.test", connections: [connection])
            let status = ProviderStatus(id: id, name: name, state: .ok, detail: "", lastUpdated: .now,
                remainingPercent: 42, limitWindows: [.init(id: "7d", label: "7d", remainingPercent: 42,
                                                          resetAt: Date(timeIntervalSinceNow: 3600))],
                resetCredits: id == "codex" ? credits : fable, authentication: .signedIn)
            let entry = MenuAccountConnection(account: account, connection: connection, status: status, isSelected: true)
            return ProviderLimitRow(entry: entry, mark: "→", openSettings: {})
                .frame(height: 50, alignment: .topLeading)
        }
        let rows = VStack(spacing: 0) {
            row("Codex")
            row("Claude")
        }
        let host = NSHostingController(rootView: rows.environment(\.colorScheme, .light))
        let panel = FleetMenuPanel(content: host.view)
        panel.layout(contentSize: NSSize(width: 318, height: 100),
                     below: NSRect(x: screen.minX + 180, y: screen.midY, width: 18, height: 20), in: screen)
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000)
        func descendant<T: NSView>(of view: NSView, matching type: T.Type, _ matches: (T) -> Bool) -> T? {
            if let match = view as? T, matches(match) { return match }
            for child in view.subviews {
                if let match = descendant(of: child, matching: type, matches) { return match }
            }
            return nil
        }
        let target = try XCTUnwrap(descendant(of: host.view, matching: ResetCreditHoverView.self) { _ in true })
        let area = try XCTUnwrap(target.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
        let owner = try XCTUnwrap(area.owner as? NSResponder)
        XCTAssertTrue(area.options.contains([.activeAlways, .inVisibleRect]))
        let rect = target.convert(target.visibleRect, to: host.view)
        let leading = FleetRowMetrics.resetColumnLeading
        let namePoint = NSPoint(x: 40, y: rect.midY)
        let down: CGFloat = host.view.isFlipped ? 1 : -1
        XCTAssertEqual(rect.minX, leading, accuracy: 1)
        for x in [leading + 3, leading + 16] {
            XCTAssertTrue(rect.contains(NSPoint(x: x, y: rect.midY)), "Both the hourglass and digit show expiries")
        }
        for point in [namePoint, NSPoint(x: leading - 3, y: rect.midY), NSPoint(x: leading + 25, y: rect.midY),
                      NSPoint(x: rect.midX, y: rect.midY + down * 20)] {
            XCTAssertFalse(rect.contains(point), "The name, whitespace and quota line must stay outside the hover target")
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            let location = host.view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            return try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, trackingNumber: 0, userData: nil))
        }
        func visibleDetail() -> NSHostingView<ResetCreditExpiryCard>? {
            guard panel.isVisible, let surface = panel.contentView else { return nil }
            return descendant(of: surface, matching: NSHostingView<ResetCreditExpiryCard>.self) { _ in true }
        }
        owner.mouseExited(with: try event(.mouseExited))
        XCTAssertNil(visibleDetail())
        let claudeCount = try XCTUnwrap(descendant(of: host.view, matching: ResetCreditHoverView.self) { $0 !== target })
        claudeCount.mouseEntered(with: try event(.mouseEntered))
        XCTAssertEqual(visibleDetail()?.rootView.text, ResetCreditText(fable, now: .now).hint)
        claudeCount.mouseExited(with: try event(.mouseExited))
        XCTAssertNil(visibleDetail())
        owner.mouseEntered(with: try event(.mouseEntered))
        let card = try XCTUnwrap(visibleDetail(), "The card must already be visible when mouseEntered returns")
        XCTAssertEqual(card.rootView.text, ResetCreditText(credits, now: .now).hint)
        XCTAssertIdentical(card.window, panel)
        let viewport = try XCTUnwrap(card.enclosingScrollView)
        XCTAssertNil(viewport.hitTest(NSPoint(x: viewport.bounds.midX, y: viewport.bounds.midY)))
        XCTAssertGreaterThanOrEqual(card.visibleRect.width, card.fittingSize.width)
        XCTAssertLessThan(card.frame.width, 160, "Two deadlines should fit inside the quota time column")
        XCTAssertGreaterThan(card.bounds.height, 22)
        XCTAssertLessThan(card.bounds.height, 44)
        XCTAssertFalse(card.convert(card.bounds, to: host.view).intersects(rect))
        if let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"] {
            let surface = try XCTUnwrap(panel.contentView)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                panel.appearance = NSAppearance(named: name)
                host.rootView = rows.environment(\.colorScheme, name == .darkAqua ? .dark : .light)
                try await Task.sleep(nanoseconds: 50_000_000)
                surface.layoutSubtreeIfNeeded()
                panel.display()
                // Capture this fixture window with its composited menu material and vibrancy.
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber),
                    URL(fileURLWithPath: directory).appendingPathComponent("expiry-\(name.rawValue).png").path]
                try capture.run()
                capture.waitUntilExit()
                XCTAssertEqual(capture.terminationStatus, 0)
            }
        }
        target.update((1...18).map { "#\($0)  12 Dec 20:05" }.joined(separator: "\n"))
        let surface = try XCTUnwrap(panel.contentView)
        let pointer = target.convert(NSPoint(x: 4, y: 4), to: surface.superview)
        XCTAssertIdentical(surface.hitTest(pointer), target, "A long list can receive the wheel over the hosted count")
        target.update("No resets available")
        XCTAssertEqual(visibleDetail()?.rootView.text, "No resets available")
        owner.mouseExited(with: try event(.mouseExited))
        XCTAssertNil(visibleDetail())
        for (provider, y) in [("codex", namePoint.y), ("claude", namePoint.y + down * 50)] {
            let location = host.view.convert(NSPoint(x: namePoint.x, y: y), to: nil)
            try await assertFirstClickOpensAccountMenu(provider, at: location, in: panel)
            XCTAssertNil(visibleDetail())
        }
        owner.mouseEntered(with: try event(.mouseEntered))
        XCTAssertNotNil(visibleDetail())
        host.view.removeFromSuperview()
        XCTAssertNil(visibleDetail(), "Closing the menu while hovered must dismiss the card")
    }

    @MainActor
    func testResetExpiryListFitsAtPanelEdgesAndCanScrollFromTheCount() async throws {
        let host = NSView()
        let panel = FleetMenuPanel(content: host)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        panel.layout(contentSize: NSSize(width: 290, height: 145),
                     below: NSRect(x: screen.minX + 160, y: screen.midY, width: 18, height: 20), in: screen)
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        let surface = try XCTUnwrap(panel.contentView)
        let count = ResetCreditHoverView(frame: NSRect(x: 255, y: 9, width: 20, height: 13))
        host.addSubview(count)
        let lines = (1...18).map { "#\($0)  12 Dec 20:05" }.joined(separator: "\n")
        count.update(lines)
        let enter = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        for y in [CGFloat(9), host.bounds.maxY - 22] {
            count.setFrameOrigin(NSPoint(x: 255, y: y))
            count.mouseEntered(with: enter)
            let scroll = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSScrollView }.last)
            let rows = try XCTUnwrap(scroll.documentView as? NSHostingView<ResetCreditExpiryCard>)
            let counter = count.convert(count.bounds, to: surface)
            XCTAssertTrue(surface.bounds.insetBy(dx: 5, dy: 5).contains(scroll.frame))
            XCTAssertFalse(scroll.frame.intersects(counter))
            XCTAssertEqual(rows.rootView.text, lines)
            XCTAssertGreaterThan(rows.bounds.height, scroll.bounds.height)
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                              wheel1: -60, wheel2: 0, wheel3: 0))
            let point = count.convert(NSPoint(x: 5, y: 5), to: surface.superview)
            let receiver = try XCTUnwrap(surface.hitTest(point))
            XCTAssertIdentical(receiver, count)
            let before = scroll.documentVisibleRect
            receiver.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try await Task.sleep(nanoseconds: 150_000_000)
            scroll.layoutSubtreeIfNeeded()
            XCTAssertNotEqual(scroll.documentVisibleRect.origin, before.origin,
                              "Wheel over the count should scroll \(rows.frame) within \(scroll.contentView.bounds)")
            count.mouseExited(with: enter)
            XCTAssertNil(scroll.superview)
        }
    }

    @MainActor
    private func assertFirstClickOpensAccountMenu(_ provider: String, at point: NSPoint, in panel: FleetMenuPanel) async throws {
        let opened = expectation(description: "First click opens \(provider)'s account actions")
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                           object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
                XCTAssertEqual(menu.items.first?.title, "\(provider)@example.test")
                XCTAssertTrue(menu.items.contains { $0.title == "Launch in Terminal" })
                XCTAssertFalse(menu.items.contains { $0.title.contains("reset") })
                opened.fulfill()
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        // AppKit controls can consume the matching up event inside mouseDown.
        let press = try click(.leftMouseDown)
        NSApp.postEvent(try click(.leftMouseUp), atStart: true)
        NSApp.sendEvent(press)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(up)
        }
        await fulfillment(of: [opened], timeout: 2)
    }

    @MainActor
    func testResetCreditsFitTheHeader() throws {
        let now = Date()
        let first = now.addingTimeInterval(3 * QuotaPace.daySeconds)
        let second = now.addingTimeInterval(7 * QuotaPace.daySeconds)
        let balances: [ResetCredits?] = [
            .init(availableCount: 3, expirations: [second, first, second]),
            .init(availableCount: 3, expirations: [first]),
            .init(availableCount: 1, expirations: [now.addingTimeInterval(3600)]),
            .init(availableCount: 2, expirations: []),
            .init(availableCount: 0, expirations: []), nil,
            .init(availableCount: 2, expirations: [second, second])
        ]
        let connection = ProviderConnection.global("codex")
        let rows = balances.enumerated().map { index, balance in
            let account = FleetAccount(id: "sample-\(index)", badgeIndex: index, name: "Sample",
                                       email: "sample@example.test", connections: [connection])
            let status = ProviderStatus(id: "codex", name: "Codex", state: .ok, detail: "", lastUpdated: now,
                remainingPercent: 42, limitWindows: [
                    .init(id: "5h", label: "5h", remainingPercent: 42, resetAt: now.addingTimeInterval(3600)),
                    .init(id: "7d", label: "7d", remainingPercent: 67, resetAt: second)
                ], resetCredits: balance)
            let entry = MenuAccountConnection(account: account, connection: connection, status: status, isSelected: true)
            return ProviderLimitRow(entry: entry, mark: index == 0 ? "→" : "", openSettings: {})
        }
        let width = FleetMenuLayout.width - 36
        let baseline = try XCTUnwrap(ImageRenderer(content: rows[5].frame(width: width)).nsImage).size
        for row in rows {
            XCTAssertEqual(try XCTUnwrap(ImageRenderer(content: row.frame(width: width)).nsImage).size, baseline)
        }
        for scheme in [ColorScheme.light, .dark] {
            let content = VStack(alignment: .leading, spacing: 10) {
                ForEach(rows.indices, id: \.self) { rows[$0] }
            }
            .padding(.horizontal, 18).padding(.vertical, 10).frame(width: FleetMenuLayout.width)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, Int(FleetMenuLayout.width * renderer.scale))
            if let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"] {
                let file = scheme == .light ? "codex-resets-light.png" : "codex-resets-dark.png"
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent(file))
            }
        }
    }

    @MainActor
    func testProviderQuotaRowsFitOnOneLineAtMenuWidth() throws {
        let windows = [("g5", "5h (Gemini, Orchestrator)", "Gemini Models", 64.15),
                       ("g7", "7d (Gemini)", "Gemini Models", 89.29),
                       ("c5", "5h (Opus, Sonnet)", "Claude and GPT models", 0.0),
                       ("c7", "7d (Opus, Sonnet)", "Claude and GPT models", 50.0)].map { id, label, group, percent in
            ProviderLimitWindow(id: id, label: label, remainingPercent: percent,
                                resetAt: Date(timeIntervalSinceNow: 3600), quotaGroup: group)
        }
        let status = ProviderStatus(id: "antigravity", name: "Antigravity", state: .ok, detail: "", lastUpdated: Date(),
                                    remainingPercent: 0, limitWindows: windows)
        func lineHeight(_ window: ProviderLimitWindow) throws -> CGFloat {
            let line = LimitWindowLine(window: window, status: status)
                .frame(width: FleetMenuLayout.width - 36 - FleetRowMetrics.detailIndent)
            return try XCTUnwrap(ImageRenderer(content: line).nsImage).size.height
        }
        let long = ProviderLimitWindow(id: "extra", label: "5h (Opus, Sonnet, GPT, additional family)",
                                       remainingPercent: 62, resetAt: nil, quotaGroup: "Shared")
        let singleLine = try lineHeight(windows[1])
        for window in windows + [long] {
            XCTAssertEqual(try lineHeight(window), singleLine, window.label)
        }

        let peers = [("Claude", "7d (Fable)", 53.0), ("Codex", "7d", 100.0), ("Kimi", "1m", 8.5)].map { name, label, value in
            let window = ProviderLimitWindow(id: "quota", label: label, remainingPercent: value, resetAt: windows[0].resetAt)
            return ProviderStatus(id: name.lowercased(), name: name, state: .ok, detail: "", lastUpdated: Date(),
                                  remainingPercent: value, limitWindows: [window])
        }
        let entries = ([status] + peers).map { status in
            let connection = ProviderConnection.global(status.providerID)
            let account = FleetAccount(id: "sample", badgeIndex: 0, name: "Sample", email: "", connections: [connection])
            return MenuAccountConnection(account: account, connection: connection, status: status, isSelected: true)
        }
        let rows = VStack(alignment: .leading, spacing: 10) {
            ForEach(entries) { ProviderLimitRow(entry: $0, mark: "→", openSettings: {}) }
        }
        .padding(.horizontal, 18).padding(.vertical, 10).frame(width: FleetMenuLayout.width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: rows)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, Int(FleetMenuLayout.width * renderer.scale))
        if let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"] {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("provider-quota-columns.png"))
        }
    }

    @MainActor
    func testProvidersRenderTheSameQuotaColumnsAndRoundOnlyTheDisplayedValue() throws {
        func renderedLine(_ provider: String, _ percent: Double, label: String = "5h", group: String? = nil) throws -> Data {
            let window = ProviderLimitWindow(id: "g5", label: label, remainingPercent: percent,
                                            resetAt: nil, quotaGroup: group)
            let status = ProviderStatus(id: provider, name: provider, state: .ok, detail: "",
                                        lastUpdated: nil, remainingPercent: percent, limitWindows: [window])
            let line = LimitWindowLine(window: window, status: status)
                .frame(width: FleetMenuLayout.width - 36 - FleetRowMetrics.detailIndent)
            let renderer = ImageRenderer(content: line)
            renderer.scale = 2
            return try XCTUnwrap(renderer.cgImage?.dataProvider?.data) as Data
        }
        let standard = try renderedLine("claude", 64)
        for cached in ["5h", "5h (Gemini)", "5h (Gemini, Orchestrator)"] {
            XCTAssertEqual(try renderedLine("antigravity", 64.15, label: cached, group: "Gemini Models"), standard, cached)
        }
        XCTAssertEqual(try renderedLine("antigravity", 64.15, label: "5h (Opus, Sonnet)", group: "Claude and GPT models"),
                       try renderedLine("claude", 64, label: "5h (Claude)"))
        for (raw, whole) in [(0.49, 0.0), (0.5, 1.0), (64.49, 64.0), (64.5, 65.0), (99.5, 100.0)] {
            XCTAssertEqual(try renderedLine("codex", raw), try renderedLine("kimi", whole), "\(raw)")
        }
        XCTAssertNotEqual(standard, try renderedLine("claude", 65))
    }

    func testMenuPanelHangsBelowStatusItemAndStaysOnScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let item = NSRect(x: 1200, y: 945, width: 18, height: 24)

        let centered = FleetMenuPanel.frame(contentSize: NSSize(width: 354, height: 500), below: item, in: screen)
        XCTAssertEqual(centered.midX, item.midX, accuracy: 1)
        XCTAssertEqual(centered.maxY, item.minY - FleetMenuPanel.gap, accuracy: 1)

        let edge = NSRect(x: 1490, y: 945, width: 18, height: 24)
        let clamped = FleetMenuPanel.frame(contentSize: NSSize(width: 520, height: 500), below: edge, in: screen)
        XCTAssertEqual(clamped.maxX, screen.maxX - FleetMenuPanel.screenMargin, accuracy: 1)
        XCTAssertEqual(clamped.width, 520)

        let tall = FleetMenuPanel.frame(contentSize: NSSize(width: 354, height: 2000), below: item, in: screen)
        XCTAssertGreaterThanOrEqual(tall.minY, screen.minY + FleetMenuPanel.screenMargin - 1)
    }

    @MainActor
    func testClosedMenuHoldsNoContentAndOpensAtFullSizeInOneLayout() {
        let screen = FleetMenuScreen()
        let service = StatusService(session: URLSession(configuration: .ephemeral))
        let host = NSHostingController(rootView: FleetMenuRoot(screen: screen, agents: AgentSessionsService(), service: service,
            openSettings: {}, openLogs: {}))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 354, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        defer { window.contentViewController = nil }
        host.view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(host.view.fittingSize.height, 2)
        // showPanel measures right after opening; the first layout must already be the menu.
        screen.isOpen = true
        host.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.view.fittingSize.width, FleetMenuLayout.width, accuracy: 1)
        XCTAssertGreaterThan(host.view.fittingSize.height, 250)
        screen.isOpen = false
        host.view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(host.view.fittingSize.height, 2)
    }

    @MainActor
    func testBlockedSwitchDetailsExpandAndCollapseInBothAppearances() async throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let state = SwitchNoticeState()
            let host = NSHostingController(rootView: LiveSwitchNotice(state: state)
                .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 280, height: 100),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentViewController = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentViewController = nil }
            var collapsedHeight: CGFloat = 0
            for expanded in [false, true, false] {
                state.expanded = expanded
                for _ in 0..<10 {
                    host.view.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                let size = host.view.fittingSize
                XCTAssertEqual(size.width, 280, accuracy: 1)
                if expanded {
                    XCTAssertGreaterThan(size.height, collapsedHeight + 60)
                } else if collapsedHeight == 0 {
                    collapsedHeight = size.height
                    XCTAssertLessThan(collapsedHeight, 100)
                } else {
                    XCTAssertEqual(size.height, collapsedHeight, accuracy: 1)
                }
                if let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"] {
                    window.setContentSize(size)
                    host.view.layoutSubtreeIfNeeded()
                    if let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                        let name = "switch-notice-\(appearance.rawValue)-\(expanded ? "expanded" : "collapsed").png"
                        try bitmap.representation(using: .png, properties: [:])?.write(to:
                            URL(fileURLWithPath: directory).appendingPathComponent(name))
                    }
                }
            }
        }
    }

    @MainActor
    func testLeadingMarksShareOneVisualSize() throws {
        func ink(_ mark: String) throws -> CGRect {
            let renderer = ImageRenderer(content: RowMark(mark: mark).foregroundColor(.black)
                .frame(width: FleetRowMetrics.markWidth))
            renderer.scale = 4
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh, maxX = -1, maxY = -1
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            XCTAssertGreaterThan(maxX, minX, mark)
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
                .applying(CGAffineTransform(scaleX: 0.25, y: 0.25))
        }
        let cross = try ink("×")
        let right = try ink("→"), down = try ink("↓")
        XCTAssertEqual(right.width, down.height, accuracy: 0.5, "→ must be as long as ↓")
        for mark in ["→", "↓", "?"] {
            let box = try ink(mark)
            XCTAssertEqual(box.midY, cross.midY, accuracy: 0.5, "\(mark) must share the × optical center")
        }
    }

    @MainActor
    func testMenuFitsNativePopoverInBothAppearances() async throws {
        let previousAppearance = NSApplication.shared.appearance
        defer { NSApplication.shared.appearance = previousAppearance }
        let anchor = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 100, height: 40),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let button = NSButton(frame: NSRect(x: 20, y: 10, width: 30, height: 20))
        anchor.contentView?.addSubview(button)
        anchor.orderFrontRegardless()
        defer { anchor.orderOut(nil) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            anchor.appearance = NSAppearance(named: appearance)
            let service = StatusService(session: URLSession(configuration: .ephemeral))
            let host = NSHostingController(rootView:
                AIFleetMenuView(openSettings: {}, openLogs: {}, screen: FleetMenuScreen(), agents: AgentSessionsService())
                    .environmentObject(service).environmentObject(AppSettings.shared)
                    .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
            host.sizingOptions = [.preferredContentSize]
            host.view.appearance = NSAppearance(named: appearance)
            let popover = NSPopover()
            popover.animates = false
            popover.appearance = NSAppearance(named: appearance)
            popover.contentViewController = host
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            defer { popover.performClose(nil) }
            for _ in 0..<30 {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(popover.isShown)
            XCTAssertEqual(host.view.fittingSize.width, FleetMenuLayout.width, accuracy: 1)
            XCTAssertGreaterThan(host.view.fittingSize.height, 250)
            if let directory = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"],
               let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                // Preview menu content without depending on screen-recording access or display geometry.
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: directory).appendingPathComponent("native-menu-\(appearance.rawValue).png"))
            }
            popover.performClose(nil)
        }
    }

    @MainActor
    func testArrowsCycleThroughTabsAndTheLastTabIsRemembered() {
        let saved = UserDefaults.standard.string(forKey: "menu.tab")
        defer { UserDefaults.standard.set(saved, forKey: "menu.tab") }
        let screen = FleetMenuScreen()
        screen.tab = .providers
        screen.step(-1)
        XCTAssertEqual(screen.tab, .processes, "← on the first tab wraps to the last")
        screen.step(1)
        XCTAssertEqual(screen.tab, .providers, "→ on the last tab wraps to the first")
        screen.step(1)
        XCTAssertEqual(FleetMenuScreen().tab, .agents)
    }

    @MainActor
    func testRowsFitContentAndScrollOnlyAfterReachingCap() {
        let rows = Rows()
        var measuredHeight: CGFloat = 0
        // Use observable content so the same open host reacts to additions/removals.
        let live = NSHostingController(rootView: LiveRows(rows: rows, onContentHeightChange: { measuredHeight = $0 }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 354, height: 340),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = live
        defer { window.contentViewController = nil }
        func settle() {
            for _ in 0..<10 {
                live.view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        settle()
        XCTAssertEqual(live.view.fittingSize.height, 184, accuracy: 1)
        XCTAssertEqual(measuredHeight, 184, accuracy: 1)
        rows.count = 12
        settle()
        XCTAssertEqual(live.view.fittingSize.height, 340, accuracy: 1)
        XCTAssertGreaterThan(measuredHeight, 340)
        rows.count = 4
        settle()
        XCTAssertEqual(live.view.fittingSize.height, 184, accuracy: 1)
        XCTAssertEqual(measuredHeight, 184, accuracy: 1)
    }
}

private final class SwitchNoticeState: ObservableObject {
    @Published var expanded = false
}

private struct LiveSwitchNotice: View {
    @ObservedObject var state: SwitchNoticeState
    var body: some View {
        CodexSwitchBlockedNotice(label: "Codex (α)", processIDs: [2158, 2184, 2902, 3457, 4331, 7834],
                                 isExpanded: $state.expanded)
            .padding(10).frame(width: 280)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

private final class Rows: ObservableObject {
    @Published var count = 4
}

private struct LiveRows: View {
    @ObservedObject var rows: Rows
    let onContentHeightChange: (CGFloat) -> Void
    var body: some View {
        MenuRowsViewport(maxHeight: 340, onContentHeightChange: onContentHeightChange) {
            VStack(spacing: 8) {
                ForEach(0..<rows.count, id: \.self) { _ in
                    Color.clear.frame(height: 40)
                }
            }
        }
        .frame(width: 354)
        .fixedSize(horizontal: false, vertical: true)
    }
}
