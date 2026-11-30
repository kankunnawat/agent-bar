import Foundation

public struct DiscoveredAccount: Equatable, Sendable {
    public var provider: Provider
    public var path: String
    public init(provider: Provider, path: String) {
        self.provider = provider
        self.path = path
    }
}

public enum AccountDiscovery {
    /// Files whose presence marks a directory as a real Claude config dir.
    /// A bare settings.json is NOT sufficient — tool data dirs like
    /// ~/.claude-mem carry their own settings.json but are not accounts.
    private static let claudeFileMarkers = [".credentials.json", "__store.db"]

    public static func discover(home: URL) -> [DiscoveredAccount] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: home.path) else { return [] }
        var results: [DiscoveredAccount] = []
        for entry in entries {
            let url = home.appendingPathComponent(entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if entry.hasPrefix(".claude") {
                var projectsIsDir: ObjCBool = false
                let hasProjectsDir = fm.fileExists(
                    atPath: url.appendingPathComponent("projects").path, isDirectory: &projectsIsDir)
                    && projectsIsDir.boolValue
                let isConfigDir = hasProjectsDir
                    || claudeFileMarkers.contains { fm.fileExists(atPath: url.appendingPathComponent($0).path) }
                if isConfigDir { results.append(DiscoveredAccount(provider: .claude, path: url.path)) }
            } else if entry.hasPrefix(".codex") {
                if fm.fileExists(atPath: url.appendingPathComponent("auth.json").path) {
                    results.append(DiscoveredAccount(provider: .codex, path: url.path))
                }
            }
        }
        // Cursor keeps one login per Mac under Application Support, not a
        // home dot-dir. Grok Bot signs in with the same Cursor account.
        let cursorDir = home.appendingPathComponent("Library/Application Support/Cursor")
        if fm.fileExists(atPath: cursorDir.appendingPathComponent(CursorCredentials.databaseSubpath).path) {
            results.append(DiscoveredAccount(provider: .cursor, path: cursorDir.path))
        }
        // T3 Code's Antigravity provider keeps its Google login under its own
        // userdata dir; one row covers every login in it.
        let antigravityDir = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: antigravityDir.path, isDirectory: &isDir), isDir.boolValue {
            results.append(DiscoveredAccount(provider: .antigravity, path: antigravityDir.path))
        }
        return results.sorted { $0.path < $1.path }
    }
}

extension DiscoveredAccount {
    /// "work" for ~/.claude-work, "default" for ~/.claude. Antigravity's dir
    /// name says nothing about the account, so its row reads "Antigravity",
    /// like Cursor's single row.
    public var defaultLabel: String {
        if provider == .antigravity { return provider.displayName }
        return (path as NSString).lastPathComponent
            .replacingOccurrences(of: ".\(provider.rawValue)-", with: "")
            .replacingOccurrences(of: ".\(provider.rawValue)", with: "default")
    }
}

extension AccountState {
    /// A signed-out Cursor or Antigravity row starts hidden rather than
    /// showing "loading" until the first refresh.
    public static func initial(for account: Account) -> AccountState {
        let signedOut = switch account.provider {
        case .cursor: CursorCredentials.isSignedOut(cursorDir: account.path)
        case .antigravity: AntigravityCredentials.isSignedOut(providerRoot: URL(fileURLWithPath: account.path))
        case .claude, .codex: false
        }
        return signedOut ? .signedOut : .loading
    }
}
