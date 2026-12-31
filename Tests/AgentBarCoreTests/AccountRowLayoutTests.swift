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

    private func neededSize(
        _ state: AccountState, label: String, recommended: Bool = false,
        isOffline: Bool = false, offeredHeight: CGFloat = 1_000
    ) -> CGSize {
        let row = AccountRow(
            account: Account(provider: .claude, path: "/x", label: label, hidden: false), state: state)
        let view = AccountRowView(
            row: row, now: now, cost: UsageCost(today: 123.4, thirtyDay: 900), isPrimary: true,
            isRecommendedAlternative: recommended, alerts: AlertsConfig(), history: [],
            isOffline: isOffline, onTogglePrimary: {}, onRetry: {})
        return NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: MenuView.rowWidth, height: offeredHeight))
    }

    private func neededWidth(_ state: AccountState, label: String, recommended: Bool) -> CGFloat {
        neededSize(state, label: label, recommended: recommended).width
    }

    /// A failed refresh turns a one-line row into a two-line one while the
    /// menu window still has its old height. A row that gives up height there
    /// draws its message over the next row.
    @Test func twoLineRowKeepsItsHeightInAShortMenu() {
        let failed = AccountState.stale("token rejected — start antigravity in T3")
        let natural = neededSize(failed, label: "personal").height
        #expect(natural > MenuMetrics.rowHeight)
        #expect(neededSize(failed, label: "personal", offeredHeight: MenuMetrics.rowHeight).height == natural)
        // The message shows while one provider is down, never once per row offline.
        let noAnswer = AccountState.unreachable("The request timed out.")
        #expect(neededSize(noAnswer, label: "personal").height == natural)
        #expect(neededSize(noAnswer, label: "personal", isOffline: true).height == MenuMetrics.rowHeight)
        #expect(neededSize(.loading, label: "personal", offeredHeight: 0).height == MenuMetrics.rowHeight)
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
