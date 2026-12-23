#if FLEET_PREVIEW
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A separate app for judging the Providers tab by hand. It shows invented accounts only, keeps
/// its settings and files in its own folder, and never starts the services of the real app:
/// no logins, provider profiles, agent sessions, network, notifications, updates or shortcuts.
@main
enum FleetPreviewMain {
    static let bundleID = "dev.ai-fleet.preview"

    @MainActor
    static func main() {
        guard Bundle.main.bundleIdentifier == bundleID else {
            FileHandle.standardError.write(Data("AI Fleet Preview runs only from its own app bundle.\n".utf8))
            exit(1)
        }
        // Whatever is addressed through the home folder lands beside the preview bundle.
        let home = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("home", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", home.path, 1)
        guard FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path == home.standardizedFileURL.path else {
            FileHandle.standardError.write(Data("AI Fleet Preview could not isolate its home folder.\n".utf8))
            exit(1)
        }
        let delegate = FleetPreviewDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}

@MainActor
final class FleetPreviewState: ObservableObject {
    static let shared = FleetPreviewState()

    enum Scenario: String, CaseIterable, Identifiable {
        case four, eight, all

        var id: String { rawValue }
        var title: String {
            switch self {
            case .four: return "4"
            case .eight: return "8"
            case .all: return "All"
            }
        }
        var accounts: [(name: String, links: [ProviderMenuFixture.Link])] {
            switch self {
            case .four: return ProviderMenuFixture.fourAccounts
            case .eight: return ProviderMenuFixture.eightAccounts
            case .all: return ProviderMenuFixture.stress
            }
        }
    }

    private let defaults = UserDefaults.standard
    @Published var scenario: Scenario {
        didSet { defaults.set(scenario.rawValue, forKey: "preview.scenario") }
    }
    /// Launch defaults moved by Switch, by scenario and provider. They exist only in the preview.
    @Published private(set) var launch: [String: [String: String]] {
        didSet { defaults.set(launch, forKey: "preview.launch") }
    }
    @Published private(set) var toast: String?
    private var toastID = UUID()
    /// The fold state of the open menu, for Reset and the self-check.
    weak var folds: AccountFoldState?

    private init() {
        scenario = Scenario(rawValue: defaults.string(forKey: "preview.scenario") ?? "") ?? .four
        launch = defaults.dictionary(forKey: "preview.launch") as? [String: [String: String]] ?? [:]
    }

    var connections: [MenuAccountConnection] {
        ProviderMenuFixture.rows(scenario.accounts, setup: scenario == .all ? [] : ["grok"],
                                 idPrefix: scenario.rawValue + "-", launch: launch[scenario.rawValue] ?? [:])
    }

    /// The same entries as the real provider menu. Only Switch does anything, and only to invented state.
    func actions(for entry: MenuAccountConnection) -> ActionMenu {
        let status = entry.status
        func inert(_ title: String) -> ActionMenu.Item {
            .init(title: title) { [weak self] in self?.show("Preview: \(title) changes nothing") }
        }
        var items: [ActionMenu.Item?] = []
        if !entry.account.email.isEmpty {
            items += [.init(title: entry.account.email, enabled: false) {}, nil]
        }
        guard !entry.isSetup else { return ActionMenu(items: items + [inert("Set up connection")]) }
        if status.authentication != .signedIn {
            items.append(inert("Sign in"))
        } else if MenuConnectionState(status: status).available {
            items.append(inert("Sign out"))
        } else {
            items += [inert("Sign in again"), inert("Sign out")]
        }
        if status.authentication == .signedIn, !entry.isCurrentAccount {
            items.append(.init(title: switchActionTitle(provider: status.name, badge: entry.account.badge)) { [weak self] in
                guard let self else { return }
                self.launch[self.scenario.rawValue, default: [:]][entry.connection.providerID] = entry.account.id
                self.show("Switched to \(status.name) (\(entry.account.badge))")
            })
        }
        return ActionMenu(items: items + [inert("Launch in Terminal"), inert("Remove…")])
    }

    func reset() {
        launch = [:]
        folds?.forget(except: [])
        show("Preview: saved folds and switches cleared")
    }

    func show(_ text: String) {
        let id = UUID()
        toastID = id
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if self?.toastID == id { self?.toast = nil }
        }
    }
}

struct FleetPreviewRoot: View {
    @ObservedObject var screen: FleetMenuScreen
    @ObservedObject var state: FleetPreviewState

