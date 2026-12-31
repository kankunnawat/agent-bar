import AgentBarCore
import Foundation

/// Turns one account into its row state; everything here runs off the main actor.
extension UsageStore {
    struct FetchContext: Sendable {
        let homePath: String
        let transport: any HTTPTransport
        let now: Date
        let cache: ClaudeTokenCache
        let antigravityProbe: AntigravityCLIProbe?
    }

    /// Returns (account id, new state, retry-after date when rate limited).
    nonisolated static func fetchState(
        for account: Account, context: FetchContext
    ) async -> (String, AccountState, Date?) { // swiftlint:disable:this large_tuple
        let state = await fetchStateOnly(for: account, context: context)
        return (account.id, state.0, state.1)
    }

    /// Serves a Claude token from the in-memory cache, reading the keychain only
    /// on a miss. The primary keychain path shells out to `/usr/bin/security`
    /// for silent reads; failed reads are still cached briefly so SecItem
    /// fallback prompts cannot repeat on every refresh tick.
    private nonisolated static func claudeCredentials(
        service: String, configDir: String, homeDir: String, now: Date, cache: ClaudeTokenCache
    ) async throws -> ClaudeCredentials {
        if let cached = await cache.serve(service: service, now: now) {
            switch cached {
            case .credentials(let creds):
                return creds
            case .failedRead(let error):
                throw error
            }
        }
        do {
            let creds = try ClaudeCredentials.load(configDir: configDir, homeDir: homeDir)
            await cache.store(service: service, credentials: creds, readAt: now)
            return creds
        } catch let error as FetchError {
            await cache.recordFailedRead(service: service, at: now, failure: error)
            throw error
        } catch {
            await cache.recordFailedRead(
                service: service, at: now, failure: .credentialsMissing(error.localizedDescription))
            throw error
        }
    }

    private nonisolated static func claudeState(
        account: Account, homePath: String, transport: any HTTPTransport, now: Date, cache: ClaudeTokenCache
    ) async throws -> AccountState {
        let service = ClaudeKeychain.serviceName(forConfigDir: account.path, homeDir: homePath)
        let creds = try await claudeCredentials(
            service: service, configDir: account.path, homeDir: homePath, now: now, cache: cache)
        if creds.isExpired(now: now) { return .stale("token expired — open claude to refresh") }
        do {
            var snap = try await ClaudeUsageFetcher.fetch(accessToken: creds.accessToken, transport: transport, now: now)
            // Identity proof for the hover card: which plan the resolved
            // credential belongs to, not just which config dir the row labels.
            snap.planLabel = creds.subscriptionType
            return .ok(snap)
        } catch FetchError.unauthorized {
            await cache.invalidate(service: service) // token rotated — re-read next cycle
            throw FetchError.unauthorized
        }
    }

    private nonisolated static func codexState(
        account: Account, transport: any HTTPTransport, now: Date
    ) async throws -> AccountState {
        var creds = try CodexCredentials.load(homeDir: account.path)
        let authURL = URL(fileURLWithPath: account.path).appendingPathComponent("auth.json")
        if creds.needsRefresh(now: now) {
            creds = try await CodexTokenRefresher.refresh(
                authFileURL: authURL, credentials: creds, transport: transport, now: now)
        }
        do {
            return .ok(try await CodexUsageFetcher.fetch(
                accessToken: creds.accessToken, accountID: creds.accountID, transport: transport, now: now))
        } catch FetchError.unauthorized where !creds.isAPIKey {
            // One retry after forced refresh on 401.
            creds = try await CodexTokenRefresher.refresh(
                authFileURL: authURL, credentials: creds, transport: transport, now: now)
            return .ok(try await CodexUsageFetcher.fetch(
                accessToken: creds.accessToken, accountID: creds.accountID, transport: transport, now: now))
        }
    }

    /// Read-only, like Claude: Cursor refreshes its own token.
    private nonisolated static func cursorState(
        account: Account, transport: any HTTPTransport, now: Date
    ) async throws -> AccountState {
        let creds = try CursorCredentials.load(cursorDir: account.path)
        if creds.isExpired(now: now) { return .stale("token expired — open cursor to refresh") }
        return .ok(try await CursorUsageFetcher.fetch(credentials: creds, transport: transport, now: now))
    }

    // Central error dispatch; splitting the catch chain hurts cohesion.
    // swiftlint:disable:next cyclomatic_complexity
    nonisolated static func fetchStateOnly(
        for account: Account, context: FetchContext
    ) async -> (AccountState, Date?) {
        do {
            switch account.provider {
            case .claude:
                return (try await claudeState(
                    account: account, homePath: context.homePath, transport: context.transport,
                    now: context.now, cache: context.cache), nil)
            case .codex:
                return (try await codexState(account: account, transport: context.transport, now: context.now), nil)
            case .cursor:
                return (try await cursorState(account: account, transport: context.transport, now: context.now), nil)
            case .antigravity:
                return (try await AntigravityUsageCLI.fetchAccountState(
                    profileDir: URL(fileURLWithPath: account.path),
                    transport: context.transport, now: context.now, probe: context.antigravityProbe), nil)
            }
        } catch FetchError.unauthorized {
            switch account.provider {
            case .claude: return (.stale("token rejected — open claude to refresh"), nil)
            case .codex: return (.error("unauthorized — run codex login"), nil)
            case .cursor: return (.stale("token rejected — open cursor to refresh"), nil)
            case .antigravity: return (.stale("token rejected — start antigravity in T3"), nil)
            }
        } catch FetchError.signedOut {
            return (.signedOut, nil)
        } catch FetchError.rateLimited(let retryAfter) {
            let when = retryAfter.map { Aggregation.countdown(to: $0, from: context.now) } ?? "later"
            return (.error("rate limited — retrying \(when)"), retryAfter ?? context.now.addingTimeInterval(300))
        } catch FetchError.keychainDenied {
            Log.keychain.error("keychain access denied for \(account.id, privacy: .public)")
            return (.error("keychain access denied — click to retry"), nil)
        } catch FetchError.credentialsMissing(let message) {
            Log.fetch.error("credentials missing for \(account.id, privacy: .public): \(message, privacy: .public)")
            return (.error(message), nil)
        } catch FetchError.conflictingCredentials(let message) {
            Log.keychain.error("credential conflict for \(account.id, privacy: .public): \(message, privacy: .public)")
            return (.error(message), nil)
        } catch FetchError.server(let code) {
            Log.fetch.error("server error \(code) for \(account.id, privacy: .public)")
            return (.error("server error (\(code))"), nil)
        } catch FetchError.decoding(let message) {
            Log.fetch.error("decode failure for \(account.id, privacy: .public): \(message, privacy: .public)")
            return (.error("unexpected response: \(message)"), nil)
        } catch let error as URLError where Connectivity.isUnreachable(error) {
            Log.fetch.error("no answer for \(account.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return (.unreachable(error.localizedDescription), nil)
        } catch {
            Log.fetch.error("fetch failed for \(account.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return (.error(error.localizedDescription), nil)
        }
    }
}
