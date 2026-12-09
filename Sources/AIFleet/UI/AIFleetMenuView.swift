import AppKit
import SwiftUI

struct AIFleetMenuView: View {
    let openSettings: () -> Void
    let openLogs: () -> Void
    @ObservedObject var screen: FleetMenuScreen
    @ObservedObject var agents: AgentSessionsService

    @EnvironmentObject var service: StatusService
    @EnvironmentObject var settings: AppSettings
    @State private var isLegendShown = false
    @State private var openingIntegration = false
    @State private var integrationError: String?
    @State private var optionsFrame: CGRect = .zero
    // Keep the most recent count in the tab strip even when another tab is selected.
    @StateObject private var processes = CodexProcessesService()
    @ObservedObject private var accounts = AccountStore.shared
    @ObservedObject private var codexProfiles = CodexMonitoringStore.shared
    @ObservedObject private var providerLaunch = ProviderLaunchStore.shared
    @ObservedObject private var vendorUpdates = VendorUpdateStore.shared

    private var connections: [MenuAccountConnection] {
        menuProviderRows(accounts: accounts.accounts, enabled: settings.isEnabled,
            global: service.status(for:), statusForConnection: service.status(for:), codex: codexProfiles)
    }

    var body: some View {
        let connections = self.connections
        let monitoringSummary = MonitoringSummary(rows: connections, monitoring: service.isMonitoring)
        let notes = fleetStatusNotes(connections: connections, accounts: accounts,
                                     codexProfiles: codexProfiles, providerLaunch: providerLaunch)
        VStack(alignment: .leading, spacing: 0) {
            header(connections: connections, attention: attentionColor(notes))

            // Bookmark tabs: the active tab and its page are one shape.
            MenuTabBar(screen: screen, tabs: [
                .init(tab: .providers, title: "Providers",
                      count: "\(monitoringSummary.measured)/\(monitoringSummary.total)", attention: false),
                .init(tab: .agents, title: "Agents", count: "\(agents.sessions.count)",
                      attention: !agents.isStale && agents.sessions.contains(where: \.needsYou)),
                .init(tab: .processes, title: "Processes",
                      count: processes.processes.isEmpty && processes.refreshing ? nil : "\(processes.processes.count)",
                      attention: false),
            ]) {
                // Only the active tab's content scrolls, once the menu reaches 80% of the screen.
                MenuRowsViewport(maxHeight: tabBudget) {
                    switch screen.tab {
                    case .providers:
                        providerRows(connections).padding(.horizontal, 10)
                    case .agents:
                        MenuAgentsSection(service: agents)
                    case .processes:
                        CodexProcessesView(service: processes).padding(.horizontal, 8)
                    }
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 8)

            footer(connections)
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(width: FleetMenuLayout.width)
        .onAppear {
            if screen.tab == .processes { processes.start() }
            else { processes.refresh() }
        }
        .onChange(of: screen.tab) { tab in
            if tab == .processes { processes.start() }
            else { processes.stopMonitoring() }
        }
        .onDisappear { processes.stopMonitoring() }
        .overlay(alignment: .topLeading) {
            if isLegendShown {
                VStack(alignment: .leading, spacing: 9) {
                    if !notes.isEmpty {
                        StatusNotesSection(notes: notes)
                        Rectangle().fill(FleetPalette.divider).frame(height: 1)
                    }
                    LegendSection()
                }
                    .frame(maxWidth: 330, alignment: .leading)
                    .padding(12)
                    .fleetHelpCard(cornerRadius: 10)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    .padding(.horizontal, 10)
                    .padding(.top, 38)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The menu may grow to 80% of the screen's visible height; past that only the
    /// active tab scrolls. Header, tabs and footer always stay whole.
    private var tabBudget: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        // Header, tab bar, footer, dividers and paddings around the content.
        let chrome: CGFloat = 120
        return max(160, screenHeight * 0.8 - chrome)
    }

    private func providerRows(_ connections: [MenuAccountConnection]) -> some View {
        let rows = menuRowsAvailableFirst(connections, hideSignedOut: settings.hideSignedOutAccounts)
        let lowestID = lowestCurrentQuotaConnectionID(in: connections)
        return VStack(alignment: .leading, spacing: 10) {
            if rows.isEmpty && !connections.isEmpty {
                Text("Signed-out accounts are hidden.")
                    .font(.system(size: 12))
                    .foregroundStyle(FleetPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            ForEach(rows) { entry in
                ProviderLimitRow(entry: entry, mark: menuConnectionMark(entry, lowestID: lowestID), openSettings: openSettings)
            }
        }
    }

    /// ⓘ glows vermilion for errors and amber for warnings; info-only notes keep it still.
    private func attentionColor(_ notes: [MenuStatusNote]) -> Color? {
        switch MenuStatusNote.attention(in: notes) {
        case .error: return FleetPalette.danger
        case .warning: return FleetPalette.warning
        default: return nil
        }
    }

    private func header(connections: [MenuAccountConnection], attention: Color?) -> some View {
        let operationStatus = self.operationStatus
        let monitoringColor = service.isMonitoring ? FleetPalette.ready : FleetPalette.faint
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Circle()
                    .fill(operationStatus.failed ? FleetPalette.warning : monitoringColor)
                    .frame(width: 7, height: 7)
                Text(operationStatus.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(operationStatus.failed ? FleetPalette.warning : FleetPalette.value)
                    .lineLimit(1)
                InfoIndicator(attention: attention, highlighted: isLegendShown)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                    .onHover { isLegendShown = $0 }
                    .accessibilityLabel(attention == nil ? "Legend" : "Status needs attention")
                Spacer(minLength: 8)
                HeaderIconButton(systemName: "arrow.clockwise", help: "Refresh (⌘R)", spinning: isRefreshing) {
                    refresh()
                }
                optionsMenu(connections)
            }
            if let detail = operationStatus.detail {
                HStack(spacing: 8) {
                    Text(detail).font(.system(size: 11))
                        .foregroundColor(operationStatus.failed ? FleetPalette.warning : FleetPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if codexProfiles.authenticatingID != nil || accounts.codexSigningIn
                        || accounts.signingInProviderID != nil || providerLaunch.signingIn != nil {
                        Button("Cancel") {
                            if codexProfiles.authenticatingID != nil { codexProfiles.cancelAuthentication() }
                            else if accounts.codexSigningIn { accounts.cancelCodexSignIn() }
                            else if accounts.signingInProviderID != nil { accounts.cancelProviderSignIn() }
                            else { providerLaunch.cancelSignIn() }
                        }
                        .buttonStyle(.link).font(.system(size: 11))
                    }
                }
                .padding(.leading, 14)
            }
            if let updateLine = vendorUpdateLine {
                Text(updateLine.text)
                    .font(.system(size: 11))
                    .foregroundStyle(updateLine.error ? FleetPalette.warning : FleetPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 14)
            }
            if let integrationError {
                Text(integrationError)
                    .font(.system(size: 11))
                    .foregroundStyle(FleetPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 16)
    }

    private var visibleUpdates: [VendorUpdate] { vendorUpdates.visible(enabled: settings.isEnabled) }

    private func optionsMenu(_ connections: [MenuAccountConnection]) -> some View {
        let updates = visibleUpdates
        return HeaderIconButton(systemName: "ellipsis.circle",
                                help: updates.isEmpty ? "Options" : "Options · CLI updates available") { showOptions(connections) }
            // A new provider CLI version marks the options button until it is installed.
            .overlay(alignment: .topTrailing) {
                if !updates.isEmpty {
                    Circle().fill(FleetPalette.update).frame(width: 5, height: 5).offset(x: -2, y: 3)
                        .allowsHitTesting(false)
                }
            }
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { optionsFrame = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { optionsFrame = $0 }
            })
    }

    private func showOptions(_ connections: [MenuAccountConnection]) {
        let antigravity = connections.first { $0.status.providerID == AntigravityProfile.providerID && $0.isCurrentCLI == true }
        let menu = optionsActions(antigravity: antigravity, updates: visibleUpdates)
        withExtendedLifetime(menu) { menu.popUp(below: optionsFrame) }
    }

    func optionsActions(antigravity: MenuAccountConnection? = nil, updates: [VendorUpdate] = []) -> ActionMenu {
        let integrations = FleetIntegrations.Integration.allCases.map { integration in
            ActionMenu.Item(title: integration.rawValue, enabled: integration.executable != nil) {
                openIntegration(integration)
            }
        }
        var items: [ActionMenu.Item?] = [
            .init(title: "Integrations", enabled: !openingIntegration, children: integrations) {},
            .init(title: "Logs", action: openLogs),
            .init(title: "Settings…", shortcut: ",", action: openSettings),
            .init(title: "Quit", shortcut: "q") { NSApplication.shared.terminate(nil) }
        ]
        if !updates.isEmpty {
            let store = VendorUpdateStore.shared
            var children = updates.map { update in
                ActionMenu.Item(title: store.title(for: update), enabled: !store.isPending(update)) { store.install([update]) }
            }
            let open = updates.filter { !store.isPending($0) }
            if updates.count > 1 {
                children.append(.init(title: "Update All", enabled: !open.isEmpty) { store.install(open) })
            }
            items.insert(.init(title: "CLI Updates (\(updates.count))", children: children) {}, at: 0)
        }
        // The native login is what plain `agy` already opens, so only a separate Fleet profile
        // chosen with Switch earns a launch item here.
        if let antigravity, !antigravity.account.badge.isEmpty, !antigravity.connection.isNativeDefault {
            items.insert(.init(title: "Launch Antigravity (\(antigravity.account.badge)) in Terminal",
                enabled: antigravity.status.authentication == .signedIn && !providerLaunch.busy) {
                    Task { await providerLaunch.launchInTerminal(accountID: antigravity.account.id, connection: antigravity.connection) }
                }, at: 0)
        }
        return ActionMenu(items: items)
    }

    private func openIntegration(_ integration: FleetIntegrations.Integration) {
        openingIntegration = true
        integrationError = nil
        Task {
            defer { openingIntegration = false }
            do {
                try await FleetIntegrations.shared.open(integration)
            } catch {
                integrationError = error.localizedDescription
            }
        }
    }

    private func footer(_ connections: [MenuAccountConnection]) -> some View {
        HStack {
            Text("Last refresh: \(lastUpdateText(connections))")
            Spacer()
            Text(versionText)
        }
        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        .foregroundColor(FleetPalette.muted)
        .padding(.horizontal, 16)
    }

    private var isRefreshing: Bool { service.isManualRefresh }

    private func refresh() {
        service.refreshAll()
        vendorUpdates.checkIfStale()
    }

    private var vendorUpdateLine: (text: String, error: Bool)? { vendorUpdates.statusLine }

    private var operationStatus: MenuOperationStatus {
        let active = codexProfiles.profiles.first { $0.id == codexProfiles.authenticatingID }
        let badge = accounts.accounts.first { $0.id == active?.accountID }?.badge
        let signing: String?
        if let badge {
            let verb = codexProfiles.authenticationAction == .logout ? "Signing out" : "Signing in"
            signing = "\(verb) Codex (\(badge))…"
        } else if let provider = service.signingOutProvider {
            signing = "Signing out \(ProviderCatalog.definition(for: provider)?.name ?? provider)…"
        } else if let provider = accounts.signingInProviderID {
            signing = "Signing in \(ProviderCatalog.definition(for: provider)?.name ?? provider)…"
        } else if let pending = providerLaunch.signingIn {
            let name = ProviderCatalog.definition(for: pending.providerID)?.name ?? pending.providerID
            let badge = accounts.accounts.first { $0.id == pending.accountID }?.badge
            signing = "Signing in \(name)\(badge.map { " (\($0))" } ?? "")…"
        } else {
            signing = accounts.codexSigningIn ? "Signing in Codex…" : nil
        }
        let status = MenuOperationStatus.resolve(update: .idle, refreshing: false,
                                                 signingIn: signing, monitoring: service.isMonitoring)
        // Sign-in progress belongs on the detail line; the header title stays Active/Paused.
        guard signing != nil else { return status }
        return MenuOperationStatus(title: service.isMonitoring ? "Active" : "Paused", detail: status.title)
    }

    private func lastUpdateText(_ connections: [MenuAccountConnection]) -> String {
        guard let updated = connections.compactMap({ $0.status.lastUpdated }).max() else {
            return "—"
        }
        return updated.formatted(date: .omitted, time: .standard)
    }

    private var versionText: String {
        guard let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String else {
            return "development build"
        }
        return "v\(version)"
    }
}

struct MenuRowsViewport<Content: View>: View {
    let maxHeight: CGFloat
    let content: Content
    let onContentHeightChange: ((CGFloat) -> Void)?
    @State private var contentHeight: CGFloat = 1

    init(maxHeight: CGFloat, onContentHeightChange: ((CGFloat) -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
        self.onContentHeightChange = onContentHeightChange
    }

    var body: some View {
        let scrolls = contentHeight > maxHeight
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, scrolls ? 14 : 0)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: MenuRowsHeightKey.self, value: geometry.size.height)
                })
                .background(OverlayScrollers())
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(scrolls ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 22)
            }
        }
        .frame(height: min(maxHeight, contentHeight))
        .onPreferenceChange(MenuRowsHeightKey.self) { height in
            contentHeight = max(1, height)
            onContentHeightChange?(height)
        }
    }
}

/// Terminal-style scrolling: the scroller slides in while scrolling and fades out,
/// even when System Settings asks for always-visible (legacy) scroll bars, whose
/// opaque track would cover the glass.
private struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> OverlayScrollersView { OverlayScrollersView() }
    func updateNSView(_ view: OverlayScrollersView, context: Context) { view.apply() }
}

private final class OverlayScrollersView: NSView {
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
        guard observer == nil, window != nil else { return }
        // The scroll view resets its style when the system preference changes.
        observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.apply() }
        }
    }

    func apply() {
        guard let scrollView = enclosingScrollView else { return }
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = false
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

/// The shared block look of menu rows (agents, processes).
private struct FleetCard: ViewModifier {
    let hovering: Bool
    let accent: Color?

    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(hovering ? 0.12 : 0.075), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(accent?.opacity(0.45) ?? Color.primary.opacity(0.08)))
    }
}

