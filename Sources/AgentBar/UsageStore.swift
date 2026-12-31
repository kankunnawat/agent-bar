import AgentBarCore
import Foundation
import Observation

struct AccountRow: Identifiable {
    let account: Account
    var state: AccountState
    var id: String { account.id }
}

@MainActor
@Observable
final class UsageStore {
    private(set) var rows: [AccountRow] = []
    private(set) var statuses: [Provider: ProviderStatus] = [:]
    private(set) var lastRefreshed: Date?
    private(set) var isRefreshing = false
    /// The last refresh found no network: rows hold their last readings.
    private(set) var isOffline = false
    private(set) var config: AppConfig
    private(set) var costByAccount: [String: UsageCost] = [:]
    private(set) var historyByAccount: [String: [HistoryEntry]] = [:]
    /// Per-account log-scan record cache, keyed by account id. Value type,
    /// snapshotted into each off-main scan task and merged back here.
    private var costCaches: [String: FileRecordCache] = [:]

    var onAlerts: (@Sendable @MainActor ([AlertEvent]) -> Void)?

    let configStore: ConfigStore
    private let transport: any HTTPTransport
    private let home: URL
    private let history: UsageHistoryStore
    private var alertEngine: AlertEngine
    private var retryAfterByAccount: [String: Date] = [:]
    /// Last good reading per account. It outlives a failed refresh, so a row
    /// can still show it once the Mac turns out to be offline.
    private var lastReadings: [String: UsageSnapshot] = [:]
    private var refreshCycle = 0
    private var loopTask: Task<Void, Never>?
    private var statusFetchedAt: Date?
    private var costFetchedAt: Date?
    private let tokenCache = ClaudeTokenCache()
    private let antigravityProbe: AntigravityCLIProbe?

    init(configStore: ConfigStore = ConfigStore(url: ConfigStore.defaultURL),
         transport: any HTTPTransport = URLSessionTransport(),
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         antigravityProbe: AntigravityCLIProbe? = nil) {
        self.configStore = configStore
        self.transport = transport
        self.home = home
        self.antigravityProbe = antigravityProbe
        self.history = UsageHistoryStore(home: home)
        let config = configStore.load()
        self.config = config
        self.alertEngine = AlertEngine(
            thresholdPercent: config.alerts.sessionThresholdPercent,
            weeklyThresholdPercent: config.alerts.weeklyThresholdPercent)
        reloadAccounts()
    }

