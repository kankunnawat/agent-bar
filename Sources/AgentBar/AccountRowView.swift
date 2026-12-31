import AgentBarCore
import SwiftUI

// THESIS: a bench instrument row — readings against printed marks, quiet
// until a limit approaches. OWN-WORLD: ink on system material; amber ≥70,
// red ≥90, no green anywhere; tabular numerals; graticule ticks; word-flags
// for degraded states. STORY: the user reads the level like a meter and only
// sees color when action nears. FORM: fused "bench oscilloscope" (assigned,
// seed 33ea1a4a) × "ligne claire" restraint, user-pinned 2026-07-25; one
// list, one row height, the primary marked only by a pin (2026-12-08).
struct AccountRowView: View {
    let row: AccountRow
    let now: Date
    let cost: UsageCost?
    let isPrimary: Bool
    let isRecommendedAlternative: Bool
    /// The user's warning marks: printed on the meter, and the gate on every
    /// projected-full cue in the row and its hover card.
    let alerts: AlertsConfig
    /// Stored usage history for the hover sparkline; empty before first record.
    let history: [HistoryEntry]
    /// The menu's footer already says "Offline", so the row must not repeat it.
    let isOffline: Bool
    let onTogglePrimary: () -> Void
    let onRetry: () -> Void

    @State private var hovering = false