/// Shows a popover after the pointer rests on the view and hides it when it leaves.
private struct HoverPopover<Popover: View>: ViewModifier {
    let enabled: Bool
    let popover: () -> Popover
    @State private var hovering = false
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                guard inside else { shown = false; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if hovering && enabled { shown = true }
                }
            }
            .popover(isPresented: $shown, arrowEdge: .leading) { popover() }
    }
}

extension View {
    func fleetHelpCard(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(.regularMaterial, in: shape).overlay(shape.strokeBorder(FleetPalette.border))
    }

    func fleetCard(hovering: Bool, accent: Color? = nil) -> some View {
        modifier(FleetCard(hovering: hovering, accent: accent))
    }

    func hoverPopover<Popover: View>(enabled: Bool = true, @ViewBuilder _ popover: @escaping () -> Popover) -> some View {
        modifier(HoverPopover(enabled: enabled, popover: popover))
    }
}

enum FleetMenuLayout {
    static let width: CGFloat = 354
}

/// Tabs look like bookmarks sticking out of one page: the active tab and the
/// content below share a single filled shape; the others stay flat text.
/// Tabs split the full width; an amber dot flags agents waiting for the user.
struct MenuTabBar<Content: View>: View {
    struct Item {
        let tab: MenuTab
        let title: String
        let count: String?
        let attention: Bool
    }
    @ObservedObject var screen: FleetMenuScreen
    let tabs: [Item]
    let content: Content

