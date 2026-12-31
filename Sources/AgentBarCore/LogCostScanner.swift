import Foundation

/// How one reader prices a log line. Only lines containing `marker` are decoded:
/// most of a log is chat text, and decoding every line of 24 GB of logs kept a
/// Mac busy for over ten minutes after each launch.
struct LogLinePricer {
    let marker: String
    let price: ([String: Any]) -> (key: String?, date: Date, usd: Double)? // swiftlint:disable:this large_tuple
}

/// Shared scan engine for the log cost readers. Recursively walks `.jsonl`
/// files under the given roots, skips files whose mtime is older than the
/// 30-day window (never opening them), and prices each line via `pricer`.
///
/// Memoized: a file whose `(mtime, size)` match the passed-in cache reuses its
/// previously-parsed `[PricedRecord]` with no I/O and no JSON work. The union of
/// cached + freshly-parsed records is deduped (Claude's cross-file key) and
/// bucketed into today / trailing-30-day against the current `now`, so totals
/// are identical to a cold scan. The updated cache is returned for the next cycle.
enum LogCostScanner {
    static let windowSeconds: TimeInterval = 30 * 86_400

    static func scan(
        roots: [URL], now: Date, fileManager: FileManager,
        cache: FileRecordCache, pricer: LogLinePricer
    ) -> (cost: UsageCost, cache: FileRecordCache) {
        let started = ContinuousClock.now
        let cutoff = now.addingTimeInterval(-windowSeconds)
        var updated = FileRecordCache()
        var parsed = 0
        var cached = 0
        for root in roots {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(
                    forKeys: [.contentModificationDateKey, .fileSizeKey]),
                    let mtime = values.contentModificationDate else { continue }
                if mtime < cutoff { continue }
                let size = values.fileSize ?? -1
                if let hit = cache[url.path], hit.mtime == mtime, hit.size == size {
                    updated[url.path] = hit
                    cached += 1
                } else if let records = parseRecords(url: url, pricer: pricer) {
                    updated[url.path] = FileCacheEntry(mtime: mtime, size: size, records: records)
                    parsed += 1
                }
            }
        }
        let cost = bucket(updated, now: now, cutoff: cutoff)
        let elapsed = Int((ContinuousClock.now - started) / .milliseconds(1))
        Log.cost.notice("cost scan parsed=\(parsed) cached=\(cached) ms=\(elapsed)")
        return (cost, updated)
    }

    /// Reads the file in chunks so memory stays bounded by the longest line,
    /// not the file size: a whole-file read of a 100 MB session log leaves
    /// hundreds of MB in the app's footprint after every scan.
    private static func parseRecords(url: URL, pricer: LogLinePricer) -> [PricedRecord]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let marker = Array(pricer.marker.utf8)
        var records: [PricedRecord] = []
        var pending = Data()
        func parse(_ line: UnsafeRawBufferPointer) {
            guard let start = line.baseAddress,
                  memmem(start, line.count, marker, marker.count) != nil,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let priced = pricer.price(object) else { return }
            records.append(PricedRecord(key: priced.key, date: priced.date, usd: priced.usd))
        }
        // The chunks FileHandle returns and the objects JSONSerialization
        // builds are autoreleased: drain them per chunk, or a whole file's
        // worth piles up before the scan returns. False at end of file.
        func readChunk() throws -> Bool {
            try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                pending.append(chunk)
                let consumed = pending.withUnsafeBytes { forEachLine(in: $0, parse) }
                pending.removeSubrange(..<(pending.startIndex + consumed))
                return true
            }
        }
        do {
            while try readChunk() {}
        } catch {
            return nil
        }
        pending.withUnsafeBytes(parse)
        return records
    }

    /// Passes each newline-terminated line to `body`; returns the bytes consumed.
    private static func forEachLine(
        in bytes: UnsafeRawBufferPointer, _ body: (UnsafeRawBufferPointer) -> Void
    ) -> Int {
        guard let base = bytes.baseAddress else { return 0 }
        var start = 0
        while start < bytes.count,
              let newline = memchr(base + start, Int32(UInt8(ascii: "\n")), bytes.count - start) {
            let end = UnsafeRawPointer(newline) - base
            body(UnsafeRawBufferPointer(rebasing: bytes[start..<end]))
            start = end + 1
        }
        return start
    }

    private static func bucket(_ cache: FileRecordCache, now: Date, cutoff: Date) -> UsageCost {
        let calendar = Calendar.current
        var cost = UsageCost.zero
        var seen = Set<String>()
        for entry in cache.values {
            for record in entry.records where record.date >= cutoff {
                if let key = record.key {
                    if seen.contains(key) { continue } // same API call already counted
                    seen.insert(key)
                }
                cost.thirtyDay += record.usd
                cost.daily[calendar.startOfDay(for: record.date), default: 0] += record.usd
                if calendar.isDate(record.date, inSameDayAs: now) { cost.today += record.usd }
            }
        }
        return cost
    }
}