    func start() {
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.reloadAccounts() // pick up account dirs created after launch
                await self.refreshNow()
                let interval = self.config.refreshIntervalSeconds
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func reloadAccounts() {
        var discovered = AccountDiscovery.discover(home: home)
        for manual in config.manualPaths
        where !discovered.contains(where: { $0.path == manual.path }) {
            discovered.append(DiscoveredAccount(provider: manual.provider, path: manual.path))
        }
        let existing = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.state) })
        let accounts = discovered.map { d -> Account in
            var account = Account(provider: d.provider, path: d.path, label: d.defaultLabel, hidden: false)
            if let override = config.accounts[account.id] {
                if let label = override.label { account.label = label }
                if let hidden = override.hidden { account.hidden = hidden }
            }
            return account
        }
        rows = RowPresentation.ordered(
            RowPresentation.baseOrdered(accounts), order: config.accountOrder, pinned: config.pinnedAccountID)
            .map { AccountRow(account: $0, state: existing[$0.id] ?? .initial(for: $0)) }
    }

    func updateConfig(_ mutate: (inout AppConfig) -> Void) {
        mutate(&config)
        alertEngine.thresholdPercent = config.alerts.sessionThresholdPercent
        alertEngine.weeklyThresholdPercent = config.alerts.weeklyThresholdPercent
        do { try configStore.save(config) } catch {
            Log.config.error("config save failed: \(error.localizedDescription, privacy: .public)")
        }
        reloadAccounts()
    }

    func refreshNow() async {
        isRefreshing = true
        defer { isRefreshing = false }
        refreshCycle += 1
        let cycle = refreshCycle
        let now = Date()
        let visible = rows.filter { !$0.account.hidden }
        let watched = ConnectivityTransport(transport)
        let ctx = FetchContext(
            homePath: home.path, transport: watched, now: now,
            cache: tokenCache, antigravityProbe: antigravityProbe)
        retryAfterByAccount = retryAfterByAccount.filter { $0.value > now }
        let suppressed = retryAfterByAccount

        // Third tuple element: retry-after date when the account was rate limited.
        let results = await withTaskGroup(of: (String, AccountState, Date?).self) { group in
            for row in visible {
                if suppressed[row.id] != nil {
                    continue // keep previous state while rate-limit suppressed
                }
                let account = row.account
                group.addTask {
                    await Self.fetchState(for: account, context: ctx)
                }
            }
            var collected: [String: (AccountState, Date?)] = [:]
            for await (id, state, retryAfter) in group { collected[id] = (state, retryAfter) }
            return collected
        }
        let offline = visible.isEmpty
            ? isOffline : await foundOffline(watched, visible: visible, states: results.values.map(\.0))
        // A newer refresh started meanwhile; its answer is the current one.
        guard cycle == refreshCycle else { return }
        isOffline = offline
        apply(results)
        if !isOffline { lastRefreshed = now }
        await recordHistory(results: results, now: now)
        Log.fetch.debug("refresh cycle: \(visible.count) accounts")

        // Status pages every 5 minutes.
        if !isOffline, statusFetchedAt.map({ now.timeIntervalSince($0) > 300 }) ?? true {
            statusFetchedAt = now
            for provider in Provider.allCases {
                statuses[provider] = await StatusFetcher.fetch(provider: provider, transport: transport)
            }
        }

        await scanCostsIfDue(visible: visible, now: now)

        if config.alerts.enabled, !isOffline {
            let alertRows = shownRows.map { (account: $0.account, state: $0.state) }
            let events = alertEngine.evaluate(alertRows, now: now)
            if !events.isEmpty { onAlerts?(events) }
        }
    }

    /// Whether the refresh that used `watched` found the Mac offline. When no
    /// server answered and no error settles it, a public status page does: one
    /// from a provider that did not just fail, when there is one.
    private func foundOffline(
        _ watched: ConnectivityTransport, visible: [AccountRow], states: [AccountState]
    ) async -> Bool {
        if watched.connectivity == .unknown {
            // `agy` reaches Google itself, outside `watched`.
            if states.contains(where: { if case .ok = $0 { true } else { false } }) { return false }
            let failed = Set(visible.map(\.account.provider))
            let other = Provider.allCases.first { StatusFetcher.url(for: $0) != nil && !failed.contains($0) }
            _ = await StatusFetcher.fetch(provider: other ?? .claude, transport: watched)
        }
        return watched.connectivity != .online
    }

    private func apply(_ results: [String: (AccountState, Date?)]) {
        for index in rows.indices {
            let id = rows[index].id
            guard let (state, retryAfter) = results[id] else { continue }
            rows[index].state = resolve(state, for: id, previous: rows[index].state)
            if let retryAfter { retryAfterByAccount[id] = retryAfter }
        }
        restoreReadingsIfOffline()
    }

    /// Rows this refresh skipped or did not cover may still show an earlier failure.
    private func restoreReadingsIfOffline() {
        guard isOffline else { return }
        for index in rows.indices {
            if case .failed = rows[index].state, let snap = lastReadings[rows[index].id] {
                rows[index].state = .ok(snap)
            }
        }
    }

    private func resolve(_ state: AccountState, for id: String, previous: AccountState) -> AccountState {
        switch state {
        case .ok(let snap): lastReadings[id] = snap
        case .signedOut: lastReadings[id] = nil // the next login may be another account
        case .loading, .stale, .error, .failed: break
        }
        return state.resolved(previous: previous, lastReading: lastReadings[id], isOffline: isOffline)
    }

    /// Persist worst-window percents for accounts this cycle actually refreshed
    /// (suppressed/stale rows record nothing; re-recording is max-idempotent).
    private func recordHistory(results: [String: (AccountState, Date?)], now: Date) async {
        for (id, result) in results {
            guard case .ok(let snap) = result.0 else { continue }
            historyByAccount[id] = await history.record(
                accountID: id,
                session: snap.worstSession?.usedPercent,
                weekly: snap.worstWeekly?.usedPercent,
                at: now)
        }
    }

    /// Local-log cost scan every 10 minutes — logs change slowly, and the
    /// scan is filesystem work that must never block the UI, so it runs
    /// in nonisolated child tasks off the main actor.
    private func scanCostsIfDue(visible: [AccountRow], now: Date) async {
        guard costFetchedAt.map({ now.timeIntervalSince($0) > 600 }) ?? true else { return }
        costFetchedAt = now
        let accounts = visible.map(\.account)
        let caches = costCaches
        let results = await withTaskGroup(of: (String, UsageCost, FileRecordCache).self) { group in
            for account in accounts {
                let cache = caches[account.id] ?? [:]
                group.addTask {
                    let result = UsageCostFetcher.cost(for: account, now: now, cache: cache)
                    return (account.id, result.cost, result.cache)
                }
            }
            // swiftlint:disable:next large_tuple
            var collected: [(String, UsageCost, FileRecordCache)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        for (id, cost, cache) in results {
            costByAccount[id] = cost
            costCaches[id] = cache
        }
    }

    var pinnedAccountID: String? { config.pinnedAccountID }

    func setPinned(id: String?) {
        updateConfig { $0.pinnedAccountID = id }
    }

    /// Visually reorders rows while a drag hovers a target; nothing is
    /// persisted until commitMove (a cancelled drag leaves the preview order
    /// on screen until the next config-driven rescan — accepted tradeoff).
    func previewMove(fromID: String, toID: String) {
        guard fromID != toID,
              let from = rows.firstIndex(where: { $0.id == fromID }),
              let to = rows.firstIndex(where: { $0.id == toID }) else { return }
        rows.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    /// Persists the order produced by previewMove when the drag drops.
    func commitMove() {
        let order = RowPresentation.persistedOrder(
            visual: rows.map(\.id), pinned: config.pinnedAccountID, previousOrder: config.accountOrder)
        updateConfig { $0.accountOrder = order }
    }

    /// Single-account refresh (used by "click to retry" rows).
    func refreshAccount(id: String) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let account = rows[index].account
        let previous = rows[index].state
        let wasOffline = isOffline
        rows[index].state = .loading
        // Manual retry forces a fresh keychain read (e.g. after the user opened
        // Claude to refresh, or granted keychain access).
        if account.provider == .claude {
            let service = ClaudeKeychain.serviceName(forConfigDir: account.path, homeDir: home.path)
            await tokenCache.invalidate(service: service)
        }
        let watched = ConnectivityTransport(transport)
        let ctx = FetchContext(
            homePath: home.path, transport: watched, now: Date(),
            cache: tokenCache, antigravityProbe: antigravityProbe)
        let (state, retryAfter) = await Self.fetchStateOnly(for: account, context: ctx)
        // One silent host proves nothing about the Mac; leave that to the full refresh.
        if watched.connectivity != .unknown { isOffline = watched.connectivity == .offline }
        if let refreshedIndex = rows.firstIndex(where: { $0.id == id }) {
            rows[refreshedIndex].state = resolve(state, for: id, previous: previous)
            restoreReadingsIfOffline()
            retryAfterByAccount[id] = retryAfter // nil clears stale rate-limit suppression
        }
        await recordHistory(results: [id: (state, retryAfter)], now: Date())
        // The network is back: every other row still holds its offline reading.
        if wasOffline, !isOffline { await refreshNow() }
    }
}
