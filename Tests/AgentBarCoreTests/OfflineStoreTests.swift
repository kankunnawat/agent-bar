@testable import AgentBar
@testable import AgentBarCore
import AppKit
import Foundation
import os
import Testing

/// What the menu shows as the network, one provider, or a login goes away.
/// Two Antigravity profiles stand in for two accounts that can fail apart.
@MainActor
@Suite final class OfflineStoreTests {
    /// What the fake network does, per account token; `nil` answers normally.
    struct Network: Sendable {
        var failures: [String: URLError.Code] = [:]
        var statusPage: URLError.Code?
        var httpStatus = 200
        var used = 0.25

        static func down(_ code: URLError.Code) -> Network {
            Network(failures: ["tok-a": code, "tok-b": code], statusPage: code)
        }
    }

    let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-offline-\(UUID().uuidString)")
    let network = OSAllocatedUnfairLock(initialState: Network())
    var transport: MockTransport!
    var store: UsageStore!

    init() throws {
        try writeToken("a", expiry: "2099-01-01T00:00:00Z")
        try writeToken("b", expiry: "2099-01-01T00:00:00Z")
        let network = network
        transport = MockTransport([{ @Sendable request in
            let now = network.withLock { $0 }
            let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
            if let code = token.map({ now.failures[$0] }) ?? now.statusPage { throw URLError(code) }
            let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":\#(1 - now.used)}]}"#
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(
                status: token == nil ? 200 : now.httpStatus, data: Data((isQuota ? quota : "{}").utf8))
        }])
        store = UsageStore(
            configStore: ConfigStore(url: home.appendingPathComponent("config.json")),
            transport: transport, home: home)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    private func writeToken(_ name: String, expiry: String) throws {
        let file = home.appendingPathComponent(
            ".t3/userdata/providers/antigravity/\(name)/\(AntigravityCredentials.tokenSubpath)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"token":{"access_token":"tok-\#(name)","expiry":"\#(expiry)"}}"#.utf8).write(to: file)
    }

    private func addCodexAccount(auth: String) throws {
        let codex = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try Data(auth.utf8).write(to: codex.appendingPathComponent("auth.json"))
        store.reloadAccounts()
    }

    private func refresh(_ change: Network) async {
        network.withLock { $0 = change }
        await store.refreshNow()
    }

    private func state(_ name: String) -> AccountState? {
        store.displayedRows.first { $0.account.path.hasSuffix("/\(name)") }?.state
    }

    private func used(_ name: String) -> Double? {
        guard case .ok(let snap)? = state(name) else { return nil }
        return snap.worstSession?.usedPercent
    }

    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
        .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff,
    ])
    func losingTheNetworkKeepsReadingsUntilItReturns(code: URLError.Code) async throws {
        await refresh(Network())
        let readAt = try #require(store.oldestReading)
        let refreshedAt = try #require(store.lastRefreshed)

        await refresh(.down(code))
        #expect(store.isOffline)
        #expect(used("a") == 25 && used("b") == 25)
        #expect(store.oldestReading == readAt)
        #expect(store.lastRefreshed == refreshedAt)

        await refresh(Network(used: 0.5))
        #expect(!store.isOffline)
        #expect(used("a") == 50 && used("b") == 50)
        #expect(try #require(store.lastRefreshed) > refreshedAt)
    }

    @Test func oneSilentProviderIsARowErrorNotOffline() async {
        await refresh(Network())
        await refresh(Network(failures: ["tok-b": .timedOut], used: 0.5))
        #expect(!store.isOffline)
        #expect(used("a") == 50)
        #expect(state("b") == .failed(URLError(.timedOut).localizedDescription))
    }

    /// With accounts on one provider only, its outage looks like no network
    /// until another host answers.
    @Test func everyAccountSilentIsNotOfflineWhileAnotherHostAnswers() async {
        await refresh(Network())
        await refresh(Network(failures: ["tok-a": .timedOut, "tok-b": .timedOut]))
        #expect(!store.isOffline)
        #expect(state("a") == .failed(URLError(.timedOut).localizedDescription))
    }

