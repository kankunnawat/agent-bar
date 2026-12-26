import Foundation

/// Google login that T3 Code's Antigravity provider keeps in plain JSON files.
/// Read-only by design: T3's `antigravity acp` process manages these files,
/// so AgentBar never writes them and never decodes the refresh token.
public struct AntigravityCredentials: Sendable, Equatable {
    static let tokenSubpath = "antigravity-acp/antigravity-oauth-token"
    static let unifiedTokenSubpath = "antigravity-acp/antigravity-oauth-token-unified"
    static let usageHomeTokenSubpath = "usage-home/.gemini/antigravity-cli/antigravity-oauth-token"
    static let usageHomeUnifiedTokenSubpath = "usage-home/.gemini/antigravity-cli/antigravity-oauth-token-unified"
    static let cliTokenSubpath = "antigravity-oauth-token"
    static let cliUnifiedTokenSubpath = "antigravity-oauth-token-unified"
    static let tokenSubpaths = [
        tokenSubpath, unifiedTokenSubpath,
        usageHomeTokenSubpath, usageHomeUnifiedTokenSubpath,
        cliTokenSubpath, cliUnifiedTokenSubpath,
    ]

    public var accessToken: String
    public var expiresAt: Date?
    public var email: String?
    public var sourceURL: URL?

    public init(accessToken: String, expiresAt: Date?, email: String? = nil, sourceURL: URL? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.email = email
        self.sourceURL = sourceURL
    }

    public func isExpired(now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    /// The freshest login across one Antigravity profile directory's token
    /// files: the latest expiry wins, and a file without a parseable expiry
    /// ranks last.
    public static func load(profileDir: URL) throws -> AntigravityCredentials {
        let files = tokenFiles(in: profileDir)
        guard !files.isEmpty else { throw FetchError.signedOut }
        let freshest = files.compactMap(decodeFile).max {
            ($0.expiresAt ?? .distantPast) < ($1.expiresAt ?? .distantPast)
        }
        guard let freshest else {
            throw FetchError.credentialsMissing("Antigravity login unreadable — sign in to Antigravity in T3 again")
        }
        return freshest
    }

    /// True only when no token file exists in `profileDir`, so a new row can
    /// start signed out instead of flashing "loading". An unreadable file is
    /// false: the first refresh surfaces it as an error row.
    public static func isSignedOut(profileDir: URL) -> Bool {
        tokenFiles(in: profileDir).isEmpty
    }

    /// Non-empty `id_token_email` from the freshest readable token file, if any.
    public static func email(in profileDir: URL) -> String? {
        guard let raw = (try? load(profileDir: profileDir))?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    private static func tokenFiles(in profileDir: URL) -> [URL] {
        let fm = FileManager.default
        return tokenSubpaths
            .map { profileDir.appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    static func decodeFile(_ url: URL) -> AntigravityCredentials? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: url),
              let file = try? decoder.decode(AntigravityTokenFile.self, from: data),
              !file.token.accessToken.isEmpty
        else { return nil }
        let email = file.idTokenEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        return AntigravityCredentials(
            accessToken: file.token.accessToken,
            expiresAt: file.token.expiry.flatMap(ISO8601.parse),
            email: (email?.isEmpty == false) ? email : nil,
            sourceURL: url)
    }
}

/// Names only the fields AgentBar uses; `refresh_token` stays undecoded.
private struct AntigravityTokenFile: Decodable {
    struct Token: Decodable {
        let accessToken: String
        let expiry: String?
    }
    let token: Token
    let idTokenEmail: String?
}
