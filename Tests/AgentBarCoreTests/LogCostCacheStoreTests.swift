@testable import AgentBar
@testable import AgentBarCore
import Foundation
import Testing

@Suite struct LogCostCacheStoreTests {
    let now = Date()

    private func makeAccount(_ provider: Provider, in home: URL) -> Account {
        Account(provider: provider, path: home.appendingPathComponent("logs").path, label: "x", hidden: false)
    }

    private func claudeLine(_ tokens: Int, id: String) -> String {
        "{\"timestamp\":\"\(CostFixtures.iso(now))\",\"requestId\":\"r\",\"message\":{\"id\":\"\(id)\","
            + "\"model\":\"claude-opus-4-6\",\"usage\":{\"input_tokens\":\(tokens)}}}"
    }

    /// Same byte count, mtime and path, but a different price: a scan that
    /// still reports the old total took it from the saved cache.
    @Test func relaunchReusesTheSavedRecords() throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let account = makeAccount(.claude, in: home)
        let log = home.appendingPathComponent("logs/projects/p/a.jsonl")
        let mtime = now.addingTimeInterval(-60.123_456)
        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a")], to: log, mtime: mtime)
        let first = LogCostCacheStore(home: home, build: "1").cost(for: account, now: now, cache: nil)
        try CostFixtures.write(lines: [claudeLine(2_000_000, id: "a")], to: log, mtime: mtime)

        let relaunched = LogCostCacheStore(home: home, build: "1").cost(for: account, now: now, cache: nil)
        #expect(abs(first.cost.today - 5) < 0.0001)
        #expect(relaunched.cost == first.cost)

        // Another build may price differently, so it must read the log again,
        // and its own result must replace the old file at once.
        let updated = LogCostCacheStore(home: home, build: "2").cost(for: account, now: now, cache: nil)
        #expect(abs(updated.cost.today - 10) < 0.0001)
        try CostFixtures.write(lines: [claudeLine(3_000_000, id: "a")], to: log, mtime: mtime)
        let again = LogCostCacheStore(home: home, build: "2").cost(for: account, now: now, cache: nil)
        #expect(abs(again.cost.today - 10) < 0.0001)
    }

    @Test func relaunchPricesLogsChangedSinceTheSave() throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let account = makeAccount(.claude, in: home)
        let store = LogCostCacheStore(home: home, build: "1")
        let log = home.appendingPathComponent("logs/projects/p/a.jsonl")
        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a")], to: log)
        _ = store.cost(for: account, now: now, cache: nil)
        // "a" copied into a second file stays deduped after the round trip.
        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a"), claudeLine(1_000_000, id: "b")],
                               to: home.appendingPathComponent("logs/projects/p/b.jsonl"))
        #expect(abs(store.cost(for: account, now: now, cache: nil).cost.today - 10) < 0.0001)
    }

    /// Codex records have no key, and none of them may collapse after a reload.
    @Test func codexRecordsAllCountAfterRelaunch() throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let account = makeAccount(.codex, in: home)
        try CostFixtures.write(lines: [codexLine(1_000_000), codexLine(1_000_000)],
                               to: home.appendingPathComponent("logs/sessions/a.jsonl"))
        let store = LogCostCacheStore(home: home, build: "1")
        let first = store.cost(for: account, now: now, cache: nil)
        #expect(first.cost.today > 0)
        #expect(store.cost(for: account, now: now, cache: nil).cost == first.cost)
    }

    @Test func corruptCacheFallsBackToAScan() throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let account = makeAccount(.claude, in: home)
        let store = LogCostCacheStore(home: home, build: "1")
        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a")],
                               to: home.appendingPathComponent("logs/projects/p/a.jsonl"))
        try CostFixtures.write(lines: ["not a plist"], to: store.fileURL(accountID: account.id))
        #expect(abs(store.cost(for: account, now: now, cache: nil).cost.today - 5) < 0.0001)
        #expect(try Data(contentsOf: store.fileURL(accountID: account.id)).starts(with: Data("bplist".utf8)))
    }

    /// The whole file is rewritten on each save, so an active log must not
    /// trigger one on every ten-minute scan.
    @Test func savesAtMostHourly() throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let account = makeAccount(.claude, in: home)
        let store = LogCostCacheStore(home: home, build: "1")
        let log = home.appendingPathComponent("logs/projects/p/a.jsonl")
        let saved = store.fileURL(accountID: account.id)
        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a")], to: log)
        let first = store.cost(for: account, now: now, cache: nil)
        let original = try Data(contentsOf: saved)

        try CostFixtures.write(lines: [claudeLine(1_000_000, id: "a"), claudeLine(1_000_000, id: "b")], to: log)
        _ = store.cost(for: account, now: now.addingTimeInterval(600), cache: first.cache)
        #expect(try Data(contentsOf: saved) == original)
        _ = store.cost(for: account, now: now.addingTimeInterval(3_700), cache: first.cache)
        #expect(try Data(contentsOf: saved) != original)
    }

    /// The app's first refresh after launch starts from the saved cache.
    @MainActor @Test func appLoadsTheSavedCacheAtLaunch() async throws {
        let home = try CostFixtures.makeDir()
        defer { try? FileManager.default.removeItem(at: home) }
        try CostFixtures.write(lines: ["{}"], to: home.appendingPathComponent(".codex/auth.json"))
        let log = home.appendingPathComponent(".codex/sessions/a.jsonl")
        let mtime = now.addingTimeInterval(-60)
        let app = UsageStore(
            configStore: ConfigStore(url: home.appendingPathComponent("config.json")),
            transport: MockTransport([{ @Sendable _ in throw URLError(.notConnectedToInternet) }]), home: home)
        let account = try #require(app.rows.first { $0.account.provider == .codex }).account

        try CostFixtures.write(lines: [codexLine(1_000_000)], to: log, mtime: mtime)
        let saved = LogCostCacheStore(home: home, build: UsageStore.buildStamp).cost(for: account, now: now, cache: nil)
        try CostFixtures.write(lines: [codexLine(2_000_000)], to: log, mtime: mtime) // same size
        await app.refreshNow()
        #expect(saved.cost.thirtyDay > 0)
        #expect(app.costByAccount[account.id]?.thirtyDay == saved.cost.thirtyDay)
    }

    private func codexLine(_ tokens: Int) -> String {
        "{\"timestamp\":\"\(CostFixtures.iso(now))\",\"type\":\"event_msg\",\"payload\":{\"type\":"
            + "\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":\(tokens)}}}}"
    }
}
