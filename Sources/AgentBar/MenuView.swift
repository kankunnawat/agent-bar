import AgentBarCore
import SwiftUI

struct MenuView: View {
    let store: UsageStore
    @Environment(\.openSettings) private var openSettings

    static let width: CGFloat = 420
    static let horizontalPadding: CGFloat = 16
    /// Width each account row gets; rows must lay out within it.
    static let rowWidth = width - 2 * horizontalPadding

    var body: some View {
        let now = Date()
        let shown = store.shownRows
        let primaryRow = store.pinnedAccountID.flatMap { id in shown.first { $0.id == id } }
        let recommended = recommendedIDs(now: now)
        VStack(alignment: .leading, spacing: 12) {
            if shown.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No accounts found").font(.system(size: MenuMetrics.name)).foregroundStyle(.secondary)
                    Text("""
                        AgentBar looks for Claude, Codex, Cursor, and Antigravity sign-ins. \
                        Add a Claude or Codex folder manually in Settings.
                        """)
                        .font(.system(size: MenuMetrics.caption)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                // One flat list: the primary leads, marked only by its pin.
                VStack(alignment: .leading, spacing: MenuMetrics.rowGap) {
                    ForEach(primaryRow.map { [$0] } ?? []) { row in
                        accountRow(row, isPrimary: true, recommended: recommended, now: now)
                    }
                    ForEach(shown.filter { $0.id != primaryRow?.id }) { row in
                        accountRow(row, isPrimary: false, recommended: recommended, now: now)
                            .onDrag { NSItemProvider(object: row.id as NSString) }
                            .onDrop(of: [.text], delegate: RowDropDelegate(targetID: row.id, store: store))
                    }
                }
                .opacity(store.isOffline ? 0.6 : 1)
            }
            Divider()
            footer
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 14)
        .frame(width: Self.width)
    }

    private func recommendedIDs(now: Date) -> [Provider: String] {
        let states = store.displayedRows.map { (account: $0.account, state: $0.state) }
        var map: [Provider: String] = [:]
        for provider in Provider.allCases {
            if let id = RiskPresentation.recommendedAlternativeID(
                for: provider, among: states, alerts: store.config.alerts, now: now
            ) {
                map[provider] = id
            }
        }
        return map
    }

    private func accountRow(
        _ row: AccountRow, isPrimary: Bool, recommended: [Provider: String], now: Date
    ) -> some View {
        AccountRowView(
            row: row,
            now: now,
            cost: store.costByAccount[row.id],
            isPrimary: isPrimary,
            isRecommendedAlternative: recommended[row.account.provider] == row.id,
            alerts: store.config.alerts,
            history: store.historyByAccount[row.id] ?? [],
            isOffline: store.isOffline,
            onTogglePrimary: { store.setPinned(id: isPrimary ? nil : row.id) },
            onRetry: { Task { await store.refreshAccount(id: row.id) } })
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.isOffline {
                Label(RowPresentation.offlineLine(readingsFrom: store.oldestReading, now: Date()),
                      systemImage: "wifi.slash")
                    .font(.system(size: MenuMetrics.caption, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if Provider.allCases.contains(where: { store.statuses[$0]?.indicator.incidentDescription != nil }) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Provider.allCases, id: \.rawValue) { provider in
                        if let status = store.statuses[provider],
                           let incident = status.indicator.incidentDescription {
                            Label("\(provider.statusName) \(incident)",
                                  systemImage: status.indicator == .critical
                                      ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: MenuMetrics.caption, weight: .semibold))
                                .foregroundStyle(status.indicator == .critical ? .red : .orange)
                                .help(status.description)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                if let costLine = RowPresentation.footerCostLine(store.totalCost) {
                    Text(costLine)
                        .font(.system(size: MenuMetrics.caption)).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let last = store.lastRefreshed, !store.isOffline {
                    Text(last.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: MenuMetrics.caption)).monospacedDigit().foregroundStyle(.tertiary)
                        .help("Last refreshed")
                }
                Button {
                    Task { await store.refreshNow() }
                } label: {
                    if store.isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                    .buttonStyle(.borderless)
                    .disabled(store.isRefreshing)
                    .frame(width: 22)
                    .help("Refresh now")
                Button {
                    // LSUIElement apps are never "active", so the Settings
                    // window would open behind everything without this.
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.borderless)
                    .help("Quit AgentBar")
            }
        }
    }
}

/// The menu's one size table: every row, flag and footer reads its type and
/// meter sizes from here, so the whole menu scales from one place.
enum MenuMetrics {
    static let name: CGFloat = 14
    static let reading: CGFloat = 15
    static let readingColumn: CGFloat = 46
    static let caption: CGFloat = 12
    static let flag: CGFloat = 10
    static let pin: CGFloat = 9
    static let meterWidth: CGFloat = 92
    static let meterHeight: CGFloat = 6
    static let weeklyHeight: CGFloat = 3
    static let rowGap: CGFloat = 10
    static let rowHeight: CGFloat = 21
}

/// Reorders visually on hover-during-drag (standard SwiftUI move-on-entered
/// pattern); the single config write happens at performDrop.
private struct RowDropDelegate: DropDelegate {
    let targetID: String
    let store: UsageStore

    func dropEntered(info: DropInfo) {
        guard let provider = info.itemProviders(for: [.text]).first else { return }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let draggedID = object as? String, draggedID != targetID else { return }
            Task { @MainActor in
                store.previewMove(fromID: draggedID, toID: targetID)
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        Task { @MainActor in store.commitMove() }
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