    init(screen: FleetMenuScreen, tabs: [Item], @ViewBuilder content: () -> Content) {
        self.screen = screen
        self.tabs = tabs
        self.content = content()
    }

    var body: some View {
        let index = tabs.firstIndex { $0.tab == screen.tab } ?? 0
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.tab) { item in
                    tab(item, active: item.tab == screen.tab)
                }
            }
            .frame(height: BookmarkPage.tabHeight)
            content
        }
        .background(BookmarkPage(index: index, count: tabs.count).fill(FleetPalette.page))
    }

    private func tab(_ item: Item, active: Bool) -> some View {
        Button { screen.tab = item.tab } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // One weight for every state: a heavier active title would shift the row.
                Text(item.title).font(.system(size: 13, weight: .semibold))
                    .foregroundColor(active ? FleetPalette.value : FleetPalette.muted)
                if let count = item.count {
                    Text(count).font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(FleetPalette.muted.opacity(active ? 1 : 0.75))
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.attention {
                    Circle().fill(FleetPalette.warning).frame(width: 6, height: 6).offset(x: 7, y: -1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.title) (← →)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// One outline for the active tab and its page, so they read as a single sheet.
struct BookmarkPage: Shape {
    static let tabHeight: CGFloat = 28
    let index: Int
    let count: Int

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 9
        let width = rect.width / CGFloat(max(count, 1))
        let tab = CGRect(x: rect.minX + width * CGFloat(index), y: rect.minY, width: width, height: Self.tabHeight + radius)
        let page = CGRect(x: rect.minX, y: rect.minY + Self.tabHeight, width: rect.width, height: rect.height - Self.tabHeight)
        var path = Path(roundedRect: page, cornerRadius: radius, style: .continuous)
        path.addPath(Path(roundedRect: tab, cornerRadius: radius, style: .continuous))
        // Square the page corner the tab grows out of at either edge.
        if index == 0 {
            path.addRect(CGRect(x: page.minX, y: page.minY, width: radius, height: radius))
        }
        if index == count - 1 {
            path.addRect(CGRect(x: page.maxX - radius, y: page.minY, width: radius, height: radius))
        }
        return path
    }
}

private struct MenuRowsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Every context uses the same mark font. The provider-name metrics own layout;
/// the arrow can extend visually without changing a row's height or baseline.
struct RowMark: View {
    let mark: String

    var body: some View {
        Text("×")
            .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium))
            .hidden()
            .overlay {
                Text(mark == "→" ? "↓" : mark)
                    .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium, design: .monospaced))
                    .rotationEffect(.degrees(mark == "→" ? -90 : 0))
                    .offset(y: mark == "→" ? FleetRowMetrics.nameFontSize * 0.07 : 0)
                    .fixedSize()
            }
    }
}

