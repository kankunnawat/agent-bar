@testable import AgentBar
@testable import AgentBarCore
import Foundation
import os
import Testing

/// `agy` can hold a refresh for seconds. Its late answer must not undo what a
/// newer refresh already found.
@MainActor
@Suite final class RefreshRaceTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-race-\(UUID().uuidString)")
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let gate = AsyncStream<Void>.makeStream()
    var store: UsageStore!

    /// One account. The first probe reads 50% at once, the second waits for the
    /// gate and then finds no network, and every later one reads 50% again.
    init() throws {
        let file = home.appendingPathComponent(
            ".t3/userdata/providers/antigravity/a/\(AntigravityCredentials.tokenSubpath)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"token":{"access_token":"tok","expiry":"2099-01-01T00:00:00Z"}}"#.utf8).write(to: file)
        let calls = calls, waiting = gate.stream
        store = UsageStore(
            configStore: ConfigStore(url: home.appendingPathComponent("config.json")),
            transport: MockTransport([{ @Sendable _ in throw URLError(.notConnectedToInternet) }]),
            home: home,
            antigravityProbe: { _, now in
                let call = calls.withLock { count in
                    count += 1
                    return count
                }
                if call == 2 {
                    for await _ in waiting {}
                    return nil
                }
                return AntigravityCLIResult(
                    snapshot: UsageSnapshot(
                        session: RateWindow(usedPercent: 50, resetsAt: nil), weekly: nil, fetchedAt: now),
                    refreshedCredentials: AntigravityCredentials(accessToken: "x", expiresAt: .distantPast))
            })
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    private func overtake(
        showing expected: AccountState? = nil, _ slow: @escaping @MainActor () async -> Void
    ) async throws {
        await store.refreshNow()
        let task = Task { await slow() }
        while calls.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        if let expected { #expect(store.displayedRows[0].state == expected) }
        await store.refreshNow()
        let read = store.rows[0].state
        #expect(read.isReading)
        gate.continuation.finish()
        await task.value
        #expect(store.rows[0].state == read)
        #expect(!store.isOffline)
    }

    @Test func slowRefreshDoesNotOverrideANewerOne() async throws {
        try await overtake { [store] in await store?.refreshNow() }
    }

    @Test func slowRetryDoesNotOverrideANewerRefresh() async throws {
        try await overtake(showing: .loading) { [store] in await store?.refreshAccount(id: store?.rows[0].id ?? "") }
    }
}
