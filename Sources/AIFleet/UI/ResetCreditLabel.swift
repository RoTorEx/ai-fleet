import SwiftUI

struct ResetCreditText {
    static let warningInterval = 5 * QuotaPace.daySeconds

    let count: String
    let detail: String
    let hint: String
    var urgent = false

    init(_ credits: ResetCredits?, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        guard let credits else {
            count = "—"
            detail = "The available one-time reset count is unknown."
            hint = "Balance unknown"
            return
        }
        let total = credits.availableCount
        guard total > 0 else {
            count = "0"
            detail = "No one-time resets available."
            hint = "No resets available"
            return
        }

        let grants = credits.grants.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        let stale = credits.earliestExpiry.map { $0 <= now } ?? false
        count = stale ? "—" : String(total)
        var lines = [stale ? "Reset balance awaiting refresh." : "\(total) \(total == 1 ? "reset" : "resets") available."]
        var shortLines = stale ? ["Awaiting refresh"] : []
        var exact = Date.FormatStyle(date: .long, time: .shortened)
        exact.calendar = calendar
        exact.timeZone = calendar.timeZone
        var missing = total
        for (index, grant) in grants.enumerated() {
            guard let date = grant.expiresAt else {
                if let kind = grant.kind {
                    let label = grant.count == 1 ? kind.title : "\(grant.count) × \(kind.title)"
                    lines.append("\(label) · Expiry unknown")
                    shortLines.append("\(label)  ·  Expiry unknown")
                    missing -= grant.count
                }
                continue
            }
            missing -= grant.count
            guard date > now else { continue }
            if date.timeIntervalSince(now) < Self.warningInterval { urgent = true }
            let name = grant.kind?.title ?? "Reset \(index + 1)"
            let label = grant.count == 1 ? name : "\(grant.count) × \(name)"
            let compactLabel = grant.kind == nil && grant.count == 1 ? "#\(index + 1)" : label
            lines.append("\(label) · \(date.formatted(exact))")
            shortLines.append("\(compactLabel)  \(formatResetTime(date, now: now, calendar: calendar, includeDate: true))")
        }
        if missing > 0 {
            let note = "\(missing) \(missing == 1 ? "expiry" : "expiries") unknown"
            lines.append(note + ".")
            shortLines.append(note)
        }
        detail = lines.joined(separator: "\n")
        hint = shortLines.joined(separator: "\n")
    }
}

struct ResetCreditHeader: ViewModifier {
    let credits: ResetCredits?
    let showsCredits: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if showsCredits {
            // Warnings start after the five-day boundary and end when the credit expires.
            let changes = (credits?.expirations ?? []).flatMap { date in
                [date.addingTimeInterval(1 - ResetCreditText.warningInterval), date]
            }
            TimelineView(.explicit([Date.distantPast] + changes.sorted())) { _ in
                header(content, text: ResetCreditText(credits, now: .now))
            }
        } else {
            content
        }
    }

    private func header(_ content: Content, text: ResetCreditText) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            content.frame(width: FleetRowMetrics.resetColumnLeading, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(verbatim: "↻ ").hidden().overlay(alignment: .leading) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(text.urgent ? FleetPalette.warning : FleetPalette.muted)
                }
                Text(verbatim: text.count)
            }
            .font(FleetRowMetrics.quotaFont)
            .foregroundStyle(FleetPalette.muted)
            .fixedSize()
            .overlay(ResetCreditHoverArea(detail: text.hint))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(text.detail))
            Spacer(minLength: 0)
        }
        .background {
            if text.urgent {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .systemYellow).opacity(contrast == .increased ? 0.35 : 0.2))
            }
        }
    }
}

private struct ResetCreditHoverArea: NSViewRepresentable {
    let detail: String

    func makeNSView(context: Context) -> ResetCreditHoverView { ResetCreditHoverView(frame: .zero) }

    func updateNSView(_ view: ResetCreditHoverView, context: Context) { view.update(detail) }
}

struct ResetCreditExpiryCard: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(FleetPalette.value)
            .lineSpacing(2)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .fleetHelpCard(cornerRadius: 6)
            .background(FleetPalette.background.opacity(0.25), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true) // The count already exposes the full localized dates.
    }
}

private final class ResetExpiryScrollView: NSScrollView {
    let rows: NSHostingView<ResetCreditExpiryCard>

    init(text: String) {
        rows = NSHostingView(rootView: ResetCreditExpiryCard(text: text))
        super.init(frame: .zero)
        drawsBackground = false
        scrollerStyle = .overlay
        autohidesScrollers = true
        hasVerticalScroller = true
        documentView = rows
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ResetCreditHoverView: NSView {
    private var detail = ""
    private var card: ResetExpiryScrollView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // AppKit can extend visibleRect past an unclipped view's bounds.
        clipsToBounds = true
        // The menu is a nonactivating panel. Track the count even when another window is key.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    // The count only needs to receive wheel events when the list cannot fit.
    private var canScroll: Bool {
        guard let card else { return false }
        return card.rows.frame.height > card.contentSize.height
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        canScroll ? super.hitTest(point) : nil
    }

    override func scrollWheel(with event: NSEvent) {
        if canScroll, let card { card.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    func update(_ detail: String) {
        guard self.detail != detail else { return }
        self.detail = detail
        if let card {
            card.rows.rootView = ResetCreditExpiryCard(text: detail)
            positionCard()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard card == nil, !visibleRect.isEmpty, let window, let surface = window.contentView else { return }
        let view = ResetExpiryScrollView(text: detail)
        card = view
        surface.addSubview(view, positioned: .above, relativeTo: nil)
        positionCard()
        NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    private func positionCard() {
        guard let card, let surface = card.superview else { return }
        let available = surface.bounds.insetBy(dx: 6, dy: 6)
        let anchor = convert(visibleRect, to: surface)
        let size = card.rows.fittingSize
        let lowSpace = max(0, anchor.minY - 3 - available.minY)
        let highSpace = max(0, available.maxY - anchor.maxY - 3)
        let below = surface.isFlipped ? highSpace : lowSpace
        let above = surface.isFlipped ? lowSpace : highSpace
        let useBelow = size.height <= below || below >= above
        let useHighY = useBelow == surface.isFlipped
        let height = min(size.height, useHighY ? highSpace : lowSpace)
        let width = min(size.width, available.width)
        let x = max(available.minX, min(anchor.minX, available.maxX - width))
        let y = useHighY ? anchor.maxY + 3 : anchor.minY - 3 - height
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        if card.frame != frame { card.frame = frame }
        if card.rows.frame.size != size { card.rows.setFrameSize(size) }
    }

    private func dismissCard() {
        guard let card else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        self.card = nil
        card.removeFromSuperview()
    }

    @objc private func windowVisibilityChanged() {
        if window?.occlusionState.contains(.visible) != true { dismissCard() }
    }

    override func mouseExited(with event: NSEvent) { dismissCard() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if visibleRect.isEmpty { dismissCard() } else { positionCard() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { dismissCard() }
        super.viewWillMove(toWindow: newWindow)
    }
}
