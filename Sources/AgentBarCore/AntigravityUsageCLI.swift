import Darwin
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

/// Queries `agy usage --json` in a throwaway HOME holding a byte copy of one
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
    static let killGraceSeconds: TimeInterval = 0.5
    static let pipeDrainGraceSeconds: TimeInterval = 0.5
    static let maxOutputBytes = 4 * 1024 * 1024
    static let tempDirPrefix = "agentbar-agy-usage-"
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
                guard creds.isExpired(now: now) else { throw FetchError.unauthorized }
                // `agy` also says "please sign in" when it is offline and cannot
                // renew an expired token. Google's own answer tells them apart:
                // a refusal stays unauthorized, no network surfaces as offline.
                return .ok(try await AntigravityUsageFetcher.fetch(
                    credentials: creds, transport: transport, now: now))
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
        cleanupStaleTempDirs()
        return { tokenFileURL, now in
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        cleanupStaleTempDirs(now: now)
                        continuation.resume(returning: try fetch(tokenFileURL: tokenFileURL, now: now, home: home))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Removes leftover temp directories left behind if the app was killed mid-probe.
    /// Streams with `readdir` so a crowded `$TMPDIR` does not allocate an array of unrelated names.
    public static func cleanupStaleTempDirs(
        in directory: URL = FileManager.default.temporaryDirectory,
        olderThan maxAge: TimeInterval = 60,
        now: Date = Date()
    ) {
        guard let dir = opendir(directory.path) else { return }
        defer { closedir(dir) }
        let fm = FileManager.default
        let prefixLen = tempDirPrefix.utf8.count
        while let entry = readdir(dir) {
            let name: String? = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cstr in
                    strncmp(cstr, tempDirPrefix, prefixLen) == 0 ? String(cString: cstr) : nil
                }
            }
            guard let name else { continue }
            let url = directory.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
                ?? .distantPast
            if now.timeIntervalSince(modified) > maxAge {
                try? fm.removeItem(at: url)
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
        let tempDir = fm.temporaryDirectory.appendingPathComponent("\(tempDirPrefix)\(UUID().uuidString)")
        let cliDir = tempDir.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        defer { try? fm.removeItem(at: tempDir) }

        // Read bytes rather than copyItem so a symlinked token file can never be written through.
        let tokenBytes = try Data(contentsOf: tokenFileURL)
        let filename = tokenFileURL.lastPathComponent
        let copiedToken = cliDir.appendingPathComponent(filename)
        guard fm.createFile(atPath: copiedToken.path, contents: tokenBytes, attributes: [.posixPermissions: 0o600]) else {
            throw FetchError.decoding("could not stage temporary antigravity token")
        }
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
            Log.fetch.error("antigravity CLI failed (exit \(result.exitCode)): \(detail, privacy: .private)")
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
              output.status == "SUCCESS",
              let groups = output.command?.data?.groups else {
            throw FetchError.decoding("malformed JSON in agy usage output")
        }
        var session: [RateWindow] = []
        var weekly: [RateWindow] = []
        for group in groups {
            let label = group.name.map(AntigravityUsageFetcher.groupLabel)
            for bucket in group.buckets ?? [] {
                // `agy usage --json` omits remaining_fraction when unknown (unlike raw proto3 HTTP);
                // skip unknown buckets instead of reporting them as 100% used.
                guard let remaining = bucket.remainingFraction, remaining.isFinite else { continue }
                let window = AntigravityUsageFetcher.window(
                    remaining: remaining, resetTime: bucket.resetTime, label: label)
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
            "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            // Prevents the CLI from falling back to the macOS login Keychain.
            "SSH_CONNECTION": "127.0.0.1 0 127.0.0.1 0",
        ]
    }

    static func findExecutable(
        home: URL,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        resolvePath: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    ) -> String? {
        var dirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home.appendingPathComponent(".local/bin").path,
        ]
        if let pathEnv {
            dirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init).filter { !$0.isEmpty })
        }
        var seenDirs: Set<String> = []
        let uniqueDirs = dirs.filter { seenDirs.insert($0).inserted }
        // Prefer `agy` across all search dirs before `antigravity`, and reject IDE `.app` wrappers.
        for name in ["agy", "antigravity"] {
            for dir in uniqueDirs {
                let candidate = "\(dir)/\(name)"
                guard isExecutable(candidate), !resolvePath(candidate).contains(".app/") else { continue }
                return candidate
            }
        }
        return nil
    }
}