enum FleetRowMetrics {
    static let nameFontSize: CGFloat = 12
    static let markWidth: CGFloat = 14
    static let markSpacing: CGFloat = 5
    static let quotaFont = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let quotaLabelWidth: CGFloat = 80
    static let quotaValueWidth: CGFloat = 32
    static let quotaColumnSpacing: CGFloat = 7
    static let resetInset: CGFloat = 4
    static let resetColumnLeading = detailIndent + quotaLabelWidth + quotaValueWidth + 2 * quotaColumnSpacing + resetInset
    /// Wide enough for `↻ 12 Nov 10:58` and the `6d 23h 59m 59s` countdown.
    static let resetWidth: CGFloat = 112
    static let quotaLineSpacing: CGFloat = 3
    /// Quota rows sit a little inside the provider name, like a nested list.
    static let detailIndent: CGFloat = markWidth + markSpacing + 10
}

struct MenuStatusNote: Hashable {
    enum Severity { case info, warning, error }
    let label: String
    let text: String
    let severity: Severity
}

struct InfoIndicator: View {
    let attention: Color?
    let highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let attention, !reduceMotion {
            InfoPulse(color: NSColor(attention)).fixedSize()
        } else {
            Image(systemName: attention == nil ? "info.circle" : "exclamationmark.circle")
                .font(.system(size: 12, weight: attention == nil ? .regular : .semibold))
                .foregroundColor(attention ?? (highlighted ? FleetPalette.value : FleetPalette.muted))
        }
    }
}

/// The glow runs as a Core Animation layer animation: a SwiftUI repeatForever
/// animation re-renders the whole menu every frame (measured ~80% CPU vs ~0.1%).
private struct InfoPulse: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "Status details")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        view.wantsLayer = true
        view.layer?.shadowOffset = .zero
        view.layer?.shadowRadius = 3
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.35
        opacity.toValue = 1
        let glow = CABasicAnimation(keyPath: "shadowOpacity")
        glow.fromValue = 0
        glow.toValue = 0.9
        let pulse = CAAnimationGroup()
        pulse.animations = [opacity, glow]
        pulse.duration = 1.1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer?.add(pulse, forKey: "pulse")
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.contentTintColor = color
        view.layer?.shadowColor = color.cgColor
    }
}

