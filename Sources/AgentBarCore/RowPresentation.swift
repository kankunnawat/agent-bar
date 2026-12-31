import Foundation

/// Which rate window drives an account's headline readout and menu-bar icon.
public struct BindingReading: Sendable, Equatable {
    public let percent: Double
    public let tint: Tint
    public let isWeekly: Bool

    public init(percent: Double, tint: Tint, isWeekly: Bool) {
        self.percent = percent
        self.tint = tint
        self.isWeekly = isWeekly
    }
}

/// One row of the hover readout: the measurement's name and its reading.
public struct ReadoutLine: Sendable, Hashable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public enum RowPresentation {
    /// Hover-card body: every window (both the unscoped and each scoped one)
    /// per dimension — session first, then weekly — plus the cost line. The
    /// collapsed bar shows only the worst window; the card lists them all.
    /// Over-pace windows show the projected "full" moment (when usage hits
    /// 100%) and the reset countdown; otherwise the reset countdown alone.
    /// Label/value pairs only — the
    /// view renders the name line and the column layout itself.
    public static func hoverReadout(
        _ snap: UsageSnapshot, cost: UsageCost?, alerts: AlertsConfig, now: Date
    ) -> [ReadoutLine] {
        var lines: [ReadoutLine] = []
        for session in ([snap.session].compactMap { $0 }) + snap.scopedSession {
            lines.append(windowLine(session, unit: session.periodLabel ?? "5h", kind: .session, alerts: alerts, now: now))
        }
        for weekly in ([snap.weekly].compactMap { $0 }) + snap.scopedWeekly {
            lines.append(windowLine(weekly, unit: weekly.periodLabel ?? "wk", kind: .weekly, alerts: alerts, now: now))
        }
        if let pace = paceLine(snap, now: now) {
            lines.append(pace)
        }
        if let plan = snap.planLabel {
            lines.append(ReadoutLine(label: "plan", value: plan))
        }
        if let costText = costLine(cost) {
            lines.append(ReadoutLine(label: "cost", value: costText))
        }
        if let spend = snap.spendSummary {
            lines.append(ReadoutLine(label: "spend", value: spend))   // overage/credits — from the old caption
        }
        return lines
    }

    /// "$4.20 today · $61.53/mo"; nil when there is no cost data yet — the
    /// card omits the line rather than showing "$0".
    public static func costLine(_ cost: UsageCost?) -> String? {
        guard let cost, !cost.isZero else { return nil }
        return "\(dollars(cost.today)) today · \(dollars(cost.thirtyDay))/mo"
    }

    /// Footer total, explicitly labelled an estimate at API rates.
    public static func footerCostLine(_ cost: UsageCost) -> String? {
        costLine(cost).map { "\($0) · API rates" }
    }

