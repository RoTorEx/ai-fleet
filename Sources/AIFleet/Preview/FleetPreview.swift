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
        // The preview's own MCP server: it reads what this preview saved in its own folder and can
        // only ask this preview, whose bundle ID names the signal. It never reaches the installed app.
        if CommandLine.arguments.dropFirst().first == FleetMCP.option { FleetMCP.run() }
        // The command as a program runs it, with the invented accounts this preview saved:
        // `--cli-trial <provider> <badge>`. It can only ask this preview, like the real command asks the app.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--cli-trial"), arguments.count > index + 2 {
            let snapshot = FleetSnapshot.read(home: home)
            let provider = arguments[index + 1]
            let rows = (snapshot?.rows ?? []).filter { $0.connection.providerID == provider && !$0.isSetup }
            guard let account = FleetCLI.resolveAccount(arguments[index + 2], in: rows.map(\.account), allowEmail: false) else {
                FileHandle.standardError.write(Data("No clear match in the preview.\n".utf8))
                exit(1)
            }
            let origin = SwitchOrigin.ofThisProcess()
            print("origin: \(origin)")
            guard case .program(let program) = origin else { print("typed in the person's own shell: would switch at once"); exit(0) }
            let result = FleetCLI.requestSwitch(account, providerID: provider, name: rows.first?.status.name ?? provider,
                                                program: program, snapshot: snapshot, home: home) {
                FleetMCP.wait(for: $0, home: home)
            }
            print(result.text)
            exit(result.code)
        }
        PreviewUpdateTrial.home = home
        PreviewUpdateTrial.failIfBroken()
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

    // MARK: Switch requests through MCP, with invented accounts

    private var switchRequests: SwitchRequestCenter?
    private var snapshotTimer: Timer?
    /// For a trial without a person: the answer to give ("switch" or "decline") and where to
    /// save a picture of the confirmation window. Only the preview can answer for anybody.
    var trial: (answer: String, directory: URL)?

    /// Saves what the Providers tab shows, as the real app does, and shows the real confirmation
    /// window for requests of the preview's MCP server. A confirmed Switch moves invented state only.
    func startSwitchRequests() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        saveSnapshot(home: home)
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSnapshot(home: home) }
        }
        let center = SwitchRequestCenter(home: home, asksCommand: { AgentSwitchGate.shared.asks }, target: { [weak self] request in
            guard let self, let row = self.connections.first(where: {
                $0.account.id == request.accountID && $0.connection.providerID == request.provider && !$0.isSetup
            }) else { return nil }
            let current = self.connections.first { $0.connection.providerID == request.provider && $0.isCurrentAccount }
            return .init(account: row.account, providerName: row.status.name, current: current?.account)
        }, confirm: { [weak self] prompt in
            self?.answerForTrial()
            return await SwitchConfirmationAlert.ask(prompt)
        }, perform: { [weak self] target, request, requester in
            guard let self else { return "The preview has closed." }
            self.launch[self.scenario.rawValue, default: [:]][request.provider] = target.account.id
            SwitchLog.append(SwitchRecord(at: Date(), provider: request.provider,
                from: target.current.map(SwitchRecord.Party.init), to: .init(target.account), source: request.via,
                outcome: .switched, detail: nil, requester: requester), home: home)
            self.saveSnapshot(home: home)
            self.show("Switched to \(target.providerName) (\(target.account.badge))")
            return nil
        })
        center.start()
        switchRequests = center
    }

    private var savedRows: [String] = []

    private func saveSnapshot(home: URL) {
        let rows = connections
        let key = rows.map { "\($0.id) \($0.isCurrentAccount)" }
        let snapshot = FleetSnapshot.read(home: home)
        guard key != savedRows || snapshot?.isLive != true else { return }
        savedRows = key
        try? FleetSnapshot(connections: rows, globals: [:]).write(home: home)
    }

    /// In a trial, pictures the confirmation window once it is up and presses the chosen button.
    private func answerForTrial() {
        guard let trial else { return }
        let timer = Timer(timeInterval: 1.5, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, let content = window.contentView else { return }
                func buttons(_ view: NSView) -> [NSButton] {
                    ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
                }
                // The window is drawn from its layers: a view bitmap leaves out the text and the
                // buttons of an alert. The frame view also carries the window's own background.
                let frame = content.superview ?? content
                frame.layoutSubtreeIfNeeded()
                let scale = window.backingScaleFactor
                let size = frame.bounds.size
                if let layer = frame.layer,
                   let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                           bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    context.scaleBy(x: scale, y: scale)
                    context.setFillColor(NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB)?.cgColor
                        ?? CGColor(gray: 0.93, alpha: 1))
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                    }
                    context.fill(CGRect(origin: .zero, size: size))
                    if layer.isGeometryFlipped || frame.isFlipped {
                        context.translateBy(x: 0, y: size.height)
                        context.scaleBy(x: 1, y: -1)
                    }
                    layer.render(in: context)
                    if let image = context.makeImage() {
                        try? FileManager.default.createDirectory(at: trial.directory, withIntermediateDirectories: true)
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                            .write(to: trial.directory.appendingPathComponent("confirmation-\(trial.answer).png"))
                    }
                }
                // The window as the screen shows it, when this Mac lets the caller record it. No sound.
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                                     trial.directory.appendingPathComponent("confirmation-\(trial.answer)-screen.png").path]
                try? capture.run()
                capture.waitUntilExit()
                // What the window says, read from its own text fields.
                func texts(_ view: NSView) -> [String] {
                    ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
                }
                try? FileManager.default.createDirectory(at: trial.directory, withIntermediateDirectories: true)
                try? Data(texts(frame).filter { !$0.isEmpty }.joined(separator: "\n---\n").utf8)
                    .write(to: trial.directory.appendingPathComponent("confirmation-text.txt"))
                try? Data("window \(Int(window.frame.width))x\(Int(window.frame.height)) level \(window.level.rawValue) key \(window.isKeyWindow) default button: \(window.defaultButtonCell?.title ?? "none") focus: \((window.firstResponder as? NSButton)?.title ?? String(describing: type(of: window.firstResponder as Any)))".utf8)
                    .write(to: trial.directory.appendingPathComponent("confirmation-window.txt"))
                let titles = buttons(content).map(\.title)
                try? Data(titles.joined(separator: "\n").utf8)
                    .write(to: trial.directory.appendingPathComponent("confirmation-buttons.txt"))
                let wanted = trial.answer == "switch" ? "Switch" : "Don’t Switch"
                buttons(content).first { $0.title == wanted }?.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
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
                MenuRowsViewport {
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
        .menuHeightLimit(FleetMenuLayout.heightLimit(visibleHeight: screen.visibleHeight))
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

/// A trial of updating, switched on by `PreviewUpdateTrial` in the bundle's Info.plist so that a
/// plain `open` starts it: the preview shows nothing, notes its starts and quits in its own home,
/// and treats one login renewal as sent but not saved, which a clean quit saves.
enum PreviewUpdateTrial {
    static var home = URL(fileURLWithPath: NSTemporaryDirectory())
    private static func flag(_ key: String) -> Bool { Bundle.main.object(forInfoDictionaryKey: key) as? Bool == true }
    static var isOn: Bool { flag("PreviewUpdateTrial") }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    private static var folder: URL { home.appendingPathComponent("update-trial", isDirectory: true) }

    static func note(_ text: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        let line = Data("\(stamp) \(text)\n".utf8)
        let log = folder.appendingPathComponent("log.txt")
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile(); handle.write(line); try? handle.close()
        } else {
            try? line.write(to: log)
        }
    }

    /// A version that fails to start, for the installer's way back.
    static func failIfBroken() {
        guard flag("PreviewFailsAtStart") else { return }
        note("failed at start \(version)")
        exit(1)
    }

    static func started() {
        let counter = folder.appendingPathComponent("launches.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let launches = (Int((try? String(contentsOf: counter, encoding: .utf8)) ?? "") ?? 0) + 1
        try? String(launches).write(to: counter, atomically: true, encoding: .utf8)
        let renewal = (try? String(contentsOf: folder.appendingPathComponent("renewal.txt"), encoding: .utf8)) ?? "none"
        note("found on disk: launch counter \(launches - 1), renewal \"\(renewal)\"")
        try? "sent by \(version), not saved".write(to: folder.appendingPathComponent("renewal.txt"), atomically: true, encoding: .utf8)
        note("started \(version) as process \(getpid()), launch \(launches) of this home")
        // A stand-in for the session engine: a helper inside the bundle that macOS lists as a
        // second application with this bundle's identifier and that never reads Apple events.
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/preview-helper")
        if FileManager.default.isExecutableFile(atPath: helper.path) {
            let process = Process()
            process.executableURL = helper
            process.arguments = [String(getpid())]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { note("helper inside the bundle runs as process \(process.processIdentifier)") }
        }
    }

    /// What a clean quit waits for.
    static func finish() async {
        guard isOn else { return note("quit \(version)") }
        note("quit began \(version): saving the renewal that was sent")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        try? "saved by \(version)".write(to: folder.appendingPathComponent("renewal.txt"), atomically: true, encoding: .utf8)
        note("quit finished \(version): renewal saved")
    }
}

@MainActor
final class FleetPreviewDelegate: NSObject, NSApplicationDelegate {
    private let quitGate = QuitGate()

    /// The same quit gate as the app: stop, let what was sent be saved, then answer.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitGate.shouldTerminate(stop: {}, finish: { await PreviewUpdateTrial.finish() },
                                 reply: { sender.reply(toApplicationShouldTerminate: $0) })
    }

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
        if Bundle.main.object(forInfoDictionaryKey: TermSignalQuit.bundleKey) as? Bool == true {
            TermSignalQuit.install {
                if PreviewUpdateTrial.isOn { PreviewUpdateTrial.note("TERM received by \(PreviewUpdateTrial.version)") }
                TermSignalQuit.quitClosingOpenQuestions()
            }
        }
        if PreviewUpdateTrial.isOn {
            statusItem.isVisible = false
            PreviewUpdateTrial.started()
            return
        }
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
        // Only the preview can be started with the question already turned off, to try that case.
        if arguments.contains("--trial-do-not-ask") { AgentSwitchGate.shared.asks = false }
        if let index = arguments.firstIndex(of: "--settings-trial"), arguments.count > index + 1 {
            // The real Settings view in a window, pictured as the screen shows it, then the preview quits.
            let directory = URL(fileURLWithPath: arguments[index + 1])
            let hosting = NSHostingController(rootView: SettingsView().frame(width: 520, height: 640))
            let window = NSWindow(contentViewController: hosting)
            window.title = "AI Fleet Preview Settings"
            window.styleMask = [.titled, .closable]
            window.center()
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), directory.appendingPathComponent("settings.png").path]
                try? capture.run()
                capture.waitUntilExit()
                NSApplication.shared.terminate(nil)
            }
            return
        }
        if let index = arguments.firstIndex(of: "--mcp-trial"), arguments.count > index + 2 {
            // A trial of Switch requests: no panel, only the confirmation window when a request comes.
            // "wait" presses nothing, so the request runs out of time.
            if arguments[index + 2] != "wait" {
                state.trial = (arguments[index + 2], URL(fileURLWithPath: arguments[index + 1]))
            }
            state.startSwitchRequests()
            return
        }
        state.startSwitchRequests()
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
        if screen.visibleHeight != visibleFrame.height { screen.visibleHeight = visibleFrame.height }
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
        report["heightLimit"] = Double(FleetMenuLayout.heightLimit(visibleHeight: visible))
        record("open")

        if phase == "limit" {
            // The menu grows to 90% of the screen and only then scrolls; one control opens or folds all.
            func wheel(_ name: String) async {
                guard let scroll = scroll(), let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                                 wheel1: -160, wheel2: 0, wheel3: 0),
                      let event = NSEvent(cgEvent: wheel) else { return }
                scroll.scrollWheel(with: event)
                await pause(0.5)
                record(name, ["hasScroller": scroll.hasVerticalScroller])
            }
            func setAll(_ open: Bool, _ name: String) async {
                let ids = menuProviderList(state.connections).accounts.map(\.id)
                state.folds?.setAll(ids, open: open)
                await pause(0.5)
                record(name, ["hasScroller": scroll()?.hasVerticalScroller ?? false])
            }
            for scenario in [FleetPreviewState.Scenario.four, .eight, .all] {
                state.scenario = scenario
                await pause(0.5)
                await setAll(false, "\(scenario.rawValue)-all-collapsed")
                await wheel("\(scenario.rawValue)-all-collapsed-wheel")
                // One account unfolded by a real click on its row.
                click(at: inList(x: 10 + 60, fromTop: AccountRowMetrics.foldAllHeight + AccountRowMetrics.accountSpacing + 8))
                await pause(0.5)
                record("\(scenario.rawValue)-first-unfolded-by-click", ["hasScroller": scroll()?.hasVerticalScroller ?? false])
                await setAll(true, "\(scenario.rawValue)-all-expanded")
                await wheel("\(scenario.rawValue)-all-expanded-wheel")
                await scrollTo(0)
            }
            // The control itself, by a real click: all are open, so it folds them all.
            if let document = scroll()?.documentView {
                click(at: document.convert(NSPoint(x: document.bounds.width - 30,
                                                   y: document.isFlipped ? 6 : document.bounds.height - 6), to: nil))
                await pause(0.5)
                record("control-clicked-collapses-all", ["hasScroller": scroll()?.hasVerticalScroller ?? false])
            }
        }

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
