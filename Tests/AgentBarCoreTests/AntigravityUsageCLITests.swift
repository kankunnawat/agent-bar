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

    @Test func omittedFractionIsSkippedAndExplicitZeroReadsFull() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "data": {
              "groups": [{
                "name": "Gemini Models",
                "buckets": [
                  {"window": "5h"},
                  {"window": "weekly", "remaining_fraction": 0, "reset_time": "2026-12-29T16:38:18Z"}
                ]
              }]
            }
          }
        }
        """
        let snap = try AntigravityUsageCLI.parseUsageOutput(Data(json.utf8), now: now)
        #expect(snap.scopedSession.isEmpty)
        #expect(snap.scopedWeekly == [
            RateWindow(usedPercent: 100, resetsAt: ISO8601.parse("2026-12-29T16:38:18Z"), label: "Gemini"),
        ])
    }

    @Test func nonSuccessStatusIsRejectedEvenWithGroups() {
        let json = """
        {"status":"ERROR","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.5}]}]}}}
        """
        #expect(throws: FetchError.decoding("malformed JSON in agy usage output")) {
            try AntigravityUsageCLI.parseUsageOutput(Data(json.utf8), now: now)
        }
    }

    @Test func copiesTokenBytesToIsolated0700TempDirAndReadsRefreshedToken() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let realTarget = dir.appendingPathComponent("real-token")
        let symlinkToken = dir.appendingPathComponent("antigravity-oauth-token")
        let expiredJSON = #"{"token":{"access_token":"expired-tok","refresh_token":"r","expiry":"2020-01-01T00:00:00Z"}}"#
        try Data(expiredJSON.utf8).write(to: realTarget)
        try FileManager.default.createSymbolicLink(at: symlinkToken, withDestinationURL: realTarget)

        nonisolated(unsafe) var observedTempHome: String?
        let result = try AntigravityUsageCLI.fetch(
            tokenFileURL: symlinkToken,
            now: now,
            executableLookup: { "/fake/bin/agy" },
            runner: { command, args, env, cwd in
                #expect(command == "/fake/bin/agy")
                #expect(args == ["usage", "--json"])
                #expect(env["HOME"] == cwd.path)
                #expect(env["USERPROFILE"] == cwd.path)
                #expect(env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "1")
                #expect(env["AGY_ACP_FORCE_FILE_STORAGE"] == "1")
                #expect(env["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
                #expect(env["SSH_CONNECTION"]?.isEmpty == false)
                observedTempHome = cwd.path

                let fm = FileManager.default
                let tempAttrs = try fm.attributesOfItem(atPath: cwd.path)
                #expect((tempAttrs[.posixPermissions] as? Int) == 0o700)
                let cliDir = cwd.appendingPathComponent(".gemini/antigravity-cli")
                let cliDirAttrs = try fm.attributesOfItem(atPath: cliDir.path)
                #expect((cliDirAttrs[.posixPermissions] as? Int) == 0o700)

                let copied = cliDir.appendingPathComponent("antigravity-oauth-token")
                let copiedAttrs = try fm.attributesOfItem(atPath: copied.path)
                #expect((copiedAttrs[.type] as? FileAttributeType) == .typeRegular)
                #expect((copiedAttrs[.posixPermissions] as? Int) == 0o600)

                // Simulate `agy` refreshing the temp copy in place; symlink target must stay untouched.
                let freshJSON = #"{"token":{"access_token":"fresh-tok","refresh_token":"r","expiry":"2099-01-01T00:00:00Z"}}"#
                try Data(freshJSON.utf8).write(to: copied)
                return ProcessRunResult(exitCode: 0, stdout: Data(cliUsageFixture.utf8), stderr: Data())
            })

        let unpacked = try #require(result)
        #expect(unpacked.refreshedCredentials?.accessToken == "fresh-tok")
        #expect(unpacked.snapshot.worstWeekly?.usedPercent == 75)
        #expect(try String(contentsOf: realTarget, encoding: .utf8) == expiredJSON)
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

    @Test func genericNonZeroExitThrowsDecoding() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"token":{"access_token":"x"}}"#.utf8).write(to: file)

        #expect(throws: FetchError.decoding("antigravity CLI failed (exit 7)")) {
            try AntigravityUsageCLI.fetch(
                tokenFileURL: file,
                now: now,
                executableLookup: { "/fake/bin/agy" },
                runner: { _, _, _, _ in
                    ProcessRunResult(exitCode: 7, stdout: Data(), stderr: Data("upstream error\n".utf8))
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

    @Test func findExecutablePrefersAgyOverAntigravityAndSkipsAppBundles() {
        let fakeHome = URL(fileURLWithPath: "/Users/test")
        // ~/.local/bin/agy must beat /usr/local/bin/antigravity.
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome,
            pathEnv: "/custom/bin",
            isExecutable: { $0 == "/usr/local/bin/antigravity" || $0 == "/Users/test/.local/bin/agy" },
            resolvePath: { $0 }
        ) == "/Users/test/.local/bin/agy")
        // IDE wrappers resolving inside an .app bundle are skipped.
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome,
            pathEnv: "/custom/bin",
            isExecutable: { $0 == "/usr/local/bin/agy" || $0 == "/custom/bin/antigravity" },
            resolvePath: { $0 == "/usr/local/bin/agy" ? "/Applications/Antigravity.app/Contents/Resources/bin/agy" : $0 }
        ) == "/custom/bin/antigravity")
        #expect(AntigravityUsageCLI.findExecutable(
            home: fakeHome, pathEnv: "/custom/bin", isExecutable: { _ in false }, resolvePath: { $0 }
        ) == nil)
    }

    @Test func malformedOrEmptyOutputThrowsDecoding() {
        #expect(throws: FetchError.decoding("malformed JSON in agy usage output")) {
            try AntigravityUsageCLI.parseUsageOutput(Data("not json".utf8), now: now)
        }
        #expect(throws: FetchError.decoding("quota response has no buckets")) {
            try AntigravityUsageCLI.parseUsageOutput(Data(#"{"status":"SUCCESS","command":{"data":{"groups":[]}}}"#.utf8), now: now)
        }
    }
}

@Suite struct AntigravityCLIProcessTests {
    let now = ISO8601.parse("2026-12-25T15:20:00Z")!

    private func makeProfileDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-agy-proc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func runProcessReturnsCleanExitAndNonZeroExit() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let okStart = Date()
        let ok = try AntigravityUsageCLI.runProcess(
            command: "/bin/echo",
            arguments: ["hello"],
            environment: ["PATH": "/bin:/usr/bin"],
            workingDirectory: dir,
            timeout: 2.0)
        #expect(ok.exitCode == 0)
        #expect(String(data: ok.stdout, encoding: .utf8) == "hello\n")
        #expect(ok.stderr.isEmpty)
        #expect(Date().timeIntervalSince(okStart) < 1.5)

        let fail = try AntigravityUsageCLI.runProcess(
            command: "/bin/sh",
            arguments: ["-c", "printf 'bad' >&2; exit 42"],
            environment: ["PATH": "/bin:/usr/bin"],
            workingDirectory: dir,
            timeout: 2.0)
        #expect(fail.exitCode == 42)
        #expect(fail.stdout.isEmpty)
        #expect(String(data: fail.stderr, encoding: .utf8) == "bad")
    }

    @Test func runProcessDrainsLargeOutputOnBothPipes() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = try AntigravityUsageCLI.runProcess(
            command: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=200 2>/dev/null; (dd if=/dev/zero bs=1024 count=200 2>/dev/null) >&2"],
            environment: ["PATH": "/bin:/usr/bin"],
            workingDirectory: dir,
            timeout: 5.0)
        #expect(result.exitCode == 0)
        #expect(result.stdout.count == 200 * 1024)
        #expect(result.stderr.count == 200 * 1024)
    }

    @Test func runProcessBoundsChattyDescendant() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        let result = try AntigravityUsageCLI.runProcess(
            command: "/bin/sh",
            arguments: ["-c", "printf 'start:'; (i=0; while [ $i -lt 30 ]; do printf x; sleep 0.05; i=$((i+1)); done) &"],
            environment: ["PATH": "/bin:/usr/bin"],
            workingDirectory: dir,
            timeout: 3.0,
            killGrace: 0.2,
            pipeDrainGrace: 0.2)
        #expect(result.exitCode == 0)
        #expect(String(data: result.stdout, encoding: .utf8)?.hasPrefix("start:") == true)
        #expect(Date().timeIntervalSince(start) < 2.0)
    }

    @Test func runProcessKillsChildIgnoringSIGTERMWithinDeadline() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        #expect(throws: FetchError.decoding("antigravity CLI timed out")) {
            try AntigravityUsageCLI.runProcess(
                command: "/bin/sh",
                arguments: ["-c", "trap '' TERM; sleep 10"],
                environment: ["PATH": "/bin:/usr/bin"],
                workingDirectory: dir,
                timeout: 0.3,
                killGrace: 0.2,
                pipeDrainGrace: 0.1)
        }
        #expect(Date().timeIntervalSince(start) < 3.0)
    }

    @Test func runProcessReturnsSuccessEvenIfDescendantHoldsPipesOpen() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        let result = try AntigravityUsageCLI.runProcess(
            command: "/bin/sh",
            arguments: ["-c", "printf 'hello-usage'; sleep 5 &"],
            environment: ["PATH": "/bin:/usr/bin"],
            workingDirectory: dir,
            timeout: 2.0,
            killGrace: 0.2,
            pipeDrainGrace: 0.2)
        #expect(result.exitCode == 0)
        #expect(String(data: result.stdout, encoding: .utf8) == "hello-usage")
        #expect(Date().timeIntervalSince(start) < 2.0)
    }

    @Test func cleanupStaleTempDirsRemovesOldProbeDirsOnly() throws {
        let dir = try makeProfileDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stale = dir.appendingPathComponent("\(AntigravityUsageCLI.tempDirPrefix)stale")
        let fresh = dir.appendingPathComponent("\(AntigravityUsageCLI.tempDirPrefix)fresh")
        let other = dir.appendingPathComponent("unrelated-dir")
        let fm = FileManager.default
        for url in [stale, fresh, other] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let oldDate = now.addingTimeInterval(-300)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: stale.path)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: other.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-5)], ofItemAtPath: fresh.path)

        AntigravityUsageCLI.cleanupStaleTempDirs(in: dir, olderThan: 60, now: now)
        #expect(!fm.fileExists(atPath: stale.path))
        #expect(fm.fileExists(atPath: fresh.path))
        #expect(fm.fileExists(atPath: other.path))
    }
}