struct StatusNotesSection: View {
    let notes: [MenuStatusNote]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Status")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(FleetPalette.label)
            ForEach(notes, id: \.self) { note in
                (Text(note.label + "  ").fontWeight(.semibold) + Text(note.text))
                    .font(.system(size: 10.5))
                    .foregroundColor(note.severity == .error ? FleetPalette.danger
                        : note.severity == .warning ? FleetPalette.warning : FleetPalette.value)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ProviderLimitRow: View {
    let entry: MenuAccountConnection
    let mark: String
    let openSettings: () -> Void
    @ObservedObject private var accounts = AccountStore.shared
    @ObservedObject private var service = StatusService.shared
    @ObservedObject private var codexProfiles = CodexMonitoringStore.shared
    @ObservedObject private var providerLaunch = ProviderLaunchStore.shared
    @ObservedObject private var vendorUpdates = VendorUpdateStore.shared
    @State private var isNameHovered = false
    @State private var nameFrame: CGRect = .zero
    private var status: ProviderStatus { entry.status }
    private var presentation: MenuConnectionState { MenuConnectionState(status: status) }
    private var showsResetCredits: Bool {
        !entry.isSetup && !entry.account.badge.isEmpty && status.authentication == .signedIn
    }
    private var color: Color { presentation.available ? rowColor(for: status) : FleetPalette.muted }
    private var markAccessibility: String {
        switch mark {
        case "↓": return "current account, lowest remaining quota"
        case "→": return "current account"
        case "": return "connected"
        case "×": return "sign in required"
        default: return "unavailable"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: FleetRowMetrics.markSpacing) {
                RowMark(mark: mark)
                    .foregroundColor(color)
                    .frame(width: FleetRowMetrics.markWidth, alignment: .center)
                    .accessibilityLabel(markAccessibility)
                Button(action: showActions) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(status.name)
                            .font(.system(size: FleetRowMetrics.nameFontSize, weight: .medium))
                        Text("(\(entry.accountScope))")
                            .font(.system(size: 10, weight: .medium))
                        if let update = providerUpdates.first {
                            updateMark(update)
                        }
                    }
                    .foregroundColor(color)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    // Hover highlight shows the name is clickable.
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(isNameHovered ? 0.1 : 0))
                    )
                    .contentShape(Rectangle())
                    .background(GeometryReader { geometry in
                        Color.clear
                            .onAppear { nameFrame = geometry.frame(in: .global) }
                            .onChange(of: geometry.frame(in: .global)) { nameFrame = $0 }
                    })
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.horizontal, -4)
                .onHover { isNameHovered = $0 }
                .accessibilityLabel("\(status.name) (\(entry.accountScope)) actions")
                .accessibilityHint(Text(subscription))
                Spacer(minLength: 0)
            }
            .modifier(ResetCreditHeader(credits: status.resetCredits, showsCredits: showsResetCredits))
            if !status.limitWindows.isEmpty {
                VStack(alignment: .leading, spacing: FleetRowMetrics.quotaLineSpacing) {
                    ForEach(status.limitWindows) { window in
                        if status.providerID == AntigravityProfile.providerID, window.quotaGroup == nil {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(window.label).font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(color).lineLimit(1)
                                LimitWindowLine(window: window, status: status, isActive: status.hasCurrentQuotaMeasurement || status.isBrieflyRateLimited, showsLabel: false)
                            }
                        } else {
                            LimitWindowLine(window: window, status: status, isActive: status.hasCurrentQuotaMeasurement || status.isBrieflyRateLimited)
                        }
                    }
                }
                .padding(.leading, FleetRowMetrics.detailIndent)
            } else {
                Text(presentation.detail)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(color).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, FleetRowMetrics.detailIndent)
            }
        }
    }

    /// Email and plan for this connection, shown at the top of its actions menu.
    private var subscription: String {
        entry.account.tooltip(for: entry.connection, status: status)
            .split(separator: "\n").joined(separator: " · ")
    }

    private var identityLines: [String] {
        let email = status.account?.email ?? entry.account.email
        var lines = email.isEmpty ? [] : [email]
        if let plan = status.account?.planLabel { lines.append("(\(plan))") }
        return lines
    }

    private var actionsBusy: Bool {
        providerLaunch.busy || service.signingOutProvider != nil || accounts.codexSigningIn
            || accounts.signingInProviderID != nil || codexProfiles.authenticatingID != nil
    }

    /// The native menu acts on the provider and account from this row.
    private func showActions() {
        let menu = accountActions()
        withExtendedLifetime(menu) { menu.popUp(below: nameFrame) }
    }

    private var providerUpdates: [VendorUpdate] { vendorUpdates.updates(for: status.providerID) }

    /// A quiet arrow for an available CLI update; a clock while it waits for sessions.
    @ViewBuilder private func updateMark(_ update: VendorUpdate) -> some View {
        if let sessions = vendorUpdates.waitingSessions(for: status.providerID) {
            Image(systemName: "clock")
                .font(.system(size: 9, weight: .regular))
                .foregroundColor(FleetPalette.faint)
                .help(sessions > 0
                      ? "\(update.providerName) \(update.versions) installs after \(sessions) running session\(sessions == 1 ? "" : "s") end."
                      : "\(update.providerName) \(update.versions) is queued.")
                .accessibilityLabel("Update waiting for sessions")
        } else {
            Image(systemName: "arrow.up")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(FleetPalette.update)
                .help("\(update.providerName) \(update.versions) is available. Click the name to update.")
                .accessibilityLabel("Update available")
        }
    }

    func accountActions() -> ActionMenu {
        let busy = actionsBusy
        var items: [ActionMenu.Item?] = identityLines.map { ActionMenu.Item(title: $0, enabled: false) {} }
        if !items.isEmpty { items.append(nil) }
        // One update serves every account: they all run the same installed CLI.
        let updates = providerUpdates
        if !updates.isEmpty {
            for update in updates {
                items.append(.init(title: vendorUpdates.title(for: update), enabled: !vendorUpdates.isPending(update)) {
                    vendorUpdates.install([update])
                })
            }
            items.append(nil)
        }
        if entry.isSetup {
            items.append(.init(title: "Set up connection", enabled: !busy) {
                SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
            })
        } else if status.providerID == GLMCodingPlan.providerID {
            items.append(.init(title: "Set API key…", enabled: !busy) {
                SettingsNavigation.shared.editCodingPlan(for: entry.account.id); openSettings()
            })
            if status.lastUpdated != nil {
                items.append(.init(title: "Remove API key", enabled: !busy) {
                    providerLaunch.signOut(entry.account, providerID: status.providerID)
                })
            }
        } else if entry.usesAccountLogin {
            let profile = codexProfiles.profile(for: entry.account)
            if let profile, status.authentication == .signedIn {
                items.append(.init(title: "Sign out", enabled: !busy && !codexProfiles.refreshing) {
                    codexProfiles.signOut(profile)
                })
            } else {
                items.append(.init(title: "Sign in", enabled: !busy && !codexProfiles.refreshing) {
                    if entry.account.badge.isEmpty {
                        SettingsNavigation.shared.addAccount(for: "codex"); openSettings()
                    } else { codexProfiles.signIn(codexProfiles.ensureProfile(for: entry.account)) }
                })
            }
            if profile != nil && entry.canSwitch {
                items.append(.init(title: switchActionTitle(provider: status.name, badge: entry.account.badge), enabled: !busy && !codexProfiles.refreshing) {
                    codexProfiles.switchAccount(entry.account, confirmTerminalSetup: confirmTerminalSwitchSetup)
                })
            }
        } else {
            let signOutFailed = service.signOutFailedProvider == status.providerID
                && service.globalAccountIDs[status.providerID] == entry.account.id
            if status.providerID == AntigravityProfile.providerID {
                if status.authentication == .signedIn {
                    items.append(.init(title: "Sign out", enabled: !busy) {
                        providerLaunch.signOut(entry.account, providerID: status.providerID)
                    })
                } else {
                    items.append(.init(title: "Sign in with Google", enabled: !busy) {
                        if entry.account.badge.isEmpty {
                            SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
                        } else { providerLaunch.signIn(entry.account, providerID: status.providerID) }
                    })
                }
            } else if entry.isSelected || signOutFailed {
                items.append(.init(title: "Sign out", enabled: !busy) {
                    providerLaunch.signOut(entry.account, providerID: status.providerID)
                })
            } else {
                items.append(.init(title: "Sign in", enabled: !busy) {
                    providerLaunch.signIn(entry.account, providerID: status.providerID)
                })
            }
            if ProviderTerminalLaunch.switchProviders.contains(status.providerID) && entry.canSwitch
                && (status.providerID != AntigravityProfile.providerID || status.authentication == .signedIn) {
                items.append(.init(title: switchActionTitle(provider: status.name, badge: entry.account.badge), enabled: !busy) {
                    if entry.account.badge.isEmpty {
                        SettingsNavigation.shared.addAccount(for: status.providerID); openSettings()
                    } else {
                        providerLaunch.switchAccount(entry.account, providerID: status.providerID,
                            global: service.status(for: status.providerID), observed: status, confirmTerminalSetup: confirmTerminalSwitchSetup)
                    }
                })
            }
        }
        if !entry.isSetup {
            if AccountTerminalLaunch.supports(status.providerID) {
                let canLaunch = !busy && status.authentication == .signedIn && !SwitchCoordinator.shared.active.contains(status.providerID)
                    && (entry.usesAccountLogin || (try? providerLaunch.terminalProfile(for: entry.account, providerID: status.providerID)) != nil)
                items.append(.init(title: "Launch in Terminal", enabled: canLaunch) {
                    Task { await providerLaunch.launchInTerminal(accountID: entry.account.id, connection: entry.connection) }
                })
            }
            items.append(.init(title: "Remove…", enabled: !busy && !codexProfiles.refreshing && !SwitchCoordinator.shared.active.contains(status.providerID)) {
                if confirmProviderRemoval(status.name, badge: entry.account.badge) { removeConnection() }
            })
        }
        return ActionMenu(items: items)
    }

    private func removeConnection() {
        guard !actionsBusy, !SwitchCoordinator.shared.active.contains(status.providerID),
              let account = accounts.accounts.first(where: { $0.id == entry.account.id }),
              account.connection(for: status.providerID)?.id == entry.connection.id else { return }
        if status.providerID == "codex" {
            guard codexProfiles.forgetAccount(account) else { return }
        } else {
            do { try providerLaunch.forgetProvider(status.providerID, accountID: account.id) }
            catch { return }
        }
        accounts.detach(status.providerID, from: account.id)
        service.refresh()
    }
}