    /// A 429 also suppresses the next requests, so the offline refresh skips the row.
    @Test(arguments: [
        Network(failures: ["tok-b": .networkConnectionLost]), Network(httpStatus: 503), Network(httpStatus: 429),
    ])
    func readingSurvivesAFailureJustBeforeGoingOffline(failure: Network) async {
        await refresh(Network())
        await refresh(failure)
        #expect(used("b") == nil)
        await refresh(.down(.notConnectedToInternet))
        #expect(used("b") == 25)
    }

    /// The next request waits out Retry-After, so the row is not read again when
    /// the network returns. It must say so instead of passing off the old percent.
    @Test func rateLimitedRowSaysSoAgainOnceBackOnline() async {
        await refresh(Network())
        await refresh(Network(httpStatus: 429))
        let limited = state("b")
        await refresh(.down(.notConnectedToInternet))
        #expect(used("b") == 25)
        await refresh(Network(used: 0.95))
        #expect(!store.isOffline)
        #expect(state("b") == limited)
        #expect(store.iconState == .allErrored)
    }

    @Test(arguments: [true, false])
    func loginThatBreaksOfflineSaysSo(hadReading: Bool) async throws {
        if hadReading { await refresh(Network()) }
        let token = home.appendingPathComponent(
            ".t3/userdata/providers/antigravity/b/\(AntigravityCredentials.tokenSubpath)")
        try Data("not json".utf8).write(to: token)
        await refresh(.down(.notConnectedToInternet))
        guard case .error = state("b") else {
            Issue.record("expected an account problem, got \(String(describing: state("b")))")
            return
        }
    }

    @Test func unreadableCodexLoginIsAnAccountProblem() async throws {
        try addCodexAccount(auth: "{}")
        await refresh(.down(.notConnectedToInternet))
        #expect(state(".codex") == .error("auth.json has neither OPENAI_API_KEY nor tokens"))
    }

    @Test func signedOutAccountsNeedNoNetworkCheck() async throws {
        await refresh(Network()) // also spends the 5-minute status-page slot
        let before = transport.requests.count
        try FileManager.default.removeItem(at: home.appendingPathComponent(".t3/userdata/providers/antigravity/a"))
        try FileManager.default.removeItem(at: home.appendingPathComponent(".t3/userdata/providers/antigravity/b"))
        await refresh(.down(.notConnectedToInternet))
        #expect(!store.isOffline)
        #expect(transport.requests.count == before)
    }

    @Test func accountProblemStaysOnItsRowOffline() async {
        let rejected = AccountState.stale("token rejected — start antigravity in T3")
        await refresh(Network())
        await refresh(Network(httpStatus: 401))
        #expect(state("a") == rejected)
        await refresh(.down(.notConnectedToInternet))
        #expect(store.isOffline)
        #expect(state("a") == rejected)

        await store.refreshAccount(id: store.rows[0].id)
        #expect(store.rows[0].state == rejected)
    }

    /// An expired token sends no request, so only the status page can tell.
    @Test func tokenThatExpiresOfflineKeepsItsReading() async throws {
        await refresh(Network())
        try writeToken("a", expiry: "2020-01-01T00:00:00Z")
        try writeToken("b", expiry: "2020-01-01T00:00:00Z")
        await refresh(.down(.notConnectedToInternet))
        #expect(store.isOffline)
        #expect(used("a") == 25 && used("b") == 25)

        await refresh(Network())
        #expect(!store.isOffline)
        #expect(state("a") == .stale("token expired — start antigravity in T3"))
    }

    @Test func signingOutOfflineDropsTheReading() async throws {
        await refresh(Network())
        try FileManager.default.removeItem(at: home.appendingPathComponent(".t3/userdata/providers/antigravity/b"))
        await refresh(.down(.notConnectedToInternet))
        #expect(state("b") == .signedOut)
        #expect(used("a") == 25)
    }

