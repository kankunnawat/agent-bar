import AgentBarCore
import SwiftUI

/// Hover popover card holding the depth each account row leaves out.
struct AccountHoverCard: View {
    let label: String
    let snap: UsageSnapshot
    let cost: UsageCost?
    let isPrimary: Bool
    let alerts: AlertsConfig
    let history: [HistoryEntry]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 14, weight: .semibold))
                if isPrimary {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            // Leading-aligned columns: the values are compound strings, so the
            // percents the eye scans for line up only from the left.
            // hoverReadout omits the cost line when there is no data.
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(RowPresentation.hoverReadout(snap, cost: cost, alerts: alerts, now: now), id: \.self) { line in
                    GridRow {
                        Text(line.label).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(line.value).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if let daily = RowPresentation.dailyCostSeries(cost, now: now) {
                    GridRow {
                        Text("30d $").font(.system(size: 12)).foregroundStyle(.secondary)
                        Sparkline(values: daily, style: .bars).frame(width: 104, height: 15)
                    }
                }
                if let weekly = RowPresentation.weeklySeries(history) {
                    GridRow {
                        Text("wk %").font(.system(size: 12)).foregroundStyle(.secondary)
                        Sparkline(values: weekly, style: .line).frame(width: 104, height: 15)
                    }
                }
            }
        }
        .padding(14)
    }
}

/// Quiet-when-healthy severity styling shared by all meter readouts.
enum MeterStyle {
    static func readingColor(_ severity: Double) -> Color {
        severity >= 90 ? .red : severity >= 70 ? .orange : .primary
    }

    static func readingWeight(_ severity: Double, base: Font.Weight = .regular) -> Font.Weight {
        severity >= 90 ? .bold : severity >= 70 ? .semibold : base
    }
}
