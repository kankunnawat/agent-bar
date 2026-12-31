import Foundation

/// Keeps each account's parsed log records on disk, so a relaunch reads only
/// the logs that changed instead of 30 days of them. The files are rebuildable:
/// a missing, corrupt or outdated one costs a cold scan, never a wrong total.
public struct LogCostCacheStore: Sendable {
    /// A save rewrites the whole file, and a log missing from it is only
    /// parsed again at the next launch, so saving on every scan is not worth it.
    static let saveInterval: TimeInterval = 3_600

    private let directory: URL
    private let build: String

    /// `build` identifies the running binary. Records hold computed prices, so
    /// a cache from another build is dropped: its price table may differ.
    public init(home: URL, build: String) {
        self.directory = home.appendingPathComponent("Library/Caches/AgentBar/cost")
        self.build = build
    }

    /// Scans the account's logs, starting from the saved cache when the caller
    /// holds none yet (first scan after launch).
    public func cost(
        for account: Account, now: Date, cache: FileRecordCache?
    ) -> (cost: UsageCost, cache: FileRecordCache) {
        let known = cache ?? load(accountID: account.id)
        let result = UsageCostFetcher.cost(for: account, now: now, cache: known)
        if Self.differs(known, result.cache) {
            saveIfDue(result.cache, accountID: account.id, now: now)
        }
        return result
    }

    private static func differs(_ old: FileRecordCache, _ new: FileRecordCache) -> Bool {
        old.count != new.count || new.contains { path, entry in
            old[path]?.mtime != entry.mtime || old[path]?.size != entry.size
        }
    }

    func fileURL(accountID: String) -> URL {
        let name = accountID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return directory.appendingPathComponent("\(name).plist")
    }

    private func load(accountID: String) -> FileRecordCache {
        autoreleasepool {
            let url = fileURL(accountID: accountID)
            guard let data = try? Data(contentsOf: url) else { return [:] }
            guard let stored = try? PropertyListDecoder().decode(StoredCache.self, from: data),
                  stored.build == build else {
                try? FileManager.default.removeItem(at: url) // unusable: let the next save replace it now
                return [:]
            }
            return stored.files.mapValues(\.entry)
        }
    }

    private func saveIfDue(_ cache: FileRecordCache, accountID: String, now: Date) {
        let url = fileURL(accountID: accountID)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let savedAt = attributes?[.modificationDate] as? Date,
           now.timeIntervalSince(savedAt) < Self.saveInterval { return }
        autoreleasepool {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                let stored = StoredCache(build: build, files: cache.mapValues(StoredFile.init))
                try encoder.encode(stored).write(to: url, options: .atomic)
            } catch {
                Log.cost.error("cost cache save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

private struct StoredCache: Codable {
    let build: String
    let files: [String: StoredFile]
}

/// One file's records as parallel columns, which code far faster than an
/// array of structs. An empty key stands for `nil`; a real key holds a "|".
private struct StoredFile: Codable {
    let mtime: Double
    let size: Int
    let keys: [String]
    let dates: [Double]
    let usd: [Double]

    init(_ entry: FileCacheEntry) {
        mtime = entry.mtime.timeIntervalSinceReferenceDate
        size = entry.size
        keys = entry.records.map { $0.key ?? "" }
        dates = entry.records.map(\.date.timeIntervalSinceReferenceDate)
        usd = entry.records.map(\.usd)
    }

    var entry: FileCacheEntry {
        FileCacheEntry(
            mtime: Date(timeIntervalSinceReferenceDate: mtime), size: size,
            records: zip(keys, zip(dates, usd)).map { key, value in
                PricedRecord(key: key.isEmpty ? nil : key,
                             date: Date(timeIntervalSinceReferenceDate: value.0), usd: value.1)
            })
    }
}
