import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class FleetMenuScreen: ObservableObject {
    /// Content exists only while the panel is open, so a closed menu runs no
    /// timers, animations or SwiftUI updates.
    @Published var isOpen = false
    /// The last tab is remembered across openings and restarts.
    @Published var tab: MenuTab = MenuTab(rawValue: UserDefaults.standard.string(forKey: "menu.tab") ?? "") ?? .providers {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "menu.tab") }
    }

    /// The visible height of the screen the menu is open on, which bounds the menu's height.
    @Published var visibleHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 800

    /// ← / → move between tabs and wrap around at the ends.
    func step(_ delta: Int) {
        let all = MenuTab.allCases
        guard let index = all.firstIndex(of: tab) else { return }
        tab = all[(index + delta + all.count) % all.count]
    }
}

enum MenuTab: String, CaseIterable {
    case providers, agents, processes
}

struct FleetMenuRoot: View {
    @ObservedObject var screen: FleetMenuScreen
    @ObservedObject var agents: AgentSessionsService
    let service: StatusService
    let openSettings: () -> Void
    let openLogs: () -> Void

    var body: some View {
        Group {
            if !screen.isOpen {
                Color.clear.frame(width: 1, height: 1)
            } else {
                AIFleetMenuView(openSettings: openSettings, openLogs: openLogs,
                                screen: screen, agents: agents)
                    .environmentObject(service)
                    .environmentObject(AppSettings.shared)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // The panel becomes key on open; no control should show a focus ring then.
        .modifier(NoFocusRing())
    }
}

private struct NoFocusRing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) { content.focusEffectDisabled() } else { content }
    }
}

/// Borderless menu window: no popover arrow and no open/close animation. On
/// macOS 26+ it uses the same glass as native menu-bar menus; older systems get
/// menu blur with a hairline outline.
final class FleetMenuPanel: NSPanel {
    static let cornerRadius: CGFloat = 12
    static let gap: CGFloat = 5
    static let screenMargin: CGFloat = 8

    let hostingView: NSView
    private var glassView: NSView?
    private var trackingActionMenu = false
    private var pendingOutsideDismissal: (() -> Void)?

    init(content: NSView) {
        hostingView = content
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]

        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            // The window shadow drew a dark edge around the glass, which supplies its own.
            hasShadow = false
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = Self.cornerRadius
            glass.contentView = content
            // Clips anything square behind the glass to the panel's own corners.
            let clip = NSView()
            clip.wantsLayer = true
            clip.layer?.cornerRadius = Self.cornerRadius
            clip.layer?.cornerCurve = .continuous
            clip.layer?.masksToBounds = true
            glass.autoresizingMask = [.width, .height]
            clip.addSubview(glass)
            glassView = glass
            contentView = clip
        } else {
            let effect = NSVisualEffectView()
            effect.material = .menu
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
            effect.addSubview(content)
            let outline = MenuPanelOutline()
            outline.autoresizingMask = [.width, .height]
            effect.addSubview(outline)
            contentView = effect
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func popUpActionMenu(_ menu: NSMenu, below frame: CGRect) {
        trackingActionMenu = true
        let selected: Bool
        if frame.isEmpty {
            selected = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } else {
            let y = hostingView.isFlipped ? frame.maxY + 3 : hostingView.bounds.height - frame.maxY - 3
            selected = menu.popUp(positioning: nil, at: NSPoint(x: frame.minX, y: y), in: hostingView)
        }
        trackingActionMenu = false
        let dismiss = pendingOutsideDismissal
        pendingOutsideDismissal = nil
        if !selected { dismiss?() }
    }

    func handleOutsideClick(dismiss: @escaping () -> Void) {
        if trackingActionMenu {
            // A native menu item can be outside the panel. Let tracking resolve the click first.
            pendingOutsideDismissal = dismiss
        } else {
            dismiss()
        }
    }

    func layout(contentSize: NSSize, below anchor: NSRect, in visibleFrame: NSRect) {
        setFrame(Self.frame(contentSize: contentSize, below: anchor, in: visibleFrame), display: true)
        // Glass lays out its content container lazily, so its bounds can lag behind the window.
        let bounds = contentView?.bounds ?? NSRect(origin: .zero, size: frame.size)
        glassView?.frame = bounds
        glassView?.layoutSubtreeIfNeeded()
        hostingView.frame = bounds
        invalidateShadow()
    }

    /// Centers the panel under the status item and keeps it inside the visible screen.
    static func frame(contentSize: NSSize, below anchor: NSRect, in visibleFrame: NSRect) -> NSRect {
        let width = min(contentSize.width, visibleFrame.width - 2 * screenMargin)
        let height = min(contentSize.height, anchor.minY - gap - visibleFrame.minY - screenMargin)
        var x = anchor.midX - width / 2
        x = min(max(x, visibleFrame.minX + screenMargin), visibleFrame.maxX - screenMargin - width)
        return NSRect(x: x.rounded(), y: (anchor.minY - gap - height).rounded(), width: width, height: height)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class MenuPanelOutline: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = FleetMenuPanel.cornerRadius
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        path.lineWidth = 1
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(white: dark ? 1 : 0, alpha: dark ? 0.18 : 0.12).setStroke()
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
    }
}