    @Test func startingOfflineHasNoReadings() async {
        await refresh(.down(.notConnectedToInternet))
        #expect(store.isOffline)
        #expect(store.oldestReading == nil)
        #expect(store.lastRefreshed == nil)
    }

    @Test func retryThatReachesAServerRefreshesEveryRow() async {
        await refresh(Network())
        await refresh(.down(.notConnectedToInternet))
        network.withLock { $0 = Network(used: 0.5) }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(!store.isOffline)
        #expect(used("a") == 50 && used("b") == 50)
    }

    /// The new answer replaces the old account problem even though it is a 429.
    @Test func retryAnsweredWithARateLimitDropsTheOldProblem() async {
        await refresh(Network(httpStatus: 401))
        await refresh(.down(.notConnectedToInternet))
        network.withLock { $0 = Network(httpStatus: 429) }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(!store.isOffline)
        #expect(store.rows[0].state.isFailure)
    }

    @Test func retryDoesNotWaitOutARateLimit() async {
        await refresh(Network(httpStatus: 429))
        network.withLock { $0 = Network() }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(store.rows[0].state.isReading)
        #expect(store.rows[1].state.isFailure) // still suppressed
    }

    @Test func retryThatFindsNoNetworkGoesOffline() async {
        await refresh(Network())
        network.withLock { $0 = .down(.notConnectedToInternet) }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(store.isOffline)
        #expect(used("a") == 25 && used("b") == 25)
    }

    @Test func retryThatFindsNoNetworkRestoresTheOtherRows() async {
        await refresh(Network())
        await refresh(Network(failures: ["tok-a": .timedOut, "tok-b": .timedOut]))
        network.withLock { $0 = .down(.notConnectedToInternet) }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(used("a") == 25 && used("b") == 25)
    }

    @Test func alertsWaitForTheNetwork() async {
        var alerts = 0
        store.onAlerts = { alerts += $0.count }
        await refresh(Network(used: 0.5))
        store.updateConfig { $0.alerts.sessionThresholdPercent = 40 }
        await refresh(.down(.notConnectedToInternet))
        #expect(alerts == 0)
        await refresh(Network(used: 0.5))
        #expect(alerts > 0)
    }

    @Test func retriedRowStillAlerts() async {
        var alerts = 0
        store.onAlerts = { alerts += $0.count }
        await refresh(Network())
        store.updateConfig { $0.alerts.sessionThresholdPercent = 40 }
        network.withLock { $0 = Network(used: 0.5) }
        await store.refreshAccount(id: store.rows[0].id)
        #expect(alerts == 2) // one per account
    }

    @Test func menuBarIconDropsItsLiveColorOffline() {
        let critical = IconState.normal(percent: 95, tint: .critical, isWeekly: false)
        #expect(StatusIcon.color(state: critical, isOffline: false) == .systemRed)
        #expect(StatusIcon.color(state: critical, isOffline: true) == .secondaryLabelColor)
        #expect(IconStateBuilder.build(states: [("a", .failed("x"))], pinnedID: nil) == .allErrored)
    }

    @Test func offlineLineNamesTheDayOnceItIsNotToday() {
        let now = Date(timeIntervalSince1970: 1_751_500_000)
        let yesterday = now.addingTimeInterval(-86_400)
        let time = { (date: Date) in date.formatted(date: .omitted, time: .shortened) }
        let day = yesterday.formatted(.dateTime.weekday())
        #expect(RowPresentation.offlineLine(readingsFrom: nil, now: now) == "Offline")
        #expect(RowPresentation.offlineLine(readingsFrom: now, now: now) == "Offline · last readings from \(time(now))")
        let old = RowPresentation.offlineLine(readingsFrom: yesterday, now: now)
        #expect(old.contains(day) && old.contains(time(yesterday)))
    }
}
