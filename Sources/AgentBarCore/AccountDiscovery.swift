import CryptoKit
import Foundation

public struct DiscoveredAccount: Equatable, Sendable {
    public var provider: Provider
    public var path: String
    public var suggestedLabel: String?
    public init(provider: Provider, path: String, suggestedLabel: String? = nil) {
        self.provider = provider
        self.path = path
        self.suggestedLabel = suggestedLabel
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
            guard isDirectory(url, fm: fm) else { continue }
            if entry.hasPrefix(".claude"), isClaudeConfigDir(url, fm: fm) {
                results.append(DiscoveredAccount(provider: .claude, path: url.path))
            } else if entry.hasPrefix(".codex"),
                      fm.fileExists(atPath: url.appendingPathComponent("auth.json").path) {
                results.append(DiscoveredAccount(provider: .codex, path: url.path))
            }
        }
        // Cursor keeps one login per Mac under Application Support, not a
        // home dot-dir. Grok Bot signs in with the same Cursor account.
        let cursorDir = home.appendingPathComponent("Library/Application Support/Cursor")
        if fm.fileExists(atPath: cursorDir.appendingPathComponent(CursorCredentials.databaseSubpath).path) {
            results.append(DiscoveredAccount(provider: .cursor, path: cursorDir.path))
        }
        results.append(contentsOf: discoverAntigravity(home: home, fm: fm))
        return results.sorted { $0.path < $1.path }
    }

    private static func isDirectory(_ url: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func isClaudeConfigDir(_ url: URL, fm: FileManager) -> Bool {
        if isDirectory(url.appendingPathComponent("projects"), fm: fm) { return true }
        return claudeFileMarkers.contains { fm.fileExists(atPath: url.appendingPathComponent($0).path) }
    }

    /// T3 Code isolates each Antigravity provider instance into its own
    /// directory named `SHA-256(instanceId)` under
    /// `~/.t3/userdata/providers/antigravity/`. Each directory becomes one row.
    private static func discoverAntigravity(home: URL, fm: FileManager) -> [DiscoveredAccount] {
        let root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        guard isDirectory(root, fm: fm),
              let entries = try? fm.contentsOfDirectory(atPath: root.path)
        else { return [] }
        let profileDirs = entries.sorted()
            .filter { !$0.hasPrefix(".") }
            .map { root.appendingPathComponent($0) }
            .filter { isDirectory($0, fm: fm) }
        guard !profileDirs.isEmpty else { return [] }
        let t3Meta = t3AntigravityMetadata(home: home)
        let multiple = profileDirs.count > 1
        return profileDirs.map { dir in
            let hash = dir.lastPathComponent
            let label = antigravityLabel(hash: hash, profileDir: dir, t3Meta: t3Meta[hash], multiple: multiple)
            return DiscoveredAccount(provider: .antigravity, path: dir.path, suggestedLabel: label)
        }
    }

    private static func antigravityLabel(
        hash: String, profileDir: URL, t3Meta: T3AntigravityInstance?, multiple: Bool
    ) -> String? {
        if let display = t3Meta?.displayName, !display.isEmpty { return display }
        if !multiple { return nil } // single unnamed row stays "Antigravity"
        if let email = AntigravityCredentials.email(in: profileDir) { return email }
        if let instanceID = t3Meta?.instanceID, !instanceID.isEmpty { return instanceID }
        return "\(Provider.antigravity.displayName) (\(hash.prefix(6)))"
    }

    private static func t3AntigravityMetadata(home: URL) -> [String: T3AntigravityInstance] {
        let settingsURL = home.appendingPathComponent(".t3/userdata/settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(T3SettingsFile.self, from: data),
              let instances = settings.providerInstances
        else { return [:] }
        var byHash: [String: T3AntigravityInstance] = [:]
        for (instanceID, entry) in instances where entry.driver == "antigravity" {
            let hash = sha256Hex(instanceID)
            let name = entry.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            byHash[hash] = T3AntigravityInstance(
                instanceID: instanceID,
                displayName: (name?.isEmpty == false) ? name : nil)
        }
        return byHash
    }

    private static func sha256Hex(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct T3AntigravityInstance {
    let instanceID: String
    let displayName: String?
}

private struct T3SettingsFile: Decodable {
    struct ProviderInstance: Decodable {
        let driver: String?
        let displayName: String?
    }
    let providerInstances: [String: ProviderInstance]?
}

extension DiscoveredAccount {
    /// "work" for ~/.claude-work, "default" for ~/.claude. Antigravity rows
    /// prefer T3's `displayName` (e.g. "AGY-1") or email via `suggestedLabel`,
    /// falling back to "Antigravity" like Cursor's single row.
    public var defaultLabel: String {
        if let suggestedLabel, !suggestedLabel.isEmpty { return suggestedLabel }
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
        case .antigravity: AntigravityCredentials.isSignedOut(profileDir: URL(fileURLWithPath: account.path))
        case .claude, .codex: false
        }
        return signedOut ? .signedOut : .loading
    }
}
