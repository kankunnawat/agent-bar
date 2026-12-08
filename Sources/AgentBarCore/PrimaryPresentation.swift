import Foundation

/// Pure formatting helpers for the menu's account rows.
public enum PrimaryPresentation {
    public struct CompactCaption: Sendable, Equatable {
        public let text: String
        public let isHot: Bool

        public init(text: String, isHot: Bool) {
            self.text = text
            self.isHot = isHot
        }
    }

    /// Provider prefix for account rows ("Claude", "Codex"); nil
    /// when the account label already repeats the provider name ("Cursor",
    /// "Antigravity").
    public static func providerPrefix(for account: Account) -> String? {
        let provider = account.provider.displayName
        return account.label == provider ? nil : provider
    }

    /// Short today's cost for account rows: drops cents at $10+,
    /// omits zero so idle accounts stay quiet.
    public static func compactCostCaption(_ cost: UsageCost?) -> String? {
        guard let cost, cost.today >= 0.005 else { return nil }
        return cost.today >= 10
            ? String(format: "$%.0f", cost.today)
            : String(format: "$%.2f", cost.today)
    }

    /// Account row caption: risk projection takes priority; else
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
}
