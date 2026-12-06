import AgentBarCore
import SwiftUI

/// Top-of-menu hero readout for the primary (pinned) account: full-width
/// parallel session and weekly graticule gauges with live percents, scoped
/// pools, cost, and reset schedule visible without hovering.
struct PrimaryHeroView: View {
    let row: AccountRow
    let now: Date
    let cost: UsageCost?
    let isRecommendedAlternative: Bool
    let alerts: AlertsConfig
    let history: [HistoryEntry]
    let onClearPrimary: () -> Void
    let onRetry: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            eyebrowHeader
            switch row.state {
            case .ok(let snap): okBody(snap)
            case .loading: loadingBody
            case .stale(let message): messageBody(message, flag: "HOLD")
            case .error(let message): messageBody(message, flag: "NO SIGNAL")
            case .signedOut: messageBody("not signed in — open the app and sign in", flag: "SIGNED OUT")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Clear primary", action: onClearPrimary)
        }
    }

    private var eyebrowHeader: some View {
        HStack {
            Text("PRIMARY · \(row.account.provider.displayName.uppercased())")
                .font(.caption).fontWeight(.semibold).tracking(0.8).foregroundStyle(.secondary)
            Spacer()
            if case .ok(let snap) = row.state, let plan = snap.planLabel {
                Text(plan.uppercased())
                    .font(.caption2).fontWeight(.medium).tracking(0.6).foregroundStyle(.tertiary)
            }
        }
    }

    private func okBody(_ snap: UsageSnapshot) -> some View {
        let reading = RowPresentation.bindingReading(for: snap)
        let scoped = PrimaryPresentation.heroScopedSummary(snap, alerts: alerts, now: now)
        let reset = PrimaryPresentation.heroResetSummary(snap, now: now)
        return VStack(alignment: .leading, spacing: 8) {
            titleRow(reading: reading)
            gauges(snap)
            subLine(scoped: scoped, reset: reset)
        }
        .popover(isPresented: $hovering, arrowEdge: .trailing) {
            AccountHoverCard(
                label: row.account.label, snap: snap, cost: cost, isPrimary: true,
                alerts: alerts, history: history, now: now)
        }
    }

    private func titleRow(reading: BindingReading) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(row.account.label)
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "pin.fill")
                .font(.caption2).foregroundStyle(.tertiary)
                .help("primary — shown in the menu bar; right-click to clear")
            if isRecommendedAlternative {
                StateFlag(word: "NEXT")
            }
            if reading.isWeekly, reading.percent >= 70 {
                StateFlag(word: "WK", tint: reading.percent >= 90 ? .red : .orange)
            }
            Spacer(minLength: 8)
            if let costLine = RowPresentation.costLine(cost) {
                Text(costLine)
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func gauges(_ snap: UsageSnapshot) -> some View {
        let entries = gaugeEntries(snap)
        let showCaptionColumn = entries.contains { $0.caption != nil }
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
            ForEach(entries.indices, id: \.self) { index in
                gaugeRow(entries[index], showCaptionColumn: showCaptionColumn)
            }
        }
    }

    private struct GaugeEntry {
        let window: RateWindow
        let kind: WindowKind
        let caption: String?
        let isHotCaption: Bool
    }

    private func gaugeEntries(_ snap: UsageSnapshot) -> [GaugeEntry] {
        var entries: [GaugeEntry] = []
        if let session = snap.worstSession {
            entries.append(makeEntry(window: session, kind: .session))
        } else if snap.worstWeekly == nil {
            entries.append(makeEntry(window: RateWindow(usedPercent: 0, resetsAt: nil), kind: .session))
        }
        if let weekly = snap.worstWeekly {
            entries.append(makeEntry(window: weekly, kind: .weekly))
        }
        return entries
    }

    private func makeEntry(window: RateWindow, kind: WindowKind) -> GaugeEntry {
        let risk = RiskPresentation.windowCaption(for: window, kind: kind, alerts: alerts, now: now)
        let reset = kind == .session
            ? RowPresentation.resetCaption(resetsAt: window.resetsAt, now: now)
            : nil
        return GaugeEntry(window: window, kind: kind, caption: risk ?? reset, isHotCaption: risk != nil)
    }

    private func gaugeRow(_ entry: GaugeEntry, showCaptionColumn: Bool) -> some View {
        let percent = entry.window.usedPercent
        let label = PrimaryPresentation.gaugeLabel(for: entry.window, kind: entry.kind)
        let pace = PaceProjection.elapsedFraction(
            resetsAt: entry.window.resetsAt, startsAt: entry.window.startsAt, now: now, kind: entry.kind)
        let labelColor: Color = percent >= 70 ? MeterStyle.readingColor(percent) : .secondary
        return GridRow {
            Text(label)
                .font(.caption)
                .fontWeight(percent >= 70 ? .semibold : .medium)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            UsageMeter(
                percent: percent,
                severity: percent,
                paceFraction: pace,
                thresholdFraction: alerts.threshold(for: entry.kind) / 100,
                height: 9)
                .gridCellUnsizedAxes(.vertical)
            if showCaptionColumn {
                Text(entry.caption ?? "")
                    .font(entry.isHotCaption ? .caption.weight(.semibold) : .caption)
                    .monospacedDigit()
                    .foregroundStyle(entry.isHotCaption ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .gridColumnAlignment(.trailing)
            }
            Text("\(Int(percent))%")
                .font(.system(size: 16))
                .monospacedDigit()
                .fontWeight(MeterStyle.readingWeight(percent, base: .medium))
                .foregroundStyle(MeterStyle.readingColor(percent))
                .frame(width: 44, alignment: .trailing)
                .gridColumnAlignment(.trailing)
        }
    }

    @ViewBuilder
    private func subLine(scoped: PrimaryPresentation.CompactCaption?, reset: String?) -> some View {
        if scoped != nil || reset != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if let scoped {
                        Text(scoped.text)
                            .font(scoped.isHot ? .caption.weight(.semibold) : .caption)
                            .monospacedDigit().foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 8)
                    if let reset {
                        Text(reset)
                            .font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let scoped {
                        Text(scoped.text)
                            .font(scoped.isHot ? .caption.weight(.semibold) : .caption)
                            .monospacedDigit().foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let reset {
                        Text(reset)
                            .font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var loadingBody: some View {
        HStack(spacing: 8) {
            Text(row.account.label).font(.system(size: 18, weight: .semibold))
            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary)
            Spacer()
            ProgressView().controlSize(.small)
        }
    }

    private func messageBody(_ message: String, flag: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(row.account.label).font(.system(size: 18, weight: .semibold))
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                StateFlag(word: flag)
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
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
}
