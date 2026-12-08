@testable import AgentBar
import AgentBarCore
import Foundation
import SwiftUI
import Testing

/// A row wider than the menu is centred and clipped at both edges, so every
/// row state must lay out within the menu's row width.
@MainActor
@Suite struct AccountRowLayoutTests {
    let now = Date(timeIntervalSince1970: 1_751_500_000)

    private func neededWidth(_ state: AccountState, label: String, recommended: Bool) -> CGFloat {
        let row = AccountRow(
            account: Account(provider: .claude, path: "/x", label: label, hidden: false), state: state)
        let view = AccountRowView(
            row: row, now: now, cost: UsageCost(today: 123.4, thirtyDay: 900), isPrimary: true,
            isRecommendedAlternative: recommended, alerts: AlertsConfig(), history: [],
            onTogglePrimary: {}, onRetry: {})
        return NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: MenuView.rowWidth, height: 1_000)).width
    }

    @Test(arguments: ["work", "a-very-long-account-name-someone-typed-in-settings"])
    func rowsFitTheMenuWidth(label: String) {
        // Weekly binds and the session projects full: the WK flag plus a hot caption.
        let hot = UsageSnapshot(
            session: RateWindow(usedPercent: 85, resetsAt: now.addingTimeInterval(WindowKind.session.duration / 2)),
            weekly: RateWindow(usedPercent: 95, resetsAt: now.addingTimeInterval(300_000)),
            fetchedAt: now)
        let calm = UsageSnapshot(
            session: nil, weekly: RateWindow(usedPercent: 40, resetsAt: now.addingTimeInterval(80_000)),
            fetchedAt: now)
        let states: [AccountState] = [
            .ok(hot), .ok(calm), .loading,
            .stale("token expired — start antigravity in T3"),
            .error("two different accounts share this folder's Keychain slots; sign in again"),
        ]
        for (index, state) in states.enumerated() {
            #expect(neededWidth(state, label: label, recommended: false) <= MenuView.rowWidth, "state \(index)")
        }
        // NEXT marks only an account with safe headroom, so it never meets a hot caption.
        #expect(neededWidth(.ok(calm), label: label, recommended: true) <= MenuView.rowWidth)
    }
}
