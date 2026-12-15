import Foundation

/// Google login that T3 Code's Antigravity provider keeps in plain JSON files.
/// Read-only by design: T3's `antigravity acp` process and its `usage-home`
/// usage poller refresh and rewrite these files, so AgentBar never writes them
/// and never decodes the refresh token.
public struct AntigravityCredentials: Sendable, Equatable {
    static let tokenSubpath = "antigravity-acp/antigravity-oauth-token"
    static let usageHomeTokenSubpath = "usage-home/.gemini/antigravity-cli/antigravity-oauth-token"
    static let tokenSubpaths = [tokenSubpath, usageHomeTokenSubpath]

    public var accessToken: String
    public var expiresAt: Date?

    public func isExpired(now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    /// The freshest login across T3's Antigravity token files under
    /// `<providerRoot>/*/`: the latest expiry wins, and a file without a
    /// parseable expiry ranks last.
    public static func load(providerRoot: URL) throws -> AntigravityCredentials {
        let files = tokenFiles(in: providerRoot)
        guard !files.isEmpty else { throw FetchError.signedOut }
        let freshest = files.compactMap(decode).max {
            ($0.expiresAt ?? .distantPast) < ($1.expiresAt ?? .distantPast)
        }
        guard let freshest else {
            throw FetchError.credentialsMissing("Antigravity login unreadable — sign in to Antigravity in T3 again")
        }
        return freshest
    }

    /// True only when no token file exists, so a new row can start signed
    /// out instead of flashing "loading". An unreadable file is false: the
    /// first refresh surfaces it as an error row.
    public static func isSignedOut(providerRoot: URL) -> Bool {
        tokenFiles(in: providerRoot).isEmpty
    }

    private static func tokenFiles(in providerRoot: URL) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: providerRoot.path) else { return [] }
        return entries.sorted()
            .flatMap { entry in
                let base = providerRoot.appendingPathComponent(entry)
                return tokenSubpaths.map { base.appendingPathComponent($0) }
            }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    private static func decode(_ url: URL) -> AntigravityCredentials? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: url),
              let file = try? decoder.decode(AntigravityTokenFile.self, from: data),
              !file.token.accessToken.isEmpty
        else { return nil }
        return AntigravityCredentials(
            accessToken: file.token.accessToken,
            expiresAt: file.token.expiry.flatMap(ISO8601.parse))
    }
}

/// Names only the fields AgentBar uses; `refresh_token` stays undecoded.
private struct AntigravityTokenFile: Decodable {
    struct Token: Decodable {
        let accessToken: String
        let expiry: String?
    }
    let token: Token
}
