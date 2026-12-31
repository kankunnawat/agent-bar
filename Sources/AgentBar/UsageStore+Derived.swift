import AgentBarCore
import Foundation

/// Values the views read off the store's rows; no state of their own.
extension UsageStore {
    /// Every account as the menu and Settings show it; `rows` holds the facts.
    var displayedRows: [AccountRow] {
        rows.map { row in
            var row = row
            row.state = retrying.contains(row.id)
                ? .loading : row.state.shown(lastReading: lastReadings[row.id], isOffline: isOffline)
            return row
        }
    }

    var shownRows: [AccountRow] {
        displayedRows.filter { RowPresentation.isShown($0.account, state: $0.state) }
    }

    /// Age of the numbers on screen: the oldest one, so the menu never claims
    /// a reading is fresher than it is.
    var oldestReading: Date? {
        shownRows.compactMap { row -> Date? in
            guard case .ok(let snap) = row.state else { return nil }
            return snap.fetchedAt
        }.min()
    }

    /// Combined API-rate estimate across visible accounts, for the footer.
    var totalCost: UsageCost {
        shownRows
            .compactMap { costByAccount[$0.id] }
            .reduce(.zero, +)
    }

    var iconState: IconState {
        IconStateBuilder.build(
            states: shownRows.map { ($0.id, $0.state) },
            pinnedID: config.pinnedAccountID)
    }
}