@MainActor
func confirmTerminalSwitchSetup() -> Bool {
    let alert = NSAlert()
    alert.messageText = "Terminals are not following Switch yet"
    alert.informativeText = """
        AI Fleet never changes PATH or your shell files. Add this line to your zsh configuration, \
        then open a new terminal. Terminals pick up later switches at their next prompt.

        \(ShellLaunchEnvironment.sourceLine)

        Switch is saved either way; Launch in Terminal works without this line.
        """
    alert.addButton(withTitle: "Switch")
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor
func confirmProviderRemoval(_ provider: String, badge: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Remove \(provider) (\(badge)) from this account?"
    alert.informativeText = "AI Fleet removes this provider link. Credentials, history and running sessions stay on this Mac."
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Remove").hasDestructiveAction = true
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    return alert.runModal() == .alertSecondButtonReturn
}

/// A small native menu built from closures, opened at the pointer.
@MainActor
final class ActionMenu: NSObject {
    struct Item {
        let title: String
        var enabled = true
        var shortcut = ""
        var children: [Item]? = nil
        let action: () -> Void
    }

    private let items: [Item?]
    private let fontSize: CGFloat?
    private var actions: [() -> Void] = []
    private var selectedAction: (() -> Void)?

    init(items: [Item?], fontSize: CGFloat? = nil) {
        self.items = items
        self.fontSize = fontSize
    }

    /// Opens below `frame` (SwiftUI global coordinates of the menu panel), so another
    /// click on the same name lands outside the menu and simply closes it.
    func popUp(below frame: CGRect) {
        let menu = makeMenu()
        let app = NSApplication.shared
        if let panel = app.currentEvent?.window as? FleetMenuPanel ?? app.keyWindow as? FleetMenuPanel {
            panel.popUpActionMenu(menu, below: frame)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        // Actions that open another window run after AppKit finishes menu tracking.
        let action = selectedAction
        selectedAction = nil
        action?()
    }

    func makeMenu() -> NSMenu {
        actions.removeAll()
        return makeMenu(items)
    }

    private func makeMenu(_ entries: [Item?]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let fontSize { menu.font = .menuFont(ofSize: fontSize) }
        for item in entries {
            guard let item else {
                menu.addItem(.separator())
                continue
            }
            let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: item.shortcut)
            if let children = item.children {
                menuItem.submenu = makeMenu(children.map(Optional.some))
            } else {
                menuItem.action = #selector(run(_:))
                menuItem.target = self
                menuItem.tag = actions.count
                actions.append(item.action)
            }
            menuItem.isEnabled = item.enabled
            menu.addItem(menuItem)
        }
        return menu
    }

    @objc private func run(_ sender: NSMenuItem) {
        selectedAction = actions[sender.tag]
    }
}

struct QuotaResetLabel: View {
    let resetAt: Date?
    var now: Date = .now
    var calendar: Calendar = .autoupdatingCurrent
    var blocked = false
    var fixedWidth: CGFloat? = nil
    @State private var hovered = false

    var body: some View {
        let state = QuotaResetState(resetAt: resetAt, now: now)
        let date = blocked ? "-" : state.dateLabel(now: now, calendar: calendar)
        let canCountDown: Bool = {
            if case .upcoming = state { return !blocked }
            return false
        }()
        let showsCountdown = hovered && canCountDown
        Text(date)
        .opacity(showsCountdown ? 0 : 1)
        .frame(width: fixedWidth, alignment: .leading)
        .overlay(alignment: .leading) {
            if showsCountdown {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("⏱ " + QuotaResetState(resetAt: resetAt, now: context.date).text(now: context.date))
                        .fixedSize()
                }
            }
        }
        .font(FleetRowMetrics.quotaFont)
        .lineLimit(1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date)
    }
}