    var body: some View {
        Group {
            // As in the real menu, content exists only while the panel is open.
            if screen.isOpen {
                FleetPreviewMenu(screen: screen, state: state)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The real tab bar, viewport and Providers list inside a copy of the menu's header and footer.
struct FleetPreviewMenu: View {
    @ObservedObject var screen: FleetMenuScreen
    @ObservedObject var state: FleetPreviewState
    @StateObject private var folds = AccountFoldState()

    static var tabBudget: CGFloat {
        max(160, (NSScreen.main?.visibleFrame.height ?? 800) * 0.8 - 120)
    }

    var body: some View {
        let connections = state.connections
        let summary = MonitoringSummary(rows: connections, monitoring: true)
        VStack(alignment: .leading, spacing: 0) {
            header
            MenuTabBar(screen: screen, tabs: [
                .init(tab: .providers, title: "Providers", count: "\(summary.measured)/\(summary.total)", attention: false),
                .init(tab: .agents, title: "Agents", count: "0", attention: false),
                .init(tab: .processes, title: "Processes", count: "0", attention: false),
            ]) {
                MenuRowsViewport(maxHeight: Self.tabBudget) {
                    if screen.tab == .providers {
                        ProviderAccountsList(connections: connections, hideSignedOut: false, folds: folds, openSettings: {})
                            .padding(.horizontal, 10)
                    } else {
                        Text("The preview shows the Providers tab only.")
                            .font(.system(size: 12))
                            .foregroundStyle(FleetPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                    }
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 8)
            HStack {
                Text("Preview · not the installed app")
                Spacer()
                Text("invented data")
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundColor(FleetPalette.muted)
            .padding(.horizontal, 16)
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(width: FleetMenuLayout.width)
        .onAppear { state.folds = folds }
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FleetPalette.value)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .fleetHelpCard(cornerRadius: 8)
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                    .padding(.bottom, 34)
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Circle().fill(FleetPalette.warning).frame(width: 7, height: 7)
            Text("Preview")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(FleetPalette.value)
            Spacer(minLength: 8)
            Picker("Accounts", selection: $state.scenario) {
                ForEach(FleetPreviewState.Scenario.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .focusable(false)
            .help("4 accounts, 8 accounts, or every provider with long names")
            HeaderIconButton(systemName: "arrow.counterclockwise", help: "Forget saved folds and switches") { state.reset() }
            HeaderIconButton(systemName: "xmark.circle", help: "Quit AI Fleet Preview (⌘Q)") {
                NSApplication.shared.terminate(nil)
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 16)
    }
}

@MainActor
final class FleetPreviewDelegate: NSObject, NSApplicationDelegate {
    private let state = FleetPreviewState.shared
    private let screen = FleetMenuScreen()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private lazy var hosting = NSHostingController(rootView: FleetPreviewRoot(screen: screen, state: state))
    private lazy var panel = FleetMenuPanel(content: hosting.view)
    private var sizeObservation: NSKeyValueObservation?
    private var monitors: [Any] = []
    private var lastOutsideDismissal = Date.distantPast
    private var selfChecking = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        if let button = statusItem.button {
            // The word beside the icon tells this item from the installed app's.
            button.image = FleetIcon.menuBarImage()
            button.imagePosition = .imageLeading
            button.title = "Preview"
            button.toolTip = "AI Fleet Preview: invented data"
            button.target = self
            button.action = #selector(toggle)
        }
        hosting.sizingOptions = [.preferredContentSize]
        sizeObservation = hosting.observe(\.preferredContentSize) { [weak self] _, _ in
            Task { @MainActor in self?.layoutPanel() }
        }
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--self-check"), arguments.count > index + 2 {
            selfChecking = true
            Task { await runSelfCheck(directory: URL(fileURLWithPath: arguments[index + 1]), phase: arguments[index + 2]) }
        } else {
            Task {
                await statusItemPlaced()
                showPanel()
            }
        }
    }

    /// macOS puts a new status item into the menu bar a moment after launch; the panel hangs below it.
    private func statusItemPlaced() async {
        for _ in 0..<60 {
            if let window = statusItem.button?.window, let screen = window.screen,
               window.frame.maxY > screen.visibleFrame.maxY - 1 { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !panel.isVisible { showPanel() }
        return false
    }

    @objc private func toggle() {
        if panel.isVisible {
            closePanel()
        } else if Date().timeIntervalSince(lastOutsideDismissal) >= 0.5 {
            showPanel()
        }
    }

    private func showPanel(activating: Bool = true) {
        if activating { NSApplication.shared.activate(ignoringOtherApps: true) }
        screen.isOpen = true
        layoutPanel()
        if activating { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        statusItem.button?.highlight(true)
        startMonitors()
    }

    private func closePanel() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        screen.isOpen = false
    }

    private func layoutPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window,
              let visibleFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        hosting.view.layoutSubtreeIfNeeded()
        var size = hosting.preferredContentSize
        if size.width < 1 || size.height < 1 { size = hosting.view.fittingSize }
        let top = NSRect(x: anchor.minX, y: min(anchor.minY, visibleFrame.maxY + FleetMenuPanel.gap),
                         width: anchor.width, height: anchor.height)
        panel.layout(contentSize: size, below: top, in: visibleFrame)
    }

    private var isMouseOverStatusButton: Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation)
    }

    private func dismissOnOutsideClick() {
        panel.handleOutsideClick { [weak self] in
            self?.lastOutsideDismissal = Date()
            self?.closePanel()
        }
    }

    private func startMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        // The self-check must not end because of a click somewhere else on the screen.
        guard !selfChecking else { return }
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: presses, handler: { [weak self] _ in
            guard let self, !self.isMouseOverStatusButton else { return }
            self.dismissOnOutsideClick()
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: presses.union(.keyDown), handler: { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                if event.keyCode == UInt16(kVK_Escape) { self.closePanel(); return nil }
                if plain, event.keyCode == UInt16(kVK_LeftArrow) { self.screen.step(-1); return nil }
                if plain, event.keyCode == UInt16(kVK_RightArrow) { self.screen.step(1); return nil }
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   event.charactersIgnoringModifiers == "q" { NSApplication.shared.terminate(nil); return nil }
            } else if event.window !== self.panel, !self.isMouseOverStatusButton {
                self.dismissOnOutsideClick()
            }
            return event
        }) { monitors.append(monitor) }
    }
}

// MARK: - Self-check: drives the open panel in this process and writes what it measured.

extension FleetPreviewDelegate {
    private func descendants<T: NSView>(of view: NSView, _ type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, type) }
    }

    private func pause(_ seconds: Double = 0.35) async {
        hosting.view.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        hosting.view.layoutSubtreeIfNeeded()
    }

    private func picture() -> NSBitmapImageRep? {
        let view = hosting.view
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                           clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
    }

    private func click(at point: NSPoint) {
        guard let press = mouse(.leftMouseDown, at: point), let release = mouse(.leftMouseUp, at: point) else { return }
        // AppKit controls can consume the matching up event inside mouseDown.
        NSApp.postEvent(release, atStart: true)
        NSApp.sendEvent(press)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(up)
        }
    }

    func runSelfCheck(directory: URL, phase: String) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var report: [String: Any] = [
            "phase": phase, "pid": Int(getpid()), "bundleID": Bundle.main.bundleIdentifier ?? "",
            "home": FileManager.default.homeDirectoryForCurrentUser.path,
            "foldsSavedAtLaunch": UserDefaults.standard.dictionary(forKey: AccountFoldState.key) ?? [:],
            "scenarioAtLaunch": state.scenario.rawValue,
        ]
        var steps: [[String: Any]] = []
        if phase == "run" {
            UserDefaults.standard.removeObject(forKey: AccountFoldState.key)
            state.reset()
            state.scenario = .eight
        }
        screen.tab = .providers
        await statusItemPlaced()
        showPanel(activating: false)
        await pause(0.9)

        func scroll() -> NSScrollView? { descendants(of: hosting.view, NSScrollView.self).first }
        func openAccounts() -> [String] {
            guard let folds = state.folds else { return [] }
            return menuProviderList(state.connections).accounts
                .filter { folds.isOpen($0.id, inUse: $0.inUse) }.map(\.account.name)
        }
        func record(_ name: String, _ extra: [String: Any] = [:]) {
            var step: [String: Any] = [
                "step": name, "panelHeight": Double(panel.frame.height),
                "panelTopBelowScreenTop": Double(((panel.screen ?? NSScreen.main)?.frame.maxY ?? 0) - panel.frame.maxY),
                "panelOnScreen": panel.screen.map { $0.frame.contains(panel.frame) } ?? false,
                "open": openAccounts(), "chosen": state.folds?.chosen ?? [:],
            ]
            if let scroll = scroll(), let document = scroll.documentView {
                step["viewport"] = Double(scroll.contentView.bounds.height)
                step["document"] = Double(document.frame.height)
                step["origin"] = Double(scroll.contentView.bounds.origin.y)
            }
            extra.forEach { step[$0.key] = $0.value }
            steps.append(step)
            if let png = picture()?.representation(using: .png, properties: [:]) {
                try? png.write(to: directory.appendingPathComponent("\(phase)-\(steps.count)-\(name).png"))
            }
        }
        func inList(x: CGFloat, fromTop y: CGFloat) -> NSPoint {
            guard let document = scroll()?.documentView else { return .zero }
            return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
        }
        func scrollTo(_ y: CGFloat) async {
            guard let scroll = scroll() else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            await pause()
        }

        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 0
        report["screenVisibleHeight"] = Double(visible)
        report["heightLimit"] = Double(visible * 0.8)
        report["tabBudget"] = Double(FleetPreviewMenu.tabBudget)
        record("open")

        if phase == "run" {
            // Points are taken again before every use: a fold resizes the panel under them.
            // Hover is left to a person: SwiftUI follows only the real pointer, which this check never moves.
            func accountRow() -> NSPoint { inList(x: 10 + 60, fromTop: 8) }

            // A real click on the first account row folds it, and a second one unfolds it.
            for name in ["click-folds-first", "click-unfolds-first"] {
                click(at: accountRow())
                await pause()
                record(name)
            }

            // The provider menu of a spare login, opened by a click on its name; its Switch is chosen.
            var menuTitles: [String] = []
            let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                               object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let menu = note.object as? NSMenu else { return }
                    menuTitles = menu.items.map(\.title)
                    RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                        if let index = menu.items.firstIndex(where: { $0.title.hasPrefix("Switch to") }) {
                            menu.performActionForItem(at: index)
                        }
                        menu.cancelTrackingWithoutAnimation()
                    }
                }
            }
            click(at: inList(x: 10 + AccountRowMetrics.indent + 34, fromTop: 30))
            NotificationCenter.default.removeObserver(token)
            await pause()
            record("switch-from-menu", [
                "menu": menuTitles, "toast": state.toast ?? "",
                "launchDefaults": state.launch[state.scenario.rawValue] ?? [:],
                "claudeArrowOn": state.connections.filter { $0.connection.providerID == "claude" && $0.isCurrentAccount }
                    .map(\.account.name),
            ])
            // A composited picture of the panel, if this Mac lets the caller record the screen.
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(panel.windowNumber),
                                 directory.appendingPathComponent("composited.png").path]
            try? capture.run()
            capture.waitUntilExit()
            report["compositedCaptureStatus"] = Int(capture.terminationStatus)
            state.reset()
            await pause()

            // Scrolling at the height limit, by the wheel.
            if let scroll = scroll(), let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                          wheel1: -180, wheel2: 0, wheel3: 0),
               let event = NSEvent(cgEvent: wheel) {
                scroll.scrollWheel(with: event)
                await pause(0.6)
                record("wheel")
            }

            // Unfolding and folding a spare account in the middle of a scrolled list.
            await scrollTo(150)
            record("middle")
            for name in ["middle-unfold-studio", "middle-fold-studio"] {
                state.folds?.toggle("eight-account-2", inUse: false)
                await pause()
                record(name)
            }

            // Folding the last open account while the list is scrolled to its end.
            if let scroll = scroll(), let document = scroll.documentView {
                await scrollTo(document.frame.height - scroll.contentView.bounds.height)
            }
            record("bottom")
            for name in ["bottom-fold-nimbus", "bottom-unfold-nimbus"] {
                state.folds?.toggle("eight-account-5", inUse: true)
                await pause()
                record(name)
            }

            // Two choices by hand for the restart phase: Work folded, Studio unfolded.
            await scrollTo(0)
            state.folds?.toggle("eight-account-1", inUse: true)
            state.folds?.toggle("eight-account-2", inUse: false)
            await pause()
            record("left-for-restart")
        }

        report["steps"] = steps
        report["foldsSavedAtExit"] = UserDefaults.standard.dictionary(forKey: AccountFoldState.key) ?? [:]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("\(phase).json"))
        }
        closePanel()
        UserDefaults.standard.synchronize()
        NSApplication.shared.terminate(nil)
    }
}
#endif
