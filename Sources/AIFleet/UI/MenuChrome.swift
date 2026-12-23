import AppKit
import SwiftUI

/// The rows of the active tab. They take the height of their content and nothing scrolls, until
/// the menu reaches its height limit; from there the rows alone scroll inside what is left.
struct MenuRowsViewport<Content: View>: View {
    /// A fixed limit; without one the rows take what `menuHeightLimit` leaves them.
    let maxHeight: CGFloat?
    let content: Content
    let onContentHeightChange: ((CGFloat) -> Void)?
    @Environment(\.menuRowsBudget) private var budget
    @State private var contentHeight: CGFloat = 1

    init(maxHeight: CGFloat? = nil, onContentHeightChange: ((CGFloat) -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
        self.onContentHeightChange = onContentHeightChange
    }

    var body: some View {
        let limit = maxHeight ?? budget
        let scrolls = contentHeight > limit + 0.5
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: MenuRowsHeightKey.self, value: geometry.size.height)
                })
                // Room for the last row above the fade. It is not part of the measured content,
                // so rows that fit again stop scrolling at once.
                .padding(.bottom, scrolls ? 14 : 0)
                .background(OverlayScrollers())
        }
        // Rows that fit do not move under the wheel and never show a scroll bar, not even for
        // the moment in which a growing list is measured.
        .scrollDisabled(!scrolls)
        .scrollIndicators(scrolls ? .automatic : .never)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(scrolls ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 22)
            }
        }
        .frame(height: min(limit, contentHeight))
        .background(GeometryReader { geometry in
            Color.clear.preference(key: MenuViewportHeightKey.self, value: geometry.size.height)
        })
        .onPreferenceChange(MenuRowsHeightKey.self) { height in
            contentHeight = max(1, height)
            onContentHeightChange?(height)
        }
    }
}

private struct MenuRowsBudgetKey: EnvironmentKey {
    static let defaultValue: CGFloat = .infinity
}

extension EnvironmentValues {
    /// The height the rows may take before they scroll.
    var menuRowsBudget: CGFloat {
        get { self[MenuRowsBudgetKey.self] }
        set { self[MenuRowsBudgetKey.self] = newValue }
    }
}

/// The height the rows viewport takes at the moment.
private struct MenuViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Everything in the menu that is not rows: header, tabs, footer and the padding around them.
private struct MenuChromeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Keeps the whole menu within `limit`. The parts around the rows are measured, not assumed, so the
/// menu reaches the limit exactly before its rows start to scroll.
private struct MenuHeightLimit: ViewModifier {
    /// The last measured height of the parts around the rows. The menu is rebuilt at every
    /// opening, and starting from the last measure lets it open at its final height.
    /// Read and written only while views are laid out, on the main thread.
    private static var remembered: CGFloat = 120

    let limit: CGFloat
    @State private var chrome: CGFloat = MenuHeightLimit.remembered

    func body(content: Content) -> some View {
        content
            .environment(\.menuRowsBudget, FleetMenuLayout.rowsBudget(limit: limit, chrome: chrome))
            .backgroundPreferenceValue(MenuViewportHeightKey.self) { viewport in
                GeometryReader { geometry in
                    Color.clear.preference(key: MenuChromeHeightKey.self, value: geometry.size.height - viewport)
                }
            }
            .onPreferenceChange(MenuChromeHeightKey.self) { height in
                guard height > 0, abs(height - chrome) > 0.5 else { return }
                chrome = height
                Self.remembered = height
            }
    }
}

extension View {
    /// The menu may be this tall; past that only its `MenuRowsViewport` scrolls.
    func menuHeightLimit(_ limit: CGFloat) -> some View { modifier(MenuHeightLimit(limit: limit)) }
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