/// A click on a banner reaches the app twice: as the click and as a relaunch, because macOS
/// activates the app to deliver it. A relaunch shows the menu, a click on a session alert must
/// not, and the two arrive in either order. A relaunch therefore waits `grace` before showing
/// the menu, and shows nothing when a click came within `before` ahead of it or during the wait.
struct RelaunchGate {
    static let grace: TimeInterval = 0.3
    static let before: TimeInterval = 1
    private(set) var lastClick = Date.distantPast

    mutating func clicked(at time: Date = Date()) { lastClick = time }

    /// Whether the relaunch seen at `time` belongs to a banner click known so far.
    func isClick(relaunchAt time: Date) -> Bool {
        lastClick.timeIntervalSince(time) >= -Self.before
    }
}

@MainActor
final class StatusBarController: NSObject {
    private var relaunchGate = RelaunchGate()
    private var pendingRelaunch: DispatchWorkItem?
    private let statusItem = NSStatusBar.system.statusItem(withLength: 18)
    private var attentionObservation: AnyCancellable?
    private var agentNotificationObservation: AnyCancellable?
    private let hostingController: NSHostingController<FleetMenuRoot>
    private let panel: FleetMenuPanel
    private var previousApp: NSRunningApplication?
    private let openSettings: (NSRect?) -> Void
    private let openLogs: (NSRect?) -> Void
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var lastOutsideDismissal = Date.distantPast
    private let screen = FleetMenuScreen()
    private let agents: AgentSessionsService

    init(
        service: StatusService,
        agents: AgentSessionsService,
        openSettings: @escaping (NSRect?) -> Void,
        openLogs: @escaping (NSRect?) -> Void
    ) {
        self.agents = agents
        self.openSettings = openSettings
        self.openLogs = openLogs
        // The root view is built before `self` exists; its actions resolve through this box.
        var actions: (settings: () -> Void, logs: () -> Void) = ({}, {})
        hostingController = NSHostingController(rootView: FleetMenuRoot(
            screen: screen,
            agents: agents,
            service: service,
            openSettings: { actions.settings() },
            openLogs: { actions.logs() }
        ))
        hostingController.sizingOptions = [.preferredContentSize]
        panel = FleetMenuPanel(content: hostingController.view)
        super.init()

        actions = (
            settings: { [weak self] in self?.openWindowFromMenu(openSettings) },
            logs: { [weak self] in self?.openWindowFromMenu(openLogs) }
        )

        if let button = statusItem.button {
            button.image = FleetIcon.menuBarImage()
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.toolTip = "AI Fleet (\(AppSettings.shared.hotkey.displayString))"
            button.target = self
            button.action = #selector(statusItemClicked)
        }

        let changes = [service.objectWillChange, AccountStore.shared.objectWillChange,
                       CodexMonitoringStore.shared.objectWillChange, ProviderLaunchStore.shared.objectWillChange,
                       AppSettings.shared.objectWillChange]
        attentionObservation = Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(25), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateAttention(service: service) }
        updateAttention(service: service)

        agents.onAlertsRetired = { [weak service] sessionIDs in
            service?.removeAgentNotifications(sessionIDs: sessionIDs)
        }
        agents.onOrphanPrune = { activeSessionIDs in
            NotificationService.shared.pruneOrphanedAgentNotifications(activeSessionIDs: activeSessionIDs)
        }
        var wasAgentNotificationsEnabled = AppSettings.shared.agentNotificationsEnabled
        agentNotificationObservation = AppSettings.shared.$agentNotificationsEnabled
            .removeDuplicates()
            .sink { [weak self, weak service] enabled in
                self?.agents.setNotificationsEnabled(enabled) { alert in
                    service?.sendAgentNotification(alert)
                }
                if !enabled && wasAgentNotificationsEnabled {
                    NotificationService.shared.removeAllAgentNotifications()
                }
                wasAgentNotificationsEnabled = enabled
            }