    /// The one line that explains a menu of dimmed rows: "Offline · last
    /// readings from 10:42 AM", with the day once that is not today.
    public static func offlineLine(readingsFrom date: Date?, now: Date) -> String {
        guard let date else { return "Offline · no readings yet" }
        let isToday = Calendar.current.isDate(date, inSameDayAs: now)
        let time = isToday
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday().day().month().hour().minute())
        return "Offline · last readings from \(time)"
    }

    /// Compact reset countdown for the collapsed row: "2:05" hours:minutes
    /// left. nil without a reset date or >= 24h out (true of Cursor's
    /// month-long session slot for most of its cycle, never of a Claude or
    /// Codex session window); "now" once the reset moment has passed — the
    /// next refresh clears the row. The hover card keeps the wordier
    /// countdown form.
    public static func resetCaption(resetsAt: Date?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        let interval = resetsAt.timeIntervalSince(now)
        if interval <= 0 { return "now" }
        guard interval < 24 * 3600 else { return nil }
        let minutes = Int(interval / 60)
        return "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }

    private static func dollars(_ value: Double) -> String {
        value >= 100 ? String(format: "$%.0f", value) : String(format: "$%.2f", value)
    }

    private static func windowLine(
        _ window: RateWindow, unit: String, kind: WindowKind, alerts: AlertsConfig, now: Date
    ) -> ReadoutLine {
        let name = window.label.map { "\($0) \(unit)" } ?? unit
        var text = "\(Int(window.usedPercent))%"
        // Same gate as the row cue (RiskPresentation.riskProjection): a window
        // below its warning mark reports its level, never a projected full.
        if window.usedPercent >= alerts.threshold(for: kind),
           let full = PaceProjection.emptyAt(
            usedPercent: window.usedPercent, resetsAt: window.resetsAt, startsAt: window.startsAt,
            now: now, kind: kind) {
            // "in" for a duration (2h13m), "by" for a day name (Mon) — the 24h
            // split matches Aggregation.countdown's own hours-vs-day boundary.
            let connector = full.timeIntervalSince(now) < 24 * 3600 ? "in" : "by"
            text += " · full \(connector) \(Aggregation.countdown(to: full, from: now))"
        }
        if let resets = window.resetsAt {
            text += " · resets \(Aggregation.countdown(to: resets, from: now))"
        }
        return ReadoutLine(label: name, value: text)
    }

    /// Under-pace verdict across the session windows. Over-pace windows
    /// already carry "full in X" on their own line, so this appears only when
    /// the news is good everywhere: every session window can be judged and
    /// every one is at or behind the clock, so the current burn survives to
    /// the reset. One over-pace or dateless window and the verdict is out —
    /// "under" must never sit beside a "full in X" line.
    private static func paceLine(_ snap: UsageSnapshot, now: Date) -> ReadoutLine? {
        let sessions = ([snap.session].compactMap { $0 }) + snap.scopedSession
        guard !sessions.isEmpty else { return nil }
        for window in sessions {
            guard let elapsed = PaceProjection.elapsedFraction(
                      resetsAt: window.resetsAt, startsAt: window.startsAt, now: now, kind: .session),
                  window.usedPercent / 100 <= elapsed
            else { return nil }
        }
        return ReadoutLine(label: "pace", value: "under — clear past reset")
    }

    /// Whether the menu shows a row: not hidden by the user and not signed
    /// out. Signed-out rows keep refreshing, so they return on sign-in.
    public static func isShown(_ account: Account, state: AccountState) -> Bool {
        !account.hidden && state != .signedOut
    }

    /// Base order before the user's saved order: providers in case order,
    /// so a newly added provider lists after the existing ones, then label.
    public static func baseOrdered(_ accounts: [Account]) -> [Account] {
        func rank(_ provider: Provider) -> Int { Provider.allCases.firstIndex(of: provider) ?? 0 }
        return accounts.sorted { (rank($0.provider), $0.label) < (rank($1.provider), $1.label) }
    }

    /// Applies the user's saved order (unknown ids keep their incoming
    /// relative position, after ordered ones), then lifts the pinned
    /// account to the front. Provider grouping happens at render time,
    /// so "front of the list" is "top of its group" in the menu.
    public static func ordered(_ accounts: [Account], order: [String], pinned: String?) -> [Account] {
        // `order` is persisted config (may be stale or hand-edited), so
        // tolerate duplicate ids: the first occurrence wins.
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var sorted = accounts.enumerated().sorted { lhs, rhs in
            let l = position[lhs.element.id] ?? order.count + lhs.offset
            let r = position[rhs.element.id] ?? order.count + rhs.offset
            return l < r
        }.map(\.element)
        if let pinned, let index = sorted.firstIndex(where: { $0.id == pinned }) {
            let account = sorted.remove(at: index)
            sorted.insert(account, at: 0)
        }
        return sorted
    }

    /// 30 daily-cost slots, oldest→today, absent days zero — the hover card's
    /// histogram. nil (row omitted) when no day has any cost.
    public static func dailyCostSeries(_ cost: UsageCost?, now: Date) -> [Double]? {
        guard let cost, cost.daily.values.contains(where: { $0 > 0 }) else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return (0..<30).reversed().map { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return 0 }
            return cost.daily[day] ?? 0
        }
    }

    /// Ordered weekly-% values for the hover card's line. nil (row omitted)
    /// below two points — one point draws nothing honest.
    public static func weeklySeries(_ entries: [HistoryEntry]) -> [Double]? {
        let values = entries.compactMap(\.weekly)
        return values.count >= 2 ? values : nil
    }

    /// The window driving an account's headline readout: weekly once it hits
    /// warning level (≥70%) and exceeds session, or when no session window
    /// exists; otherwise session. Keeps a hot weekly cap from hiding behind
    /// a calm 0% session number.
    public static func bindingReading(for snap: UsageSnapshot) -> BindingReading {
        let session = snap.worstSession?.usedPercent
        let weekly = snap.worstWeekly?.usedPercent
        if let weekly, session == nil || (weekly >= 70 && weekly > (session ?? 0)) {
            return BindingReading(percent: weekly, tint: Aggregation.tint(for: weekly), isWeekly: true)
        }
        let percent = session ?? 0
        return BindingReading(
            percent: percent,
            tint: Aggregation.tint(for: percent),
            isWeekly: false)
    }

    /// The window a row's main meter draws: the session window, else the
    /// weekly one, so a weekly-only account never shows an empty meter beside
    /// its weekly percent. nil when the snapshot has no window at all.
    public static func meterWindow(for snap: UsageSnapshot) -> (window: RateWindow, kind: WindowKind)? {
        if let session = snap.worstSession { return (session, .session) }
        if let weekly = snap.worstWeekly { return (weekly, .weekly) }
        return nil
    }

    /// Compact reset countdown matching the binding reading's own window so a
    /// weekly percent never sits beside a shorter session reset countdown.
    public static func bindingResetCaption(for snap: UsageSnapshot, reading: BindingReading, now: Date) -> String? {
        let resetsAt = reading.isWeekly ? snap.worstWeekly?.resetsAt : snap.worstSession?.resetsAt
        return resetCaption(resetsAt: resetsAt, now: now)
    }

    /// The order to persist after a drag. The pin lifts its row to the front
    /// at render time (`ordered`), so the pinned id must not be baked into
    /// the saved order: keep it at the slot `previousOrder` already had for
    /// it, or omit it entirely if it was never ordered.
    public static func persistedOrder(visual: [String], pinned: String?, previousOrder: [String]) -> [String] {
        guard let pinned else { return visual }
        var order = visual.filter { $0 != pinned }
        if let old = previousOrder.firstIndex(of: pinned) {
            order.insert(pinned, at: min(old, order.count))
        }
        return order
    }
}

