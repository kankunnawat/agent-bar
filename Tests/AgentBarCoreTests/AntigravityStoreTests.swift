import Foundation
import os
import Testing
@testable import AgentBar
@testable import AgentBarCore

/// The Antigravity row through the real store, with a temp home and a mock
/// transport: discovery, label, initial state, and the token-state messages.
@MainActor
@Suite struct AntigravityStoreTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-agy-store-\(UUID().uuidString)")
    var providerDir: URL { home.appendingPathComponent(".t3/userdata/providers/antigravity") }

    private func makeStore(
        transport: MockTransport = MockTransport(status: 200, json: "{}"),
        profiles: [String] = ["a1b2"],
        antigravityProbe: AntigravityCLIProbe? = nil
    ) throws -> UsageStore {
        for profile in profiles {
            try FileManager.default.createDirectory(
                at: providerDir.appendingPathComponent(profile), withIntermediateDirectories: true)
        }
        return UsageStore(
            configStore: ConfigStore(url: home.appendingPathComponent("config.json")),
            transport: transport, home: home, antigravityProbe: antigravityProbe)
    }

    private func writeToken(
        expiry: String,
        profile: String = "a1b2",
        access: String = "fake-access",
        subpath: String = AntigravityCredentials.tokenSubpath
    ) throws {
        let file = providerDir.appendingPathComponent("\(profile)/\(subpath)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"token":{"access_token":"\#(access)","refresh_token":"fake-refresh","expiry":"\#(expiry)"}}"#
        try Data(json.utf8).write(to: file)
    }

    /// The row's state after a single-account refresh.
    private func refreshedState(_ store: UsageStore) async throws -> AccountState {
        let row = try #require(store.rows.first)
        await store.refreshAccount(id: row.id)
        return try #require(store.rows.first).state
    }

    @Test func rowIsLabelledAntigravityAndStartsSignedOutWithoutAToken() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try makeStore()
        #expect(store.rows.map(\.account.label) == ["Antigravity"])
        #expect(store.rows.map(\.account.provider) == [.antigravity])
        #expect(store.rows.first?.state == .signedOut)
        #expect(store.shownRows.isEmpty)
    }

    @Test func rowListsAfterClaudeWithoutASavedOrder() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
        let store = try makeStore()
        #expect(store.rows.map(\.account.provider) == [.claude, .antigravity])
    }

    @Test func liveTokenFetchesQuota() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00.000001+07:00")
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.75,"resetTime":"2099-01-01T00:00:00Z"}]}"#
        let store = try makeStore(transport: MockTransport([{ request in
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(status: 200, data: Data((isQuota ? quota : "{}").utf8))
        }]))
        #expect(store.rows.first?.state == .loading)
        guard case .ok(let snap) = try await refreshedState(store) else {
            Issue.record("expected an ok row")
            return
        }
        #expect(snap.worstSession?.label == "Gemini")
        #expect(snap.worstSession?.usedPercent == 25)
    }

    @Test func liveUsageHomeTokenFetchesWhenACPTokenIsExpired() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z")
        try writeToken(
            expiry: "2099-01-01T00:00:00.000001+07:00",
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.75,"resetTime":"2099-01-01T00:00:00Z"}]}"#
        let store = try makeStore(transport: MockTransport([{ request in
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(status: 200, data: Data((isQuota ? quota : "{}").utf8))
        }]))
        guard case .ok(let snap) = try await refreshedState(store) else {
            Issue.record("expected an ok row")
            return
        }
        #expect(snap.worstSession?.label == "Gemini")
        #expect(snap.worstSession?.usedPercent == 25)
    }

    @Test func expiredTokenIsStaleWithoutARequest() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z")
        let transport = MockTransport(status: 200, json: "{}")
        let store = try makeStore(transport: transport)
        #expect(try await refreshedState(store) == .stale("token expired — start antigravity in T3"))
        #expect(transport.requests.isEmpty)
    }

    @Test func expiredTokenFetchesViaCLIProbeAndLoadsPlanLabel() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z", access: "expired-tok")
        let transport = MockTransport([{ request in
            #expect(request.url?.absoluteString.hasSuffix(":loadCodeAssist") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh-tok")
            return HTTPResponse(status: 200, data: Data(#"{"paidTier":{"name":"Google AI Ultra"}}"#.utf8))
        }])
        let probe: AntigravityCLIProbe = { tokenURL, now in
            #expect(tokenURL.lastPathComponent == "antigravity-oauth-token")
            let snap = UsageSnapshot(
                session: nil, weekly: nil,
                scopedSession: [RateWindow(usedPercent: 10, resetsAt: nil, label: "Gemini")],
                scopedWeekly: [RateWindow(usedPercent: 40, resetsAt: nil, label: "Gemini")],
                fetchedAt: now)
            let refreshed = AntigravityCredentials(accessToken: "fresh-tok", expiresAt: now.addingTimeInterval(3600))
            return AntigravityCLIResult(snapshot: snap, refreshedCredentials: refreshed)
        }
        let store = try makeStore(transport: transport, antigravityProbe: probe)
        guard case .ok(let snap) = try await refreshedState(store) else {
            Issue.record("expected an ok row")
            return
        }
        #expect(snap.worstSession?.usedPercent == 10)
        #expect(snap.worstWeekly?.usedPercent == 40)
        #expect(snap.planLabel == "Google AI Ultra")
    }

    @Test func cliProbeUnauthorizedWithFreshTokenDoesNotFallBackToHTTP() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let transport = MockTransport(status: 200, json: "{}")
        let store = try makeStore(transport: transport, antigravityProbe: { _, _ in throw FetchError.unauthorized })
        #expect(try await refreshedState(store) == .stale("token rejected — start antigravity in T3"))
        #expect(transport.requests.isEmpty)
    }

    /// `agy` says "please sign in" for an expired token whether Google refused
    /// it or the Mac is offline, so only a real refusal may read "rejected".
    @Test func cliProbeUnauthorizedWithExpiredTokenOfflineReportsOffline() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z")
        let store = try makeStore(
            transport: MockTransport([{ _ in throw URLError(.notConnectedToInternet) }]),
            antigravityProbe: { _, _ in throw FetchError.unauthorized })
        #expect(try await refreshedState(store) == .offline)
    }

    /// Losing the network keeps the last readings and their time, instead of
    /// replacing every row with the same error.
    @Test func goingOfflineKeepsTheLastReadingUntilTheNetworkReturns() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let online = OSAllocatedUnfairLock(initialState: true)
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.75,"resetTime":"2099-01-01T00:00:00Z"}]}"#
        let store = try makeStore(transport: MockTransport([{ request in
            guard online.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(status: 200, data: Data((isQuota ? quota : "{}").utf8))
        }]))
        await store.refreshNow()
        let lastReading = try #require(store.rows.first).state
        let lastRefreshed = try #require(store.lastRefreshed)
        guard case .ok = lastReading else {
            Issue.record("expected an ok row")
            return
        }

        online.withLock { $0 = false }
        await store.refreshNow()
        #expect(store.isOffline)
        #expect(store.rows.first?.state == lastReading)
        #expect(store.lastRefreshed == lastRefreshed)

        online.withLock { $0 = true }
        await store.refreshNow()
        #expect(!store.isOffline)
        #expect(try #require(store.lastRefreshed) > lastRefreshed)
    }

    @Test func cliProbeUnauthorizedWithExpiredTokenOnlineIsRejected() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z")
        let store = try makeStore(
            transport: MockTransport(status: 401, json: "{}"),
            antigravityProbe: { _, _ in throw FetchError.unauthorized })
        #expect(try await refreshedState(store) == .stale("token rejected — start antigravity in T3"))
    }

    @Test func cliProbeTransientFailureWithExpiredTokenSurfacesError() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2020-01-01T00:00:00Z")
        let transport = MockTransport(status: 200, json: "{}")
        let store = try makeStore(transport: transport, antigravityProbe: { _, _ in
            throw FetchError.decoding("antigravity CLI timed out")
        })
        #expect(try await refreshedState(store) == .error("unexpected response: antigravity CLI timed out"))
        #expect(transport.requests.isEmpty)
    }

    @Test func cliProbeReturningNilFallsBackToHTTPWhenTokenIsFresh() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.75,"resetTime":"2099-01-01T00:00:00Z"}]}"#
        let transport = MockTransport([{ request in
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(status: 200, data: Data((isQuota ? quota : "{}").utf8))
        }])
        let store = try makeStore(transport: transport, antigravityProbe: { _, _ in nil })
        guard case .ok(let snap) = try await refreshedState(store) else {
            Issue.record("expected HTTP fallback when probe returns nil")
            return
        }
        #expect(snap.worstSession?.usedPercent == 25)
    }

    @Test func cliProbeTransientFailureFallsBackToHTTPWhenTokenIsFresh() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let quota = #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":0.6,"resetTime":"2099-01-01T00:00:00Z"}]}"#
        let transport = MockTransport([{ request in
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            return HTTPResponse(status: 200, data: Data((isQuota ? quota : "{}").utf8))
        }])
        let store = try makeStore(transport: transport, antigravityProbe: { _, _ in
            throw FetchError.decoding("antigravity CLI timed out")
        })
        guard case .ok(let snap) = try await refreshedState(store) else {
            Issue.record("expected HTTP fallback to succeed")
            return
        }
        #expect(snap.worstSession?.usedPercent == 40)
    }

    @Test func rejectedTokenIsStale() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let store = try makeStore(transport: MockTransport(status: 403, json: "{}"))
        #expect(try await refreshedState(store) == .stale("token rejected — start antigravity in T3"))
    }

    @Test func multipleAccountsFetchIndependentlyAndHideSignedOutOnes() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let hash1 = "ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32"
        let hash2 = "a788ba1aa16a78b676d95b9655e3abb812f95f29db4cb606e395be1b79e8a152"
        let settings = """
        {"providerInstances":{
          "antigravity":{"driver":"antigravity","displayName":"AGY-1"},
          "antigravity_antigravity_2":{"driver":"antigravity","displayName":"AGY-2"}
        }}
        """
        try FileManager.default.createDirectory(at: providerDir, withIntermediateDirectories: true)
        try Data(settings.utf8).write(to: home.appendingPathComponent(".t3/userdata/settings.json"))
        try writeToken(expiry: "2099-01-01T00:00:00Z", profile: hash1, access: "tok-1")

        let transport = MockTransport([{ request in
            let isQuota = request.url?.absoluteString.hasSuffix(":retrieveUserQuota") == true
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let remaining = auth == "Bearer tok-1" ? "0.8" : "0.4"
            let body = isQuota
                ? #"{"buckets":[{"modelId":"gemini-3-pro","remainingFraction":\#(remaining),"resetTime":"2099-01-01T00:00:00Z"}]}"#
                : "{}"
            return HTTPResponse(status: 200, data: Data(body.utf8))
        }])
        let store = try makeStore(transport: transport, profiles: [hash1, hash2])
        #expect(store.rows.map(\.account.label) == ["AGY-1", "AGY-2"])
        // AGY-2 has no token yet -> starts signedOut and hidden from shownRows.
        #expect(store.shownRows.map(\.account.label) == ["AGY-1"])

        // Once AGY-2 gets its own token file, refresh brings both rows live with distinct quotas.
        try writeToken(expiry: "2099-01-01T00:00:00Z", profile: hash2, access: "tok-2")
        await store.refreshNow()
        #expect(store.shownRows.map(\.account.label) == ["AGY-1", "AGY-2"])
        let usedByLabel = Dictionary(uniqueKeysWithValues: store.shownRows.compactMap { row -> (String, Int)? in
            guard case .ok(let snap) = row.state, let pct = snap.worstSession?.usedPercent else { return nil }
            return (row.account.label, Int(pct.rounded()))
        })
        #expect(usedByLabel == ["AGY-1": 20, "AGY-2": 60])
    }
}

