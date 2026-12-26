import Foundation
import os

public struct AntigravityCLIResult: Sendable, Equatable {
    public var snapshot: UsageSnapshot
    public var refreshedCredentials: AntigravityCredentials?

    public init(snapshot: UsageSnapshot, refreshedCredentials: AntigravityCredentials? = nil) {
        self.snapshot = snapshot
        self.refreshedCredentials = refreshedCredentials
    }
}

public typealias AntigravityCLIProbe = @Sendable (URL, Date) async throws -> AntigravityCLIResult?
public typealias AntigravityProcessRunner = @Sendable (String, [String], [String: String], URL) throws -> ProcessRunResult

/// Queries `agy usage --json` in a throwaway HOME holding a copy of one
/// Antigravity profile's token file.
///
/// T3 Code's own usage probe runs the same pattern (deleting any persistent
/// `usage-home` token file), so `antigravity-acp/antigravity-oauth-token` sits
/// expired whenever no ACP thread has run in the last hour. Running `agy` in
/// an isolated temp dir refreshes the token inside the temp copy, never writes
/// back to T3's files, never touches the Keychain, and returns both Gemini
/// (5h + weekly) and Claude/GPT (5h + weekly) buckets.
public enum AntigravityUsageCLI {
    static let timeoutSeconds: TimeInterval = 25
    private static let unifiedSuffix = "-unified"
    private static let sessionSuffix = "-session"

    public static func fetchAccountState(
        profileDir: URL,
        transport: any HTTPTransport,
        now: Date,
        probe: AntigravityCLIProbe?
    ) async throws -> AccountState {
        let creds = try AntigravityCredentials.load(profileDir: profileDir)
        if let probe, let tokenURL = creds.sourceURL {
            do {
                if var result = try await probe(tokenURL, now) {
                    let planCreds = result.refreshedCredentials ?? creds
                    if !planCreds.isExpired(now: now) {
                        result.snapshot.planLabel = await AntigravityUsageFetcher.fetchPlanLabel(
                            credentials: planCreds, transport: transport, now: now)
                    }
                    return .ok(result.snapshot)
                }
            } catch FetchError.unauthorized {
                throw FetchError.unauthorized
            } catch {
                if creds.isExpired(now: now) { throw error }
                Log.fetch.error("antigravity CLI failed, falling back to HTTP: \(error.localizedDescription, privacy: .public)")
            }
        }
        if creds.isExpired(now: now) { return .stale("token expired — start antigravity in T3") }
        return .ok(try await AntigravityUsageFetcher.fetch(credentials: creds, transport: transport, now: now))
    }