public enum IconState: Sendable, Equatable {
    case normal(percent: Double, tint: Tint, isWeekly: Bool = false)
    case allErrored
    case noAccounts
}

public enum IconStateBuilder {
    /// Menu-bar number source: the primary (pinned) account's binding window
    /// when usable, else the worst binding window across accounts. `◆ !` only
    /// when every account is errored/stale; `◆ ?` when nothing is shown.
    public static func build(states: [(id: String, state: AccountState)], pinnedID: String?) -> IconState {
        guard !states.isEmpty else { return .noAccounts }
        let allErrored = states.allSatisfy { entry in
            switch entry.state {
            case .error, .stale, .unreachable: true
            case .ok, .loading, .signedOut: false
            }
        }
        if allErrored { return .allErrored }

        if let pinnedID,
           let pinned = states.first(where: { $0.id == pinnedID }),
           case .ok(let snap) = pinned.state {
            let reading = RowPresentation.bindingReading(for: snap)
            return .normal(percent: reading.percent, tint: reading.tint, isWeekly: reading.isWeekly)
        }
        let readings = states.compactMap { entry -> BindingReading? in
            guard case .ok(let snap) = entry.state else { return nil }
            return RowPresentation.bindingReading(for: snap)
        }
        if let worst = readings.max(by: { lhs, rhs in
            if lhs.percent != rhs.percent { return lhs.percent < rhs.percent }
            return lhs.isWeekly && !rhs.isWeekly
        }) {
            return .normal(percent: worst.percent, tint: worst.tint, isWeekly: worst.isWeekly)
        }
        return .normal(percent: 0, tint: .normal, isWeekly: false)
    }
}
