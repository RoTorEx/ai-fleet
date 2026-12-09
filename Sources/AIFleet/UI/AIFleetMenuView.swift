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
    @State private var switchToast: String?
    @State private var switchToastID = UUID()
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
        .overlay(alignment: .bottom) {
            if let toast = switchToast {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FleetPalette.ready)
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(FleetPalette.value)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .fleetHelpCard(cornerRadius: 8)
                .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                .padding(.bottom, 34)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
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
                ProviderLimitRow(entry: entry, mark: menuConnectionMark(entry, lowestID: lowestID),
                                 openSettings: openSettings, onSwitched: showSwitchToast)
            }
        }
    }

    private func showSwitchToast(_ target: String) {
        let id = UUID()
        switchToastID = id
        switchToast = "Switched to \(target)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if switchToastID == id { switchToast = nil }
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
                    if FleetActions.isAuthenticating {
                        Button("Cancel") { FleetActions.cancelActiveOperation() }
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
        let menu = optionsActions(updates: visibleUpdates)
        withExtendedLifetime(menu) { menu.popUp(below: optionsFrame) }
    }

    func optionsActions(updates: [VendorUpdate] = []) -> ActionMenu {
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
        let signing = FleetActions.activeOperationTitle(accounts: accounts, codex: codexProfiles,
                                                        launch: providerLaunch, service: service)
        let status = MenuOperationStatus.resolve(refreshing: false, signingIn: signing, monitoring: service.isMonitoring)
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
