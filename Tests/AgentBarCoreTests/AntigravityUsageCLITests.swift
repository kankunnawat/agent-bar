import Foundation
import Testing
@testable import AgentBarCore

private let cliUsageFixture = """
{
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Gemini Models",
          "buckets": [
            {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.875, "reset_time": "2026-12-29T16:38:18Z"},
            {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.9375, "reset_time": "2026-12-25T18:40:32Z"}
          ]
        },
        {
          "name": "Claude and GPT models",
          "buckets": [
            {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.25, "reset_time": "2026-12-26T15:07:01Z"},
            {"id": "3p-5h", "window": "5h", "remaining_fraction": 1, "reset_time": "2026-12-25T23:00:00Z"}
          ]
        }
      ]
    }
  }
}
"""

@Suite struct AntigravityUsageCLITests {
    let now = ISO8601.parse("2026-12-25T15:20:00Z")!

    private func makeProfileDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-agy-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func parsesGeminiAndClaudeGroupsIncludingWeekly() throws {
        let snap = try AntigravityUsageCLI.parseUsageOutput(Data(cliUsageFixture.utf8), now: now)
        #expect(snap.session == nil)
        #expect(snap.weekly == nil)
        #expect(snap.scopedSession == [
            RateWindow(usedPercent: 6.25, resetsAt: ISO8601.parse("2026-12-25T18:40:32Z"), label: "Gemini"),
            RateWindow(usedPercent: 0, resetsAt: nil, label: "Claude/GPT"),
        ])
        #expect(snap.scopedWeekly == [
            RateWindow(usedPercent: 12.5, resetsAt: ISO8601.parse("2026-12-29T16:38:18Z"), label: "Gemini"),
            RateWindow(usedPercent: 75, resetsAt: ISO8601.parse("2026-12-26T15:07:01Z"), label: "Claude/GPT"),
        ])
        #expect(snap.fetchedAt == now)
    }

    @Test func missingFractionReadsFull() throws {
        let json = #"{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h"}]}]}}}"#
        let snap = try AntigravityUsageCLI.parseUsageOutput(Data(json.utf8), now: now)
        #expect(snap.scopedSession == [RateWindow(usedPercent: 100, resetsAt: nil, label: "Gemini")])
    }

    @Test func copiesTokenToIsolatedTempDirAndReadsRefreshedToken() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("antigravity-oauth-token")
        let expiredJSON = #"{"token":{"access_token":"expired-tok","refresh_token":"r","expiry":"2020-01-01T00:00:00Z"}}"#
        try Data(expiredJSON.utf8).write(to: original)

        nonisolated(unsafe) var observedTempHome: String?
        let result = try AntigravityUsageCLI.fetch(
            tokenFileURL: original,
            now: now,
            executableLookup: { "/fake/bin/agy" },
            runner: { command, args, env, cwd in
                #expect(command == "/fake/bin/agy")
                #expect(args == ["usage", "--json"])
                #expect(env["HOME"] == cwd.path)
                #expect(env["USERPROFILE"] == cwd.path)
                #expect(env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "1")
                #expect(env["AGY_ACP_FORCE_FILE_TOKEN_STORAGE"] == "1")
                #expect(env["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
                #expect(env["SSH_CONNECTION"]?.isEmpty == false)
                observedTempHome = cwd.path

                let copied = cwd.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
                #expect(FileManager.default.fileExists(atPath: copied.path))
                let attrs = try FileManager.default.attributesOfItem(atPath: copied.path)
                #expect((attrs[.posixPermissions] as? Int) == 0o600)

                // Simulate `agy` refreshing the temp copy in place.
                let freshJSON = #"{"token":{"access_token":"fresh-tok","refresh_token":"r","expiry":"2099-01-01T00:00:00Z"}}"#
                try Data(freshJSON.utf8).write(to: copied)
                return ProcessRunResult(exitCode: 0, stdout: Data(cliUsageFixture.utf8), stderr: Data())
            })

        let unpacked = try #require(result)
        #expect(unpacked.refreshedCredentials?.accessToken == "fresh-tok")
        #expect(unpacked.snapshot.worstWeekly?.usedPercent == 75)
        // Original file stayed untouched and temp dir was cleaned up.
        #expect(try String(contentsOf: original, encoding: .utf8) == expiredJSON)
        let tempHome = try #require(observedTempHome)
        #expect(!FileManager.default.fileExists(atPath: tempHome))
    }

    @Test func unifiedTokenCreatesSessionMarker() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let unified = dir.appendingPathComponent("antigravity-oauth-token-unified")
        try Data(#"{"token":{"access_token":"u","expiry":"2020-01-01T00:00:00Z"}}"#.utf8).write(to: unified)

        nonisolated(unsafe) var sawMarker = false
        _ = try AntigravityUsageCLI.fetch(
            tokenFileURL: unified,
            now: now,
            executableLookup: { "/fake/bin/agy" },
            runner: { _, _, _, cwd in
                let marker = cwd.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token-unified-session")
                sawMarker = FileManager.default.fileExists(atPath: marker.path)
                return ProcessRunResult(exitCode: 0, stdout: Data(cliUsageFixture.utf8), stderr: Data())
            })
        #expect(sawMarker)
    }

    @Test func signInStderrThrowsUnauthorized() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"token":{"access_token":"x"}}"#.utf8).write(to: file)

        #expect(throws: FetchError.unauthorized) {
            try AntigravityUsageCLI.fetch(
                tokenFileURL: file,
                now: now,
                executableLookup: { "/fake/bin/agy" },
                runner: { _, _, _, _ in
                    ProcessRunResult(
                        exitCode: 1,
                        stdout: Data(),
                        stderr: Data("Error: Please sign in to view account usage.\n".utf8))
                })
        }
    }

    @Test func unsupportedUsageSubcommandReturnsNil() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"token":{"access_token":"x"}}"#.utf8).write(to: file)

        let result = try AntigravityUsageCLI.fetch(
            tokenFileURL: file,
            now: now,
            executableLookup: { "/fake/bin/agy" },
            runner: { _, _, _, _ in
                ProcessRunResult(exitCode: 2, stdout: Data(), stderr: Data(#"unexpected argument "usage""#.utf8))
            })
        #expect(result == nil)
    }

    @Test func missingExecutableReturnsNil() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"token":{"access_token":"x"}}"#.utf8).write(to: file)

        let result = try AntigravityUsageCLI.fetch(
            tokenFileURL: file,
            now: now,
            home: dir,
            executableLookup: { nil })
        #expect(result == nil)
    }

    @Test func findExecutableChecksKnownLocationsThenPath() {
        let fakeHome = URL(fileURLWithPath: "/Users/test")
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome, pathEnv: "/custom/bin", isExecutable: { $0 == "/opt/homebrew/bin/agy" }
        ) == "/opt/homebrew/bin/agy")
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome, pathEnv: "/custom/bin", isExecutable: { $0 == "/custom/bin/antigravity" }
        ) == "/custom/bin/antigravity")
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome, pathEnv: "/custom/bin", isExecutable: { _ in false }
        ) == nil)
    }

    @Test func malformedOrEmptyOutputThrowsDecoding() {
        #expect(throws: FetchError.decoding("malformed JSON in agy usage output")) {
            try AntigravityUsageCLI.parseUsageOutput(Data("not json".utf8), now: now)
        }
        #expect(throws: FetchError.decoding("quota response has no buckets")) {
            try AntigravityUsageCLI.parseUsageOutput(Data(#"{"command":{"data":{"groups":[]}}}"#.utf8), now: now)
        }
    }
}