        sizeObservation = hostingController.observe(\.preferredContentSize) { [weak self] _, _ in
            Task { @MainActor in self?.layoutPanel() }
        }
    }

    private func updateAttention(service: StatusService) {
        let rows = menuProviderRows(accounts: AccountStore.shared.accounts,
            enabled: AppSettings.shared.isEnabled, global: service.status(for:),
            statusForConnection: service.status(for:), codex: CodexMonitoringStore.shared)
        let notes = fleetStatusNotes(connections: rows, accounts: AccountStore.shared,
            codexProfiles: CodexMonitoringStore.shared, providerLaunch: ProviderLaunchStore.shared)
        let severity = MenuStatusNote.attention(in: notes)
        guard let button = statusItem.button else { return }
        statusItem.length = severity == nil ? 18 : 30
        button.imagePosition = severity == nil ? .imageOnly : .imageLeading
        button.attributedTitle = NSAttributedString(string: severity == nil ? "" : "!", attributes: [
            .foregroundColor: severity == .error ? NSColor(FleetPalette.danger) : NSColor(FleetPalette.warning),
            .font: NSFont.systemFont(ofSize: 12, weight: .bold)
        ])
        button.toolTip = "AI Fleet (\(AppSettings.shared.hotkey.displayString))" +
            (severity == nil ? "" : " — Status needs attention")
        button.setAccessibilityLabel(severity == nil ? "AI Fleet" : "AI Fleet: status needs attention")
    }

    func togglePopover() {
        if panel.isVisible {
            closePanel(restoringFocus: true)
        } else {
            showPanel()
        }
    }

    @objc private func statusItemClicked() {
        // A press on the icon can reach the outside-click monitor before the
        // button action; that press already closed the menu, so don't reopen it.
        if !panel.isVisible, Date().timeIntervalSince(lastOutsideDismissal) < 0.5 {
            return
        }
        togglePopover()
    }

    private func showPanel() {
        guard statusItem.button != nil else {
            return
        }
        StatusService.shared.refresh()

        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == getpid() ? nil : frontmost
        // Activate so the panel becomes key and its buttons receive clicks.
        NSApplication.shared.activate(ignoringOtherApps: true)
        screen.isOpen = true
        layoutPanel()
        panel.makeKeyAndOrderFront(nil)
        statusItem.button?.highlight(true)
        startClickMonitor()
        agents.start()
    }

    private func layoutPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else {
            return
        }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        // The screen that shows the status item, which is not always the one with the key window.
        let display = buttonWindow.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
        guard let visibleFrame = display?.visibleFrame else {
            return
        }
        if screen.visibleHeight != visibleFrame.height { screen.visibleHeight = visibleFrame.height }
        hostingController.view.layoutSubtreeIfNeeded()
        var size = hostingController.preferredContentSize
        if size.width < 1 || size.height < 1 {
            size = hostingController.view.fittingSize
        }
        // The menu bar may be hidden; never anchor above the visible area.
        let top = NSRect(x: anchor.minX, y: min(anchor.minY, visibleFrame.maxY + FleetMenuPanel.gap), width: anchor.width, height: anchor.height)
        panel.layout(contentSize: size, below: top, in: visibleFrame)
    }

    func showPopoverIfNeeded() {
        if !panel.isVisible {
            showPanel()
        }
    }

    func closePopoverIfNeeded() {
        if panel.isVisible {
            closePanel()
        }
    }

    /// Launching the running app again (Finder, Spotlight, `open`) shows the menu, unless the
    /// relaunch is only how macOS delivered a banner click.
    func handleRelaunch() {
        let seen = Date()
        guard !relaunchGate.isClick(relaunchAt: seen) else { return }
        pendingRelaunch?.cancel()
        let show = DispatchWorkItem { [weak self] in
            guard let self, !self.relaunchGate.isClick(relaunchAt: seen) else { return }
            self.showPopoverIfNeeded()
        }
        pendingRelaunch = show
        DispatchQueue.main.asyncAfter(deadline: .now() + RelaunchGate.grace, execute: show)
    }

    func handleNotification(_ action: FleetNotificationAction) {
        relaunchGate.clicked()
        pendingRelaunch?.cancel()
        pendingRelaunch = nil
        switch action {
        case .openSession(let sessionID):
            openAgentSession(sessionID)
        case .providers:
            screen.tab = .providers
            showPopoverIfNeeded()
        case .accounts:
            SettingsNavigation.shared.tab = "accounts"
            openWindowFromMenu(openSettings)
        case .menu:
            showPopoverIfNeeded()
        }
    }

    private func openAgentSession(_ sessionID: String) {
        agents.jumpFromNotification(sessionID) { [weak self] error, windowID in
            guard let self else { return }
            if error == nil {
                // Close first: the panel hands focus back as it closes, which must not undo the reveal.
                self.closePopoverIfNeeded()
                // Only a notification click may change Spaces; a row click in the panel never does.
                if let windowID, !WindowReveal.reveal(windowID: windowID) {
                    self.agents.reportRevealFailure()
                    self.screen.tab = .agents
                    self.showPopoverIfNeeded()
                }
            } else {
                self.screen.tab = .agents
                self.showPopoverIfNeeded()
            }
        }
    }

    func stopAgentMonitoring() {
        agents.setNotificationsEnabled(false)
        agents.stop()
    }

    /// Esc and the toggle hand focus back to the app that had it; an outside click already moved
    /// focus, and companion windows take it themselves.
    private func closePanel(restoringFocus: Bool = false) {
        guard panel.isVisible else {
            return
        }
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        stopClickMonitor()
        agents.stop()
        screen.isOpen = false
        if restoringFocus, let previousApp, !previousApp.isTerminated {
            if #available(macOS 14.0, *) { previousApp.activate() } else { previousApp.activate(options: .activateIgnoringOtherApps) }
        }
        previousApp = nil
    }

    private func startClickMonitor() {
        stopClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            guard let self, AppSettings.shared.menuClosesOnOutsideClick,
                  NSApplication.shared.modalWindow == nil, !self.isMouseOverStatusButton else { return }
            self.dismissOnOutsideClick()
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self else {
                return event
            }

            if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape), NSApplication.shared.modalWindow == nil {
                self.closePanel(restoringFocus: true)
                return nil
            }

            if event.type == .keyDown, NSApplication.shared.modalWindow == nil, event.window === self.panel,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               [UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow)].contains(event.keyCode) {
                self.screen.step(event.keyCode == UInt16(kVK_LeftArrow) ? -1 : 1)
                return nil
            }

            if event.type == .keyDown, NSApplication.shared.modalWindow == nil,
               event.window === self.panel || event.window == nil,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                switch event.charactersIgnoringModifiers {
                case "r":
                    StatusService.shared.refreshAll()
                    return nil
                case ",":
                    self.openWindowFromMenu(self.openSettings)
                    return nil
                case "l":
                    self.openWindowFromMenu(self.openLogs)
                    return nil
                case "q":
                    NSApplication.shared.terminate(nil)
                    return nil
                default:
                    break
                }
            }

            if event.type.isMouseDown,
               AppSettings.shared.menuClosesOnOutsideClick,
               NSApplication.shared.modalWindow == nil,
               event.window !== self.panel,
               !self.isMouseOverStatusButton,
               !self.isEventInsideCompanionWindow(event) {
                self.dismissOnOutsideClick()
            }

            return event
        }
    }

    private func stopClickMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }

        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func openWindowFromMenu(_ open: @escaping (NSRect?) -> Void) {
        let anchorFrame = panel.frame
        closePanel()
        DispatchQueue.main.async {
            open(anchorFrame)
        }
    }

    private func dismissOnOutsideClick() {
        panel.handleOutsideClick { [weak self] in
            guard let self else { return }
            self.lastOutsideDismissal = Date()
            self.closePanel()
        }
    }

    /// Screen-space check: status-item clicks may arrive with a window the
    /// monitors cannot match, so compare the pointer with the button frame.
    private var isMouseOverStatusButton: Bool {
        guard let button = statusItem.button, let window = button.window else {
            return false
        }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func isEventInsideCompanionWindow(_ event: NSEvent) -> Bool {
        guard let identifier = event.window?.identifier?.rawValue else {
            return false
        }
        return identifier == "ai-fleet-settings"
    }
}

private extension NSEvent.EventType {
    var isMouseDown: Bool {
        self == .leftMouseDown || self == .rightMouseDown || self == .otherMouseDown
    }
}