extension AntigravityUsageCLI {
    static func runProcess(
        command: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        killGrace: TimeInterval = killGraceSeconds,
        pipeDrainGrace: TimeInterval = pipeDrainGraceSeconds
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

        let stopDraining = OSAllocatedUnfairLock(initialState: false)
        let outDrain = startPipeDrain(handle: stdout.fileHandleForReading, shouldStop: stopDraining)
        let errDrain = startPipeDrain(handle: stderr.fileHandleForReading, shouldStop: stopDraining)

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            stopDraining.withLock { $0 = true }
            outDrain.done.wait()
            errDrain.done.wait()
            throw error
        }
        // Close parent's write ends so EOF arrives as soon as the child closes them.
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()

        let timedOut = waitForProcessAndPipes(
            process: process, exited: exited, outDrain: outDrain, errDrain: errDrain,
            stopDraining: stopDraining, timeout: timeout, killGrace: killGrace, pipeDrainGrace: pipeDrainGrace)
        if timedOut {
            throw FetchError.decoding("antigravity CLI timed out")
        }
        return ProcessRunResult(
            exitCode: process.terminationStatus,
            stdout: outDrain.data.withLock { $0 },
            stderr: errDrain.data.withLock { $0 })
    }

    // swiftlint:disable:next function_parameter_count
    private static func waitForProcessAndPipes(
        process: Process,
        exited: DispatchSemaphore,
        outDrain: (data: OSAllocatedUnfairLock<Data>, done: DispatchSemaphore),
        errDrain: (data: OSAllocatedUnfairLock<Data>, done: DispatchSemaphore),
        stopDraining: OSAllocatedUnfairLock<Bool>,
        timeout: TimeInterval,
        killGrace: TimeInterval,
        pipeDrainGrace: TimeInterval
    ) -> Bool {
        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        var outFinished = false
        var errFinished = false
        if timedOut {
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + killGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
            stopDraining.withLock { $0 = true }
        } else {
            // Child exited cleanly: give any inherited descendant a brief grace window to close pipes.
            let deadline = DispatchTime.now() + pipeDrainGrace
            outFinished = outDrain.done.wait(timeout: deadline) == .success
            errFinished = errDrain.done.wait(timeout: deadline) == .success
            if !outFinished || !errFinished {
                stopDraining.withLock { $0 = true }
            }
        }
        if !outFinished { outDrain.done.wait() }
        if !errFinished { errDrain.done.wait() }
        return timedOut
    }

    private static func startPipeDrain(
        handle: FileHandle,
        shouldStop: OSAllocatedUnfairLock<Bool>
    ) -> (data: OSAllocatedUnfairLock<Data>, done: DispatchSemaphore) {
        let storage = OSAllocatedUnfairLock(initialState: Data())
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? handle.close()
                done.signal()
            }
            let fd = handle.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 65_536)
            var collected = Data()
            while true {
                let stopping = shouldStop.withLock { $0 }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, stopping ? 0 : 50)
                if ready > 0 {
                    if (pfd.revents & Int16(POLLIN)) != 0 {
                        let count = read(fd, &buffer, buffer.count)
                        if count > 0 {
                            let remaining = maxOutputBytes - collected.count
                            if remaining > 0 {
                                collected.append(contentsOf: buffer[0..<min(count, remaining)])
                            }
                            if !stopping { continue }
                        }
                        if count == 0 || stopping || errno != EINTR { break }
                    } else if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                        break
                    }
                } else if stopping || (ready < 0 && errno != EINTR) {
                    break
                }
            }
            let finalData = collected
            storage.withLock { $0 = finalData }
        }
        return (storage, done)
    }
}

private struct CLIUsageOutput: Decodable {
    let status: String?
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
