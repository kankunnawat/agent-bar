import AgentBarCore
import SwiftUI

/// Compact single-line secondary row shown under `OTHER` when a primary
/// account holds the top hero slot. Quiet while idle, full strength on hover
/// or when a limit enters warning/critical territory.
struct CompactAccountRowView: View {
    let row: AccountRow
    let now: Date
    let cost: UsageCost?
    let isRecommendedAlternative: Bool
    let alerts: AlertsConfig
    let history: [HistoryEntry]
    let onSetPrimary: () -> Void
    let onRetry: () -> Void

    @State private var hovering = false

    var body: some View {
        Group {
            switch row.state {
            case .ok(let snap): okRow(snap)
            case .loading: loadingRow
            case .stale(let message): messageRow(message, flag: "HOLD")
            case .error(let message): messageRow(message, flag: "NO SIGNAL")
            case .signedOut: messageRow("not signed in — open the app and sign in", flag: "SIGNED OUT")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Set as primary", action: onSetPrimary)
        }
    }

    private func okRow(_ snap: UsageSnapshot) -> some View {
        let session = snap.worstSession
        let sessionPercent = session?.usedPercent ?? 0
        let weeklyPercent = snap.worstWeekly?.usedPercent ?? 0
        let severity = max(sessionPercent, weeklyPercent)
        let reading = RowPresentation.bindingReading(for: snap)
        let pace = PaceProjection.elapsedFraction(
            resetsAt: session?.resetsAt, startsAt: session?.startsAt, now: now, kind: .session)
        let caption = PrimaryPresentation.compactCaption(for: snap, cost: cost, alerts: alerts, now: now)
        let hasActivity = isRecommendedAlternative || PrimaryPresentation.compactCostCaption(cost) != nil
        let rowOpacity: Double = hovering || severity >= 70 ? 1.0 : (hasActivity ? 0.90 : 0.80)

        return HStack(spacing: 10) {
            nameBlock(reading: reading)
            Spacer(minLength: 6)
            if let caption {
                Text(caption.text)
                    .font(caption.isHot ? .caption.weight(.semibold) : .caption)
                    .monospacedDigit()
                    .foregroundStyle(caption.isHot ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(spacing: 2) {
                UsageMeter(
                    percent: sessionPercent, severity: severity, paceFraction: pace,
                    thresholdFraction: alerts.sessionThresholdPercent / 100, height: 6)
                if snap.worstWeekly != nil {
                    WeeklyTrack(percent: weeklyPercent, height: 2)
                }
            }
            .frame(width: 74)
            Text("\(Int(reading.percent))%")
                .font(.system(size: 13))
                .monospacedDigit()
                .fontWeight(MeterStyle.readingWeight(reading.percent, base: .medium))
                .foregroundStyle(MeterStyle.readingColor(reading.percent))
                .frame(width: 44, alignment: .trailing)
        }
        .opacity(rowOpacity)
        .popover(isPresented: $hovering, arrowEdge: .trailing) {
            AccountHoverCard(
                label: row.account.label, snap: snap, cost: cost, isPrimary: false,
                alerts: alerts, history: history, now: now)
        }
    }

    private func nameBlock(reading: BindingReading) -> some View {
        HStack(spacing: 5) {
            if let prefix = PrimaryPresentation.providerPrefix(for: row.account) {
                Text("\(prefix) ·")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(row.account.label)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if isRecommendedAlternative {
                StateFlag(word: "NEXT")
            }
            if reading.isWeekly {
                StateFlag(word: "WK", tint: reading.percent >= 90 ? .red : reading.percent >= 70 ? .orange : nil)
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            plainName
            Spacer()
            ProgressView().controlSize(.mini)
        }
        .opacity(0.75)
    }

    private func messageRow(_ message: String, flag: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                plainName
                Spacer()
                StateFlag(word: flag)
                Image(systemName: "arrow.clockwise")
                    .font(.caption2)
                    .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            }
            Text(message)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .onTapGesture { onRetry() }
        .help("Click to retry")
    }

    private var plainName: some View {
        HStack(spacing: 5) {
            if let prefix = PrimaryPresentation.providerPrefix(for: row.account) {
                Text("\(prefix) ·")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(row.account.label)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
    }
}
