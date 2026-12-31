import AgentBarCore

/// Values the menu reads off the store's rows; no state of their own.
extension UsageStore {
    var shownRows: [AccountRow] {
        rows.filter { RowPresentation.isShown($0.account, state: $0.state) }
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