/// "≈157M": whole millions or billions with one decimal under ten; an estimate needs no more.
func estimatedTokensText(_ tokens: Int) -> String {
    let value = Double(max(0, tokens))
    for (scale, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where value >= scale {
        let scaled = value / scale
        return "≈" + (scaled < 10 ? String(format: "%.1f", scaled) : String(format: "%.0f", scaled)) + unit
    }
    return "≈\(Int(value))"
}

struct LimitWindowLine: View {
    let window: ProviderLimitWindow
    let status: ProviderStatus
    var isActive = true
    var showsLabel = true
    @State private var valueHovered = false
    private var grouped: Bool { window.quotaGroup != nil }
    private var menuLabel: String { grouped ? AntigravityUsage.compactMenuLabel(window.label) : window.label }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FleetRowMetrics.quotaColumnSpacing) {
            // Fixed columns keep periods, values and reset dates aligned across providers.
            labelText
                .foregroundColor(windowColor)
                .lineLimit(1)
                .minimumScaleFactor(grouped ? 0.85 : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: FleetRowMetrics.quotaLabelWidth, alignment: .leading)
                .help(grouped ? menuLabel : "")

            // Hovering swaps the percentage for the estimated tokens left in place, like the reset
            // countdown: the estimate is an overlay, so the columns never move.
            let estimate = blockingWindow == nil ? window.estimatedTokensLeft.map(estimatedTokensText) : nil
            let showsEstimate = valueHovered && estimate != nil
            Text(windowValueText)
                .font(FleetRowMetrics.quotaFont)
                .foregroundColor(windowColor)
                .lineLimit(1)
                .fixedSize()
                .opacity(showsEstimate ? 0 : 1)
                .frame(width: FleetRowMetrics.quotaValueWidth, alignment: .trailing)
                .overlay(alignment: .trailing) {
                    if showsEstimate, let estimate {
                        Text(estimate)
                            .font(FleetRowMetrics.quotaFont)
                            .foregroundColor(windowColor)
                            .fixedSize()
                    }
                }
                .contentShape(Rectangle())
                .onHover { valueHovered = $0 }
                .transaction { $0.animation = nil }
                .help(estimate.map { "\($0) tokens left (estimate from this Mac's usage)" } ?? "")

            QuotaResetLabel(resetAt: window.resetAt, blocked: blockingWindow != nil, fixedWidth: FleetRowMetrics.resetWidth)
                .foregroundColor(resetColor)
                .padding(.leading, FleetRowMetrics.resetInset)

            Spacer(minLength: 0)
        }
    }

    /// A qualifier such as "(Fable)" stays smaller than the period it narrows.
    private var labelText: Text {
        guard showsLabel else { return Text("") }
        let label = menuLabel
        guard let split = label.range(of: " (") else { return Text(label).font(FleetRowMetrics.quotaFont) }
        return Text(label[..<split.lowerBound]).font(FleetRowMetrics.quotaFont)
            + Text(label[split.lowerBound...]).font(.system(size: 9, weight: .medium, design: .monospaced))
    }

    private var blockingWindow: ProviderLimitWindow? {
        status.blockingWindow(for: window)
    }

    private var windowValueText: String {
        if blockingWindow != nil {
            return "-"
        }
        return formattedNumber(window.remainingPercent.rounded(.toNearestOrAwayFromZero), fractionDigits: 0) + "%"
    }

    private var resetColor: Color {
        if !isActive { return FleetPalette.muted }
        return blockingWindow == nil ? FleetPalette.muted : FleetPalette.faint
    }

    private var windowColor: Color {
        if !isActive { return FleetPalette.muted }
        if blockingWindow != nil {
            return FleetPalette.faint
        }
        if window.remainingPercent <= 10 {
            return FleetPalette.danger
        }
        if window.remainingPercent <= 25 {
            return FleetPalette.warning
        }
        return FleetPalette.value
    }
}