    var body: some View {
        Group {
            switch row.state {
            case .ok(let snap): okRow(snap)
            case .loading: loadingRow
            case .unreachable where isOffline: offlineRow
            case .unreachable(let message): messageRow(message, flag: "NO SIGNAL")
            case .stale(let message): messageRow(message, flag: "HOLD")
            case .error(let message): messageRow(message, flag: "NO SIGNAL")
            // MenuView filters these out; kept for exhaustiveness.
            case .signedOut: messageRow("not signed in — open the app and sign in", flag: "SIGNED OUT")
            }
        }
        .frame(minHeight: MenuMetrics.rowHeight)
        // A bare minHeight lets a short menu window squash a two-line message
        // row to one line and draw it over the next row. Fixed rows make the
        // window grow instead.
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering = $0 }
        // Pinning lives in a right-click menu, not an in-row button: the hover
        // popover is transient, so a click on the row is swallowed as a
        // dismiss and never reaches a button. Right-click is a distinct event
        // the popover can't intercept.
        .contextMenu {
            Button(isPrimary ? "Clear primary" : "Set as primary", action: onTogglePrimary)
        }
    }

    /// One line per account: name, caption (risk projection, else today's
    /// cost and the binding reset), session meter over a thin weekly track,
    /// and the binding percent. A row too wide for the menu sheds the
    /// cost, then a quiet caption, then truncates the label, rather than
    /// clipping; the hover card still carries all of it. Depth
    /// (scoped pools, plan, cost history) stays in the hover card.
    private func okRow(_ snap: UsageSnapshot) -> some View {
        let caption = PrimaryPresentation.compactCaption(for: snap, cost: cost, alerts: alerts, now: now)
        let resetOnly = RowPresentation.bindingResetCaption(
            for: snap, reading: RowPresentation.bindingReading(for: snap), now: now)
        return ViewThatFits(in: .horizontal) {
            readingLine(snap, caption: caption)
            if caption?.isHot == false, let resetOnly {
                readingLine(snap, caption: .init(text: resetOnly, isHot: false))
            }
            // Last resort, where the label truncates: a risk cue is never shed.
            readingLine(snap, caption: caption?.isHot == true ? caption : nil)
        }
        .popover(isPresented: $hovering, arrowEdge: .trailing) {
            AccountHoverCard(
                label: row.account.label, snap: snap, cost: cost, isPrimary: isPrimary,
                alerts: alerts, history: history, now: now)
        }
    }

    private func readingLine(_ snap: UsageSnapshot, caption: PrimaryPresentation.CompactCaption?) -> some View {
        let reading = RowPresentation.bindingReading(for: snap)
        return HStack(spacing: 10) {
            name
            if isRecommendedAlternative {
                StateFlag(word: "NEXT", size: MenuMetrics.flag)
            }
            if reading.isWeekly {
                StateFlag(
                    word: "WK", tint: reading.percent >= 90 ? .red : reading.percent >= 70 ? .orange : nil,
                    size: MenuMetrics.flag)
            }
            Spacer(minLength: 8)
            if let caption {
                Text(caption.text)
                    .font(.system(size: MenuMetrics.caption, weight: caption.isHot ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(caption.isHot ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            meterBank(snap)
            Text("\(Int(reading.percent))%")
                .font(.system(size: MenuMetrics.reading))
                .monospacedDigit()
                .fontWeight(MeterStyle.readingWeight(reading.percent, base: .medium))
                .foregroundStyle(MeterStyle.readingColor(reading.percent))
                .frame(width: MenuMetrics.readingColumn, alignment: .trailing)
        }
    }

    /// The main meter draws the session window, or the weekly one when the
    /// account has no session window, and carries worst-of-both hue; the thin
    /// weekly track under a session meter wears only its own severity.
    private func meterBank(_ snap: UsageSnapshot) -> some View {
        let meter = RowPresentation.meterWindow(for: snap)
        let meterKind = meter?.kind ?? .session
        let meterPercent = meter?.window.usedPercent ?? 0
        let weeklyPercent = snap.worstWeekly?.usedPercent ?? 0
        let pace = PaceProjection.elapsedFraction(
            resetsAt: meter?.window.resetsAt, startsAt: meter?.window.startsAt, now: now, kind: meterKind)
        return VStack(spacing: 3) {
            UsageMeter(
                percent: meterPercent, severity: max(meterPercent, weeklyPercent), paceFraction: pace,
                thresholdFraction: alerts.threshold(for: meterKind) / 100, height: MenuMetrics.meterHeight)
            if meterKind == .session, snap.worstWeekly != nil {
                WeeklyTrack(percent: weeklyPercent, height: MenuMetrics.weeklyHeight)
            }
        }
        .frame(width: MenuMetrics.meterWidth)
    }

    private var loadingRow: some View {
        HStack(spacing: 10) {
            name
            Spacer()
            ProgressView().controlSize(.small)
        }
    }

    /// Offline with no earlier reading: the menu's one offline line explains
    /// it, so the row only leaves its percent column blank.
    private var offlineRow: some View {
        HStack(spacing: 10) {
            name
            Spacer()
            Text("—")
                .font(.system(size: MenuMetrics.reading))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("No reading yet")
        }
    }

    /// stale/error: the flag follows the name, like the WK and NEXT flags on
    /// a healthy row, and the retry glyph sits in the percent column so the
    /// row keeps the list's edges. The message rides the same line when it
    /// fits, else drops to its own line so it is never cut. The whole row is
    /// tappable to retry; the glyph brightens on hover.
    private func messageRow(_ message: String, flag: String) -> some View {
        let caption = Text(message).font(.system(size: MenuMetrics.caption)).foregroundStyle(.tertiary)
        let retry = Image(systemName: "arrow.clockwise")
            .font(.system(size: MenuMetrics.caption))
            .frame(width: MenuMetrics.readingColumn, alignment: .trailing)
            .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                name
                StateFlag(word: flag, size: MenuMetrics.flag)
                Spacer(minLength: 8)
                caption.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                retry
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    name
                    StateFlag(word: flag, size: MenuMetrics.flag)
                    Spacer(minLength: 8)
                    retry
                }
                caption.fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onRetry() }
        .help("Click to retry")
    }

    private var name: some View {
        HStack(spacing: 5) {
            if let prefix = PrimaryPresentation.providerPrefix(for: row.account) {
                Text("\(prefix) ·").foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            // The label is the one cell that may truncate, so no account
            // name can widen a row past the menu's edges.
            Text(row.account.label).fontWeight(.medium).truncationMode(.tail)
            if isPrimary {
                Image(systemName: "pin.fill")
                    .font(.system(size: MenuMetrics.pin)).foregroundStyle(.tertiary)
                    .help("primary — shown in the menu bar; right-click to clear")
            }
        }
        .font(.system(size: MenuMetrics.name))
        .lineLimit(1)
    }
}

/// The graticule meter: a flat instrument window with division ticks at
/// 25/50/75 so a level is read against marks, not guessed. `percent` sets
/// the fill geometry; `severity` (worst window) sets its hue.
struct UsageMeter: View {
    let percent: Double
    let severity: Double
    /// Fraction of the window elapsed in time; nil draws no tick.
    /// Fill past the cursor means usage is running ahead of the clock.
    let paceFraction: Double?
    /// Alert threshold as a fraction — a printed limit mark, drawn whether or
    /// not alerts are armed, the way a scale stays printed on a dead gauge.
    let thresholdFraction: Double?
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let fillWidth = max(2, geo.size.width * min(percent, 100) / 100)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5).fill(.quaternary)
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(fillStyle)
                    .frame(width: fillWidth)
                // Ticks covered by the fill render as dark notches so the
                // marks stay readable over an amber/red fill in both modes.
                ForEach([0.25, 0.5, 0.75], id: \.self) { tick in
                    let x = geo.size.width * tick
                    Rectangle()
                        .fill(x <= fillWidth ? Color.black.opacity(0.3) : Color.primary.opacity(0.12))
                        .frame(width: 1)
                        .offset(x: x - 0.5)
                }
                // After the ticks, before the pace cursor: pace is the live
                // needle and stays on top of the printed marks.
                if let thresholdFraction {
                    let x = geo.size.width * thresholdFraction
                    Rectangle()
                        .fill(x <= fillWidth ? Color.black.opacity(0.3) : Color.red.opacity(0.5))
                        .frame(width: 1)
                        .offset(x: x - 0.5)
                }
                if let paceFraction {
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 1.5)
                        .offset(x: geo.size.width * paceFraction - 0.75)
                }
            }
        }
        .frame(height: height)
    }

    private var fillStyle: AnyShapeStyle {
        severity >= 90 ? AnyShapeStyle(Color.red)
            : severity >= 70 ? AnyShapeStyle(Color.orange)
            : AnyShapeStyle(.secondary)
    }
}

/// Thin always-on weekly companion under the session meter: the same
/// instrument window at 2pt, no ticks — the WK annunciator still names
/// weekly when it binds; this track just keeps the level readable. Hue
/// follows the weekly window itself, never the session's.
struct WeeklyTrack: View {
    let percent: Double
    var height: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5).fill(.quaternary)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(fillStyle)
                    .frame(width: max(2, geo.size.width * min(percent, 100) / 100))
            }
        }
        .frame(height: height)
    }

    private var fillStyle: AnyShapeStyle {
        percent >= 90 ? AnyShapeStyle(Color.red)
            : percent >= 70 ? AnyShapeStyle(Color.orange)
            : AnyShapeStyle(.secondary)
    }
}
