import Foundation
import Testing
@testable import AgentBarCore

@Suite struct AccountDiscoveryTests {
    /// Builds a fake home dir mirroring the real machine: real config dirs
    /// have a projects/ directory and/or credential files; tool data dirs
    /// like .claude-mem carry only their own settings.json and are excluded.
    private func makeFakeHome() throws -> URL {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("agentbar-home-\(UUID().uuidString)")
        func mk(_ dir: String, files: [String] = [], subdirs: [String] = []) throws {
            let d = home.appendingPathComponent(dir)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            for f in files { try Data("{}".utf8).write(to: d.appendingPathComponent(f)) }
            for s in subdirs { try fm.createDirectory(at: d.appendingPathComponent(s), withIntermediateDirectories: true) }
        }
        try mk(".claude", files: ["settings.json"], subdirs: ["projects"])
        try mk(".claude-personal", files: [".credentials.json"])
        try mk(".claude-experimental", subdirs: ["projects"])
        try mk(".claude-mem", files: ["settings.json", "index.sqlite"])
        try mk(".claude-fakeprojects", files: ["projects"]) // plain FILE named projects -> excluded
        try mk(".codex", files: ["auth.json"])
        try mk(".codexbar", files: ["config.json"])
        try Data("{}".utf8).write(to: home.appendingPathComponent(".claude.json"))
        return home
    }

    @Test func discoversOnlyRealConfigDirs() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let found = AccountDiscovery.discover(home: home)
        let paths = found.map(\.path)

        #expect(paths.contains(home.appendingPathComponent(".claude").path))
        #expect(paths.contains(home.appendingPathComponent(".claude-personal").path))
        #expect(paths.contains(home.appendingPathComponent(".claude-experimental").path))
        #expect(paths.contains(home.appendingPathComponent(".codex").path))
        #expect(!paths.contains(home.appendingPathComponent(".claude-mem").path))
        #expect(!paths.contains(home.appendingPathComponent(".claude-fakeprojects").path))
        #expect(!paths.contains(home.appendingPathComponent(".codexbar").path))
        #expect(!paths.contains(home.appendingPathComponent(".claude.json").path))

        #expect(found.first { $0.path.hasSuffix(".codex") }?.provider == .codex)
        #expect(found.first { $0.path.hasSuffix(".claude") }?.provider == .claude)
        #expect(found == found.sorted { $0.path < $1.path })
    }

    @Test func emptyHomeYieldsNothing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AccountDiscovery.discover(home: home).isEmpty)
    }

    @Test func discoversCursorWhenStateDBExists() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cursorDir = home.appendingPathComponent("Library/Application Support/Cursor")
        #expect(!AccountDiscovery.discover(home: home).contains { $0.provider == .cursor })

        let db = cursorDir.appendingPathComponent(CursorCredentials.databaseSubpath)
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: db)
        let cursor = AccountDiscovery.discover(home: home).filter { $0.provider == .cursor }
        #expect(cursor == [DiscoveredAccount(provider: .cursor, path: cursorDir.path)])
    }

    @Test func discoversAntigravityProfileSubdirsWithLabels() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let providerRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        let profileA = providerRoot.appendingPathComponent("a1b2c3")
        try FileManager.default.createDirectory(
            at: profileA.appendingPathComponent("antigravity-acp"), withIntermediateDirectories: true)
        // Stray hidden file and regular file inside providers/antigravity must be ignored.
        try Data().write(to: providerRoot.appendingPathComponent(".DS_Store"))
        try Data().write(to: providerRoot.appendingPathComponent("not-a-dir"))

        let single = AccountDiscovery.discover(home: home).filter { $0.provider == .antigravity }
        #expect(single == [DiscoveredAccount(provider: .antigravity, path: profileA.path, suggestedLabel: nil)])
        #expect(single.first?.defaultLabel == "Antigravity")
    }

    @Test func discoversMultipleAntigravityAccountsUsingT3DisplayNames() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // SHA-256("antigravity") and SHA-256("antigravity_antigravity_2")
        let hash1 = "ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32"
        let hash2 = "a788ba1aa16a78b676d95b9655e3abb812f95f29db4cb606e395be1b79e8a152"
        let root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(hash1), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(hash2), withIntermediateDirectories: true)

        let settings = """
        {
          "providerInstances": {
            "antigravity": { "driver": "antigravity", "displayName": "AGY-1" },
            "antigravity_antigravity_2": { "driver": "antigravity", "displayName": "AGY-2" },
            "codex": { "driver": "codex", "displayName": "Codex" }
          }
        }
        """
        try Data(settings.utf8).write(to: home.appendingPathComponent(".t3/userdata/settings.json"))

        let found = AccountDiscovery.discover(home: home).filter { $0.provider == .antigravity }
        #expect(found.count == 2)
        let byPath = Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0.defaultLabel) })
        #expect(byPath[root.appendingPathComponent(hash1).path] == "AGY-1")
        #expect(byPath[root.appendingPathComponent(hash2).path] == "AGY-2")
    }

    @Test func multipleUnnamedAntigravityAccountsFallBackToEmailThenHash() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        let withEmail = root.appendingPathComponent("111111abcdef")
        let withoutEmail = root.appendingPathComponent("222222abcdef")
        try FileManager.default.createDirectory(
            at: withEmail.appendingPathComponent("antigravity-acp"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: withoutEmail, withIntermediateDirectories: true)
        let token = #"{"token":{"access_token":"t"},"id_token_email":"second@example.com"}"#
        try Data(token.utf8).write(to: withEmail.appendingPathComponent(AntigravityCredentials.tokenSubpath))

        let found = AccountDiscovery.discover(home: home).filter { $0.provider == .antigravity }
        let byPath = Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0.defaultLabel) })
        #expect(byPath[withEmail.path] == "second@example.com")
        #expect(byPath[withoutEmail.path] == "Antigravity (222222)")
    }

    @Test func noAntigravityWithoutT3ProfileSubdir() throws {
        let home = try makeFakeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // T3 installed with other providers only, a stray file, and an empty antigravity root.
        let providers = home.appendingPathComponent(".t3/userdata/providers")
        try FileManager.default.createDirectory(
            at: providers.appendingPathComponent("codex"), withIntermediateDirectories: true)
        #expect(!AccountDiscovery.discover(home: home).contains { $0.provider == .antigravity })

        try Data().write(to: providers.appendingPathComponent("antigravity"))
        #expect(!AccountDiscovery.discover(home: home).contains { $0.provider == .antigravity })

        try FileManager.default.removeItem(at: providers.appendingPathComponent("antigravity"))
        try FileManager.default.createDirectory(
            at: providers.appendingPathComponent("antigravity"), withIntermediateDirectories: true)
        #expect(!AccountDiscovery.discover(home: home).contains { $0.provider == .antigravity })
    }

    @Test func defaultLabels() {
        func label(_ provider: Provider, _ path: String, suggested: String? = nil) -> String {
            DiscoveredAccount(provider: provider, path: path, suggestedLabel: suggested).defaultLabel
        }
        #expect(label(.claude, "/Users/x/.claude") == "default")
        #expect(label(.claude, "/Users/x/.claude-work") == "work")
        #expect(label(.codex, "/Users/x/.codex-personal") == "personal")
        #expect(label(.cursor, "/Users/x/Library/Application Support/Cursor") == "Cursor")
        #expect(label(.antigravity, "/Users/x/.t3/userdata/providers/antigravity/a1b2") == "Antigravity")
        #expect(label(.antigravity, "/Users/x/.t3/userdata/providers/antigravity/a1b2", suggested: "AGY-1") == "AGY-1")
    }
}
