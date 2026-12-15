import Foundation
import Testing
@testable import AgentBar
@testable import AgentBarCore

/// The Antigravity row through the real store, with a temp home and a mock
/// transport: discovery, label, initial state, and the token-state messages.
@MainActor
@Suite struct AntigravityStoreTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-agy-store-\(UUID().uuidString)")
    var providerDir: URL { home.appendingPathComponent(".t3/userdata/providers/antigravity") }

    private func makeStore(transport: MockTransport = MockTransport(status: 200, json: "{}")) throws -> UsageStore {
        try FileManager.default.createDirectory(at: providerDir, withIntermediateDirectories: true)
        return UsageStore(
            configStore: ConfigStore(url: home.appendingPathComponent("config.json")),
            transport: transport, home: home)
    }

    private func writeToken(expiry: String, subpath: String = AntigravityCredentials.tokenSubpath) throws {
        let file = providerDir.appendingPathComponent("a1b2/\(subpath)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"token":{"access_token":"fake-access","refresh_token":"fake-refresh","expiry":"\#(expiry)"}}"#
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

    @Test func rejectedTokenIsStale() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(expiry: "2099-01-01T00:00:00Z")
        let store = try makeStore(transport: MockTransport(status: 403, json: "{}"))
        #expect(try await refreshedState(store) == .stale("token rejected — start antigravity in T3"))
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

        let token = root.appendingPathComponent("a1b2/\(AntigravityCredentials.tokenSubpath)")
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