/// Grouped legend: one titled row per topic, aligned in a shared column.
struct LegendSection: View {
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                title("Monitoring")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 9) {
                        dot(FleetPalette.ready, "Active")
                        dot(FleetPalette.faint, "Paused")
                        dot(FleetPalette.warning, "Error")
                    }
                    Text("1/6 — current limits / saved accounts")
                        .foregroundColor(FleetPalette.muted)
                }
            }
            GridRow {
                title("Quota")
                HStack(spacing: 4) {
                    Text(">25%").foregroundColor(FleetPalette.value)
                    Text("·").foregroundColor(FleetPalette.muted)
                    Text("≤25% low").foregroundColor(FleetPalette.warning)
                    Text("·").foregroundColor(FleetPalette.muted)
                    Text("≤10% critical").foregroundColor(FleetPalette.danger)
                }
            }
            GridRow {
                title("Marks")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 9) {
                        legendMark("→", "current account")
                        legendMark("↓", "current · lowest")
                    }
                    HStack(spacing: 9) {
                        legendMark("×", "sign in")
                        legendMark("?", "unavailable")
                    }
                }
            }
            GridRow {
                title("Reset")
                VStack(alignment: .leading, spacing: 3) {
                    Text("↻ next reset · hover for the time left")
                    HStack(spacing: 9) {
                        legendKey("—", "not reported")
                        legendKey("due", "updates on next check")
                    }
                }
                .foregroundColor(FleetPalette.value)
            }
            GridRow {
                title("Keys")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 9) { legendKey("⌘R", "refresh"); legendKey("⌘,", "settings") }
                    HStack(spacing: 9) { legendKey("← →", "tabs"); legendKey("Click", "jump to agent"); legendKey("Esc", "close") }
                }
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }

    private func legendMark(_ mark: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            RowMark(mark: mark).frame(width: FleetRowMetrics.markWidth)
            Text(label)
        }
        .foregroundColor(FleetPalette.value)
    }

    private func legendKey(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key).foregroundColor(FleetPalette.value)
            Text(label).foregroundColor(FleetPalette.muted)
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(FleetPalette.label)
            .gridColumnAlignment(.leading)
    }

    private func dot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).foregroundColor(FleetPalette.value)
        }
    }
}

struct MenuIconButton<Icon: View>: View {
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.10 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { isHovered = $0 }
    }
}

struct HeaderIconButton: View {
    let systemName: String
    let help: String
    var spinning = false
    let action: () -> Void

    var body: some View {
        MenuIconButton(width: 22, height: 22, action: action) { icon }
            .help(help)
            .accessibilityLabel(help)
    }

    @ViewBuilder private var icon: some View {
        let image = headerSymbol(systemName)
        if #available(macOS 15.0, *) {
            image.symbolEffect(.rotate.byLayer, options: .repeat(.continuous), isActive: spinning)
        } else if spinning {
            ProgressView().controlSize(.mini)
        } else {
            image
        }
    }
}

private func headerSymbol(_ name: String) -> some View {
    Image(systemName: name)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(FleetPalette.muted)
}

struct FleetDivider: View {
    var body: some View {
        Rectangle()
            .fill(FleetPalette.divider)
            .frame(height: 1)
            .padding(.horizontal, 16)
    }
}

enum FleetPalette {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let border = Color(nsColor: .separatorColor)
    static let divider = Color(nsColor: .separatorColor)
    static let label = Color.secondary
    static let value = Color.primary
    static let command = Color.primary
    static let hoverCommand = Color.primary
    static let muted = Color.secondary
    static let faint = Color(nsColor: .tertiaryLabelColor)
    static let ready = Color(nsColor: .systemGreen)
    static let update = Color.secondary
    // Selected option 03: Amber warnings and Vermilion critical states.
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 179.0 / 255, blue: 71.0 / 255, alpha: 1)
        }
        return NSColor(srgbRed: 145.0 / 255, green: 84.0 / 255, blue: 0, alpha: 1)
    })
    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 102.0 / 255, blue: 91.0 / 255, alpha: 1)
        }
        return NSColor(srgbRed: 161.0 / 255, green: 45.0 / 255, blue: 36.0 / 255, alpha: 1)
    })
    static let page = Color.primary.opacity(0.07)
}

private func rowColor(for status: ProviderStatus) -> Color {
    if status.authentication.needsAccess || status.authentication == .notInstalled { return FleetPalette.faint }
    if status.authentication == .unknown { return FleetPalette.muted }
    if let remaining = status.remainingPercent {
        if remaining <= 10 { return FleetPalette.danger }
        if remaining <= 25 { return FleetPalette.warning }
    }
    return FleetPalette.value
}

/// Quota rows omit today's date. Credit expiries always include the day and disambiguate later years.
func formatResetTime(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                     includeDate: Bool = false) -> String {
    var clock = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    clock.calendar = calendar
    clock.timeZone = calendar.timeZone
    let time = date.formatted(clock)
    if !includeDate, calendar.isDate(date, inSameDayAs: now) { return time }
    var day = Date.FormatStyle.dateTime.day().month(.abbreviated)
    if includeDate, !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
    day.calendar = calendar
    day.timeZone = calendar.timeZone
    return date.formatted(day) + " " + time
}

extension QuotaResetState {
    func dateLabel(now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        switch self {
        case .notReported: return "—"
        case .due: return "due"
        case .upcoming(let date): return "↻ \(formatResetTime(date, now: now, calendar: calendar))"
        }
    }
}
