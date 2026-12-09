import SwiftUI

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