@Suite struct InitialAccountStateTests {
    @Test func appRowsWithoutALoginStartSignedOut() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-initial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func state(_ provider: Provider) -> AccountState {
            AccountState.initial(for: Account(provider: provider, path: root.path, label: "x", hidden: false))
        }
        #expect(state(.antigravity) == .signedOut)
        #expect(state(.cursor) == .signedOut)
        #expect(state(.claude) == .loading)
        #expect(state(.codex) == .loading)

        let token = root.appendingPathComponent(AntigravityCredentials.tokenSubpath)
        try FileManager.default.createDirectory(at: token.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: token)
        #expect(state(.antigravity) == .loading) // a broken login surfaces on the first refresh
    }
}

@Suite struct BaseRowOrderTests {
    @Test func antigravityListsAfterExistingProviders() {
        func acct(_ provider: Provider, _ label: String) -> Account {
            Account(provider: provider, path: "/\(provider.rawValue)/\(label)", label: label, hidden: false)
        }
        let result = RowPresentation.baseOrdered([
            acct(.antigravity, "Antigravity"), acct(.cursor, "Cursor"), acct(.claude, "work"),
            acct(.codex, "default"), acct(.claude, "default"),
        ])
        #expect(result.map(\.provider) == [.claude, .claude, .codex, .cursor, .antigravity])
        #expect(result.map(\.label) == ["default", "work", "default", "Cursor", "Antigravity"])
    }
}