    public static func liveProbe(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AntigravityCLIProbe {
        { tokenFileURL, now in
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        continuation.resume(returning: try fetch(tokenFileURL: tokenFileURL, now: now, home: home))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    public static func fetch(
        tokenFileURL: URL,
        now: Date,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableLookup: (@Sendable () -> String?)? = nil,
        runner: AntigravityProcessRunner? = nil
    ) throws -> AntigravityCLIResult? {
        let resolvedExecutable = executableLookup.map { $0() } ?? findExecutable(home: home)
        guard let executable = resolvedExecutable else { return nil }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("agentbar-agy-usage-\(UUID().uuidString)")
        let cliDir = tempDir.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDir) }

        let filename = tokenFileURL.lastPathComponent
        let copiedToken = cliDir.appendingPathComponent(filename)
        try fm.copyItem(at: tokenFileURL, to: copiedToken)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copiedToken.path)
        if filename.hasSuffix(unifiedSuffix) {
            let marker = cliDir.appendingPathComponent(filename + sessionSuffix)
            fm.createFile(atPath: marker.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        }

        let environment = isolatedEnvironment(tempHome: tempDir.path)
        let run = runner ?? { cmd, args, env, cwd in
            try runProcess(command: cmd, arguments: args, environment: env, workingDirectory: cwd, timeout: timeoutSeconds)
        }
        let result = try run(executable, ["usage", "--json"], environment, tempDir)
        if result.exitCode != 0 {
            let stderr = String(data: result.stderr, encoding: .utf8) ?? ""
            if stderr.localizedCaseInsensitiveContains("please sign in") {
                throw FetchError.unauthorized
            }
            if stderr.localizedCaseInsensitiveContains("unexpected argument")
                || stderr.localizedCaseInsensitiveContains("unknown command") {
                return nil
            }
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            Log.fetch.error("antigravity CLI failed (exit \(result.exitCode)): \(detail, privacy: .public)")
            throw FetchError.decoding("antigravity CLI failed (exit \(result.exitCode))")
        }

        let snapshot = try parseUsageOutput(result.stdout, now: now)
        let refreshed = AntigravityCredentials.decodeFile(copiedToken)
        return AntigravityCLIResult(snapshot: snapshot, refreshedCredentials: refreshed)
    }

    static func parseUsageOutput(_ data: Data, now: Date) throws -> UsageSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let output = try? decoder.decode(CLIUsageOutput.self, from: data),
              let groups = output.command?.data?.groups else {
            throw FetchError.decoding("malformed JSON in agy usage output")
        }
        var session: [RateWindow] = []
        var weekly: [RateWindow] = []
        for group in groups {
            let label = group.name.map(AntigravityUsageFetcher.groupLabel)
            for bucket in group.buckets ?? [] {
                let window = AntigravityUsageFetcher.window(
                    remaining: bucket.remainingFraction, resetTime: bucket.resetTime, label: label)
                switch bucket.window {
                case "5h": session.append(window)
                case "weekly": weekly.append(window)
                default: continue
                }
            }
        }
        guard !session.isEmpty || !weekly.isEmpty else {
            throw FetchError.decoding("quota response has no buckets")
        }
        return UsageSnapshot(session: nil, weekly: nil, scopedSession: session, scopedWeekly: weekly, fetchedAt: now)
    }

    static func isolatedEnvironment(tempHome: String) -> [String: String] {
        [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "HOME": tempHome,
            "USERPROFILE": tempHome,
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1",
            "AGY_ACP_FORCE_FILE_TOKEN_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            // Prevents the CLI from falling back to the macOS login Keychain.
            "SSH_CONNECTION": "127.0.0.1 0 127.0.0.1 0",
        ]
    }

    static func findExecutable(
        home: URL,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        var candidates = [
            "/opt/homebrew/bin/agy",
            "/opt/homebrew/bin/antigravity",
            "/usr/local/bin/agy",
            "/usr/local/bin/antigravity",
            home.appendingPathComponent(".local/bin/agy").path,
            home.appendingPathComponent(".local/bin/antigravity").path,
        ]
        if let pathEnv {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append("\(dir)/agy")
                candidates.append("\(dir)/antigravity")
            }
        }
        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if isExecutable(path) { return path }
        }
        return nil
    }

    static func runProcess(
        command: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval
    ) throws -> ProcessRunResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let killer = DispatchWorkItem {
            timedOut.withLock { $0 = true }
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)

        let errorHandle = stderr.fileHandleForReading
        let errorOutput = OSAllocatedUnfairLock(initialState: Data())
        let errorDrained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let data = errorHandle.readDataToEndOfFile()
            errorOutput.withLock { $0 = data }
            errorDrained.signal()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        errorDrained.wait()
        process.waitUntilExit()
        killer.cancel()

        if timedOut.withLock({ $0 }) {
            throw FetchError.decoding("antigravity CLI timed out")
        }
        return ProcessRunResult(
            exitCode: process.terminationStatus, stdout: output, stderr: errorOutput.withLock { $0 })
    }
}

private struct CLIUsageOutput: Decodable {
    let command: CLIUsageCommand?
}

private struct CLIUsageCommand: Decodable {
    let data: CLIUsagePayload?
}

private struct CLIUsagePayload: Decodable {
    let groups: [CLIUsageGroup]?
}

private struct CLIUsageGroup: Decodable {
    let name: String?
    let buckets: [CLIUsageBucket]?
}

private struct CLIUsageBucket: Decodable {
    let window: String?
    let remainingFraction: Double?
    let resetTime: String?
}
