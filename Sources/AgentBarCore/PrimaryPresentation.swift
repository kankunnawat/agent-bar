import Foundation

/// Pure formatting helpers for the primary hero readout and compact secondary
/// rows when a primary account is pinned.
public enum PrimaryPresentation {
    public struct CompactCaption: Sendable, Equatable {
        public let text: String
        public let isHot: Bool

        public init(text: String, isHot: Bool) {
            self.text = text
            self.isHot = isHot
        }
    }

    /// Provider prefix for compact secondary rows ("Claude", "Codex"); nil
    /// when the account label already repeats the provider name ("Cursor",
    /// "Antigravity").
    public static func providerPrefix(for account: Account) -> String? {
        let provider = account.provider.displayName
        return account.label == provider ? nil : provider
    }

    /// Short today's cost for compact secondary rows: drops cents at $10+,
    /// omits zero so idle accounts stay quiet.
    public static func compactCostCaption(_ cost: UsageCost?) -> String? {
        guard let cost, cost.today >= 0.005 else { return nil }
        return cost.today >= 10
            ? String(format: "$%.0f", cost.today)
            : String(format: "$%.2f", cost.today)
    }

    /// Compact secondary row caption: risk projection takes priority; else
    /// joins today's short cost and the binding window's reset countdown
    /// ("$27 · 3:49"). Never pairs a session reset with a weekly reading.
    public static func compactCaption(
        for snap: UsageSnapshot,
        cost: UsageCost?,
        alerts: AlertsConfig,
        now: Date
    ) -> CompactCaption? {
        if let risk = RiskPresentation.caption(for: snap, alerts: alerts, now: now) {
            return CompactCaption(text: risk, isHot: true)
        }
        let reading = RowPresentation.bindingReading(for: snap)
        let parts = [
            compactCostCaption(cost),
            RowPresentation.bindingResetCaption(for: snap, reading: reading, now: now),
        ].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return CompactCaption(text: parts.joined(separator: " · "), isHot: false)
    }

    /// Dimension label beside a hero gauge ("5h", "wk", "api mo", "Grok wk",
    /// "Claude/GPT 5h"). Includes any pool label so scoped pools stay named
    /// and 5h/wk gauges sharing one pool remain distinct.
    public static func gaugeLabel(for window: RateWindow, kind: WindowKind) -> String {
        let defaultUnit = kind == .session ? "5h" : "wk"
        let unit = window.periodLabel ?? defaultUnit
        if let label = window.label {
            return "\(label) \(unit)"
        }
        return unit
    }

    /// Secondary pools not already shown as the hero's main 5h/wk gauges
    /// (e.g. "Fable wk 69%", "all wk 71%", or "Gemini 5h 85% (FULL 0:10)" when
    /// a non-worst pool projects full), followed by `spendSummary` when present.
    public static func heroScopedSummary(
        _ snap: UsageSnapshot,
        alerts: AlertsConfig,
        now: Date
    ) -> CompactCaption? {
        let session = secondaryPoolSummaries(in: snap, kind: .session, alerts: alerts, now: now)
        let weekly = secondaryPoolSummaries(in: snap, kind: .weekly, alerts: alerts, now: now)
        var items = session.items + weekly.items
        if let spend = snap.spendSummary {
            items.append(spend)
        }
        guard !items.isEmpty else { return nil }
        return CompactCaption(
            text: items.joined(separator: " · "),
            isHot: session.hasRisk || weekly.hasRisk)
    }

    private struct ResetEntry {
        let window: RateWindow
        let kind: WindowKind
        let resetsAt: Date
    }

    /// Long-horizon reset summary for the hero footer. Includes a ≥24h
    /// session reset (e.g. Cursor's monthly cycle, omitted from the gauge row)
    /// and any weekly reset, using gauge labels whenever a pool is named or
    /// both lines appear so Antigravity and Cursor resets stay unambiguous.
    public static func heroResetSummary(
        _ snap: UsageSnapshot,
        now: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        var entries: [ResetEntry] = []
        if let session = snap.worstSession,
           let resets = session.resetsAt,
           resets.timeIntervalSince(now) >= 24 * 3600 {
            entries.append(ResetEntry(window: session, kind: .session, resetsAt: resets))
        }
        if let weekly = snap.worstWeekly, let resets = weekly.resetsAt {
            entries.append(ResetEntry(window: weekly, kind: .weekly, resetsAt: resets))
        }
        guard !entries.isEmpty else { return nil }
        let parts = entries.map { entry -> String in
            let when = Aggregation.countdown(
                to: entry.resetsAt, from: now, timeZone: timeZone, locale: locale)
            let isNamed = entry.window.label != nil || entry.window.periodLabel != nil
            if isNamed || entries.count > 1 {
                return "\(gaugeLabel(for: entry.window, kind: entry.kind)) resets \(when)"
            }
            return "resets \(when)"
        }
        return parts.joined(separator: " · ")
    }

    private static func secondaryPoolSummaries(
        in snap: UsageSnapshot,
        kind: WindowKind,
        alerts: AlertsConfig,
        now: Date
    ) -> (items: [String], hasRisk: Bool) {
        let unscoped = kind == .session ? snap.session : snap.weekly
        let scoped = kind == .session ? snap.scopedSession : snap.scopedWeekly
        let worst = kind == .session ? snap.worstSession : snap.worstWeekly
        let defaultUnit = kind == .session ? "5h" : "wk"
        guard !scoped.isEmpty else { return ([], false) }

        var items: [String] = []
        var hasRisk = false
        func append(_ window: RateWindow, name: String) {
            var text = "\(name) \(Int(window.usedPercent))%"
            if let risk = RiskPresentation.windowCaption(for: window, kind: kind, alerts: alerts, now: now) {
                text += " (\(risk))"
                hasRisk = true
            }
            items.append(text)
        }

        let worstIsScoped = worst != unscoped
        if worstIsScoped, let unscoped {
            append(unscoped, name: "all \(unscoped.periodLabel ?? defaultUnit)")
        }
        var skippedWorst = !worstIsScoped
        for window in scoped {
            if !skippedWorst && window == worst {
                skippedWorst = true
                continue
            }
            append(window, name: gaugeLabel(for: window, kind: kind))
        }
        return (items, hasRisk)
    }
}
