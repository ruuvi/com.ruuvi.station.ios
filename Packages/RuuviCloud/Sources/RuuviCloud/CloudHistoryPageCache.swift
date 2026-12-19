import CryptoKit
import Foundation

/// Persistent, backup-excluded history pages. Retention, not other sensors, removes history.
@available(iOS 15.0, macOS 12.0, *)
public actor CloudHistoryPageCache {
    public static let shared = CloudHistoryPageCache()
    public struct Entry: Codable, Sendable {
        let id: UUID
        let scope: String
        let sensor: String
        public let mode: CloudHistoryPageQuery.Mode
        public let lower: Int64
        public let upper: Int64
        let created: Date
        let bytes: Int
        public var range: ClosedRange<Int64> { lower...upper }
    }
    public struct CachedPage: Codable, Sendable {
        public let page: CloudHistoryPage
        public let decoderKey: String?
        public let values: [[String: Double]]?
        public init(page: CloudHistoryPage, decoderKey: String? = nil, values: [[String: Double]]? = nil) {
            self.page = page; self.decoderKey = decoderKey; self.values = values
        }
    }
    public nonisolated let previews: CloudHistoryPreviewStore
    private let root: URL
    private let legacyRoot: URL?
    private let maximumBytes: Int?
    private var indexes: [URL: [Entry]] = [:]
    private var recentIndexes: [URL] = []
    private var initialized = false
    private static let maximumPageBytes = 8 * 1024 * 1024

    public init(directory: URL? = nil, maximumBytes: Int? = nil, legacyDirectory: URL? = nil) {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = directory ?? support.appendingPathComponent("RuuviGraphHistory-v4", isDirectory: true)
        legacyRoot = legacyDirectory ?? (directory == nil
            ? manager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RuuviGraphHistory-v3", isDirectory: true) : nil)
        self.maximumBytes = maximumBytes
        previews = CloudHistoryPreviewStore(directory: root.appendingPathComponent("previews", isDirectory: true))
    }
    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func directory(scope: String, sensorKey: String) -> URL {
        root.appendingPathComponent(hash(scope), isDirectory: true).appendingPathComponent(sensorKey, isDirectory: true)
    }
    private func file(_ entry: Entry) -> URL {
        directory(scope: entry.scope, sensorKey: entry.sensor).appendingPathComponent(entry.id.uuidString + ".json")
    }
    private func atomic(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    private func decodeIndex(at url: URL) throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size <= 64 * 1024 * 1024 else { throw CloudGraphError.invalid("History index is too large.") }
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        guard entries.count <= 65536, entries.allSatisfy({
            (0...Self.maximumPageBytes).contains($0.bytes) && $0.lower >= 0 && $0.upper >= $0.lower
                && $0.upper <= 253_402_300_799 && $0.upper - $0.lower <= 1096 * 86400
                && $0.sensor.count == 64 && $0.sensor.allSatisfy { $0.isHexDigit }
        }) else { throw CloudGraphError.invalid("Invalid history index.") }
        return entries
    }
    private func remember(_ entries: [Entry], at directory: URL) {
        recentIndexes.removeAll { $0 == directory }; recentIndexes.append(directory)
        indexes[directory] = entries
        while recentIndexes.count > 8 { indexes.removeValue(forKey: recentIndexes.removeFirst()) }
    }
    private func entries(scope: String, sensorKey: String) throws -> [Entry] {
        let directory = directory(scope: scope, sensorKey: sensorKey)
        if let entries = indexes[directory] { return entries }
        // Never treat an unreadable/damaged index as permission to discard an archive.
        let entries = try decodeIndex(at: directory.appendingPathComponent("index.json"))
        guard entries.allSatisfy({ $0.scope == scope && $0.sensor == sensorKey }) else {
            throw CloudGraphError.invalid("Invalid history index scope.")
        }
        remember(entries, at: directory)
        return entries
    }
    private func commit(_ entries: [Entry], scope: String, sensorKey: String) throws {
        let data = try JSONEncoder().encode(entries)
        guard entries.count <= 65536, data.count <= 64 * 1024 * 1024 else {
            throw CloudGraphError.invalid("History index is too large.")
        }
        let directory = directory(scope: scope, sensorKey: sensorKey)
        try atomic(data, at: directory.appendingPathComponent("index.json"))
        remember(entries, at: directory)
    }
    private func open() throws {
        guard !initialized else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var attributes = URLResourceValues(); attributes.isExcludedFromBackup = true
        try url.setResourceValues(attributes)
        let marker = root.appendingPathComponent("imported-v3")
        if let legacyRoot, !FileManager.default.fileExists(atPath: marker.path) {
            let old = try decodeIndex(at: legacyRoot.appendingPathComponent("index.json"))
            let grouped = Dictionary(grouping: old) { $0.scope + "|" + $0.sensor }
            for group in grouped.values {
                guard let first = group.first else { continue }
                var current = try entries(scope: first.scope, sensorKey: first.sensor)
                for entry in group where !current.contains(where: { $0.id == entry.id }) {
                    let source = legacyRoot.appendingPathComponent(entry.id.uuidString + ".json")
                    guard FileManager.default.fileExists(atPath: source.path),
                          try source.resourceValues(forKeys: [.fileSizeKey]).fileSize == entry.bytes else { continue }
                    try atomic(Data(contentsOf: source), at: file(entry))
                    current.append(entry)
                }
                try commit(current, scope: first.scope, sensorKey: first.sensor)
            }
            try atomic(Data([1]), at: marker)
            // Preserve the old disposable cache until the OS removes it. Interrupted
            // imports can resume without losing the only copy of a downloaded page.
        }
        initialized = true
    }
    public func candidates(scope: String, sensor: String, now: Date = Date()) throws -> [Entry] {
        try open()
        return try entries(scope: scope, sensorKey: hash(sensor.uppercased()))
            .enumerated().filter { now.timeIntervalSince($0.element.created) >= -60 }.sorted {
            // Index order persists the last write when response timestamps tie.
            let a = $0.element
            let b = $1.element
            if a.created != b.created { return a.created > b.created }
            if a.mode != b.mode { return a.mode == .dense }
            return $0.offset > $1.offset
        }.map(\.element)
    }
    public func isFresh(_ entry: Entry, since date: Date) -> Bool { entry.created >= date }
    private func load(_ entry: Entry, sensor: String) throws -> CachedPage? {
        guard entry.sensor == hash(sensor.uppercased()) else { return nil }
        let url = file(entry)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == entry.bytes, entry.bytes <= Self.maximumPageBytes else { return nil }
        // File-system failures propagate instead of deleting valid stored coverage.
        let data = try Data(contentsOf: url)
        guard let cached = try? JSONDecoder().decode(CachedPage.self, from: data),
            Self.validPreparedValues(cached),
              let query = try? CloudHistoryPageQuery(sensor: sensor, since: entry.lower, until: entry.upper, mode: entry.mode),
              (try? query.validate(cached.page)) != nil else { return nil }
        return cached
    }
    private static func validPreparedValues(_ cached: CachedPage) -> Bool {
        guard let rows = cached.values else { return true }
        return rows.count == cached.page.measurements.count
            && rows.allSatisfy { values in
                values.count <= CloudGraphMetricName.allCases.count
                    && values.allSatisfy {
                        CloudGraphMetricName(rawValue: $0.key) != nil && $0.value.isFinite
                    }
            }
    }

    public func read(_ entry: Entry, sensor: String) throws -> CachedPage? {
        try open()
        let current = try entries(scope: entry.scope, sensorKey: entry.sensor)
        guard current.contains(where: { $0.id == entry.id }) else { return nil }
        let page = try load(entry, sensor: sensor)
        if page == nil {
            try commit(current.filter { $0.id != entry.id }, scope: entry.scope, sensorKey: entry.sensor)
            try? FileManager.default.removeItem(at: file(entry))
        }
        return page
    }
    private func merged(_ older: CachedPage, with newer: CachedPage, replacing bounds: ClosedRange<Int64>) -> CachedPage? {
        let prepared = older.decoderKey == newer.decoderKey && older.values != nil && newer.values != nil
        var rows: [Int64: (CloudHistoryPage.Reading, [String: Double])] = [:]
        for (source, page) in [older, newer].enumerated() {
            for (index, row) in page.page.measurements.enumerated() where source == 1 || !bounds.contains(row.timestamp) {
                rows[row.timestamp] = (row, prepared ? page.values![index] : [:])
            }
        }
        guard rows.count <= CloudHistoryPageQuery.pageSize else { return nil }
        let ordered = rows.values.sorted { $0.0.timestamp > $1.0.timestamp }
        return CachedPage(page: CloudHistoryPage(sensor: newer.page.sensor, measurements: ordered.map { $0.0 }),
                          decoderKey: prepared ? newer.decoderKey : nil, values: prepared ? ordered.map { $0.1 } : nil)
    }
    public func save(_ page: CloudHistoryPage, query: CloudHistoryPageQuery,
                     covered: ClosedRange<Int64>, scope: String, now: Date = Date(),
                     decoderKey: String? = nil, values: [[String: Double]]? = nil) throws {
        try Task.checkCancellation()
        try query.validate(page)
        guard covered.lowerBound >= query.since, covered.upperBound <= query.until else {
            throw CloudGraphError.invalid("Invalid stored coverage.")
        }
        try CloudHistoryPageQuery(sensor: query.sensor, since: covered.lowerBound, until: covered.upperBound, mode: query.mode).validate(page)
        try open()
        let sensorKey = hash(query.sensor)
        let current = try entries(scope: scope, sensorKey: sensorKey)
        var combined = CachedPage(page: page, decoderKey: decoderKey, values: values)
        var bounds = covered
        let created = now
        var replaced = Set(current.filter { $0.mode == query.mode && $0.created <= now && $0.lower >= covered.lowerBound && $0.upper <= covered.upperBound }.map(\.id))
        // Only equal response times can share one freshness marker. Combining different
        // times would let a delayed response replace newer readings or empty coverage.
        for entry in current.reversed().filter({ $0.mode == query.mode && $0.created == now && !replaced.contains($0.id) }).prefix(32) {
            guard entry.lower <= bounds.upperBound + 1, entry.upper + 1 >= bounds.lowerBound,
                  max(entry.upper, bounds.upperBound) - min(entry.lower, bounds.lowerBound) <= 1096 * 86400,
                  !current.contains(where: { $0.id != entry.id && !replaced.contains($0.id)
                      && $0.lower <= max(bounds.upperBound, entry.upper) && $0.upper >= min(bounds.lowerBound, entry.lower) }),
                  let old = try load(entry, sensor: query.sensor), let joined = merged(old, with: combined, replacing: bounds) else { continue }
            if let maximumBytes, try JSONEncoder().encode(joined).count > maximumBytes { continue }
            combined = joined; bounds = min(bounds.lowerBound, entry.lower)...max(bounds.upperBound, entry.upper)
            replaced.insert(entry.id)
        }
        let data = try JSONEncoder().encode(combined)
        guard data.count <= Self.maximumPageBytes else { throw CloudGraphError.invalid("History page is too large.") }
        if let maximumBytes, data.count > maximumBytes { return }
        var remaining = current.filter { !replaced.contains($0.id) }
        // Explicit budgets support bounded fixtures; production archives do not evict.
        if let maximumBytes {
            var size = remaining.reduce(0) { $0 + $1.bytes }
            while !remaining.isEmpty && size + data.count > maximumBytes {
                let old = remaining.removeFirst(); size -= old.bytes; replaced.insert(old.id)
            }
        }
        let entry = Entry(id: UUID(), scope: scope, sensor: sensorKey, mode: query.mode,
                          lower: bounds.lowerBound, upper: bounds.upperBound, created: created, bytes: data.count)
        try atomic(data, at: file(entry))
        do { try commit(remaining + [entry], scope: scope, sensorKey: sensorKey) }
        catch { try? FileManager.default.removeItem(at: file(entry)); throw error }
        for old in current where replaced.contains(old.id) { try? FileManager.default.removeItem(at: file(old)) }
    }
    public func prune(sensor: String, before cutoff: Int64,
                      authorize: (_ mutation: () throws -> Void) throws -> Bool = { try $0(); return true }) throws {
        try open()
        let sensor = sensor.uppercased()
        let sensorKey = hash(sensor)
        guard try previews.prune(sensor: sensor, before: cutoff, authorize: authorize) else { return }
        let scopes = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        for scopeDirectory in scopes where (try scopeDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let directory = scopeDirectory.appendingPathComponent(sensorKey, isDirectory: true)
            let index = directory.appendingPathComponent("index.json")
            guard FileManager.default.fileExists(atPath: index.path) else { continue }
            let current = try indexes[directory] ?? decodeIndex(at: index)
            let expired = current.filter { $0.lower < cutoff }
            guard let first = expired.first else { continue }
            var replacements: [UUID: Entry] = [:]
            var prepared: [Entry] = []
            var committed = false
            defer {
                // An intervening upgrade/unknown plan leaves the old index and
                // pages intact. Only discard our unpublished replacement files.
                for entry in committed ? expired : prepared { try? FileManager.default.removeItem(at: file(entry)) }
            }
            for entry in expired where entry.upper >= cutoff {
                try Task.checkCancellation()
                guard let old = try load(entry, sensor: sensor) else { continue }
                let keep = old.page.measurements.indices.filter { old.page.measurements[$0].timestamp >= cutoff }
                let trimmed = CachedPage(page: .init(sensor: sensor, measurements: keep.map { old.page.measurements[$0] }),
                    decoderKey: old.decoderKey, values: old.values.map { rows in keep.map { rows[$0] } })
                let data = try JSONEncoder().encode(trimmed)
                let next = Entry(id: UUID(), scope: entry.scope, sensor: sensorKey, mode: entry.mode,
                                 lower: cutoff, upper: entry.upper, created: entry.created, bytes: data.count)
                try atomic(data, at: file(next)); replacements[entry.id] = next; prepared.append(next)
            }
            try Task.checkCancellation()
            // Decode/encode files outside the plan lock. Only publishing the new
            // index shares the sensor write transaction; unlink obsolete files afterward.
            let updated = current.compactMap { $0.lower >= cutoff ? $0 : replacements[$0.id] }
            let allowed = try authorize {
                try commit(updated, scope: first.scope, sensorKey: sensorKey)
                // Authorization can throw when its database transaction finishes.
                // Keep any pages already referenced by the published file index.
                committed = true
            }
            if !allowed { return }
        }
    }
    public func remove(scope: String, sensor: String) throws {
        try open()
        previews.remove(scope: scope, sensor: sensor)
        let sensorKey = hash(sensor.uppercased())
        let current = try entries(scope: scope, sensorKey: sensorKey)
        try commit([], scope: scope, sensorKey: sensorKey)
        for entry in current { try? FileManager.default.removeItem(at: file(entry)) }
    }
}

/// Small disposable drawing previews. Never used as raw readings or export input.
public final class CloudHistoryPreviewStore: @unchecked Sendable {
    private struct Snapshot: Codable {
        let key: String
        let scope: String
        let sensor: String
        let plot: CloudHistoryPlot
        let coverage: [ClosedRange<Int64>]
    }
    private let root: URL
    private let memoryLock = NSLock()
    private let diskLock = NSLock()
    private var memory: [String: Snapshot] = [:]
    private var recent: [String] = []
    public init(directory: URL) { root = directory }
    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func id(scope: String, sensor: String, key: String) -> String { hash("\(scope)|\(sensor)|\(key)") }
    private func remember(_ item: Snapshot) {
        memoryLock.lock(); defer { memoryLock.unlock() }
        memory[item.key] = item
        recent.removeAll { $0 == item.key }; recent.append(item.key)
        while recent.count > 16 { memory.removeValue(forKey: recent.removeFirst()) }
    }
    private func valid(_ item: Snapshot) -> Bool {
        let plot = item.plot
        return plot.range.lowerBound >= 0 && plot.range.upperBound <= 253_402_300_799
            && plot.range.upperBound - plot.range.lowerBound <= 1096 * 86400
            && plot.samples.count <= CloudGraphMetricName.allCases.count
            && item.coverage.count <= 4096 && item.coverage.allSatisfy { plot.range.contains($0.lowerBound) && plot.range.contains($0.upperBound) }
            && plot.samples.values.allSatisfy { rows in
                rows.count <= CloudHistorySampler.maximumPoints
                    && zip(rows, rows.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp }
                    && rows.allSatisfy { plot.range.contains($0.timestamp) && $0.value.isFinite && $0.segment >= 0 }
            } && plot.totals.values.allSatisfy { $0.min.isFinite && $0.max.isFinite && ($0.mean?.isFinite ?? true) }
            && plot.counts.values.allSatisfy { $0 >= 0 }
    }
    private func preview(_ item: Snapshot?, query: CloudGraphQuery) -> CloudGraphSeries? {
        guard let item, item.plot.range.upperBound <= query.until,
              item.plot.range.upperBound >= query.since, item.plot.range.lowerBound <= query.until else { return nil }
        let range = query.since...query.until
        var series = CloudGraphSeries(sensor: query.sensors[0], name: "", since: query.since, until: query.until,
            resolutionSeconds: 1, offsetTemperature: 0, offsetHumidity: 0, offsetPressure: 0, points: [])
        series.history = CloudHistoryPlot(range: range,
            samples: item.plot.samples.mapValues { $0.filter { range.contains($0.timestamp) } },
            totals: item.plot.totals, counts: item.plot.counts, statisticsPartial: true)
        series.loadedRanges = item.coverage.compactMap {
            let lower = max(query.since, $0.lowerBound)
            let upper = min(query.until, $0.upperBound)
            return lower <= upper ? lower...upper : nil
        }
        return series
    }
    /// No file access; the UI can restore a visited graph before its first frame.
    public func peek(scope: String, key: String, query: CloudGraphQuery) -> CloudGraphSeries? {
        let key = id(scope: scope, sensor: query.sensors[0], key: key)
        memoryLock.lock(); let item = memory[key]; memoryLock.unlock()
        return preview(item, query: query)
    }
    /// Background pipeline only. A bad/missing disposable preview falls back to raw history.
    public func read(scope: String, key: String, query: CloudGraphQuery) -> CloudGraphSeries? {
        if let series = peek(scope: scope, key: key, query: query) { return series }
        diskLock.lock(); defer { diskLock.unlock() }
        let key = id(scope: scope, sensor: query.sensors[0], key: key)
        let file = root.appendingPathComponent(hash(query.sensors[0]) + "." + key + ".json")
        do {
            guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 2 * 1024 * 1024 else { return nil }
            let item = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            guard item.key == key, item.scope == hash(scope), item.sensor == hash(query.sensors[0]), valid(item) else { return nil }
            remember(item)
            return preview(item, query: query)
        } catch { return nil }
    }
    public func save(scope: String, key: String, series: CloudGraphSeries) {
        guard let plot = series.history, !plot.statisticsPartial else { return }
        let item = Snapshot(key: id(scope: scope, sensor: series.sensor, key: key), scope: hash(scope),
            sensor: hash(series.sensor), plot: plot, coverage: series.loadedRanges ?? [])
        guard valid(item) else { return }
        diskLock.lock(); defer { diskLock.unlock() }
        // A cleared or superseded stream must not put its preview back.
        guard !Task.isCancelled else { return }
        // Preview persistence failure must not fail a completed history load.
        do {
            let data = try JSONEncoder().encode(item)
            guard data.count <= 2 * 1024 * 1024 else { return }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: root.appendingPathComponent(item.sensor + "." + item.key + ".json"), options: [.atomic, .completeFileProtectionUnlessOpen])
            let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
                .filter { $0.pathExtension == "json" }.map { ($0, try $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])) }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
            var bytes = 0
            for (index, file) in files.enumerated() {
                bytes += file.1.fileSize ?? 0
                if index >= 64 || bytes > 32 * 1024 * 1024 { try? FileManager.default.removeItem(at: file.0) }
            }
        } catch { /* Retain the in-memory preview if the disk is full. */ }
        remember(item)
    }
    public func remove(scope: String, sensor: String) {
        _ = try? discard(sensor: sensor, scope: hash(scope), cutoff: nil) { try $0(); return true }
    }
    public func prune(sensor: String, before cutoff: Int64) {
        _ = try? prune(sensor: sensor, before: cutoff) { try $0(); return true }
    }
    func prune(sensor: String, before cutoff: Int64,
               authorize: (_ mutation: () throws -> Void) throws -> Bool) throws -> Bool {
        try discard(sensor: sensor, scope: nil, cutoff: cutoff, authorize: authorize)
    }
    private struct DiscardPlan {
        var memory: [(key: String, snapshot: Snapshot?)] = []
        var files: [(destination: URL, prepared: URL?)] = []
    }
    private func discard(sensor: String, scope: String?, cutoff: Int64?,
                         authorize: (_ mutation: () throws -> Void) throws -> Bool) throws -> Bool {
        // Take the preview lock before the database writer lock. File reads,
        // decoding, trimming and staging all finish before authorization begins.
        diskLock.lock(); defer { diskLock.unlock() }
        let plan = prepareDiscard(sensor: hash(sensor.uppercased()), scope: scope, cutoff: cutoff)
        defer { for file in plan.files { if let url = file.prepared { try? FileManager.default.removeItem(at: url) } } }
        return try authorize {
            memoryLock.lock()
            for item in plan.memory { memory[item.key] = item.snapshot }
            recent.removeAll { memory[$0] == nil }
            memoryLock.unlock()
            for file in plan.files {
                if let prepared = file.prepared {
                    do {
                        _ = try FileManager.default.replaceItemAt(file.destination, withItemAt: prepared)
                    } catch { try? FileManager.default.removeItem(at: file.destination) }
                } else { try? FileManager.default.removeItem(at: file.destination) }
            }
        }
    }
    private func prepareDiscard(sensor: String, scope: String?, cutoff: Int64?) -> DiscardPlan {
        func matches(_ item: Snapshot) -> Bool {
            item.sensor == sensor && (scope == nil || item.scope == scope)
                && (cutoff == nil || item.plot.range.lowerBound < cutoff!)
        }
        var plan = DiscardPlan()
        memoryLock.lock(); let snapshots = memory; memoryLock.unlock()
        for (key, item) in snapshots where matches(item) {
            plan.memory.append((key, retained(item, after: cutoff)))
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        // Recover disposable staging files left by an interrupted prune.
        for file in files where file.pathExtension == "prune" { try? FileManager.default.removeItem(at: file) }
        for file in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix(sensor + ".") {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
            guard size <= 2 * 1024 * 1024, let data = try? Data(contentsOf: file),
                  let item = try? JSONDecoder().decode(Snapshot.self, from: data) else {
                plan.files.append((file, nil)); continue
            }
            guard matches(item) else { continue }
            plan.files.append((file, stage(retained(item, after: cutoff))))
        }
        return plan
    }
    private func stage(_ item: Snapshot?) -> URL? {
        guard let item, let encoded = try? JSONEncoder().encode(item) else { return nil }
        let file = root.appendingPathComponent(UUID().uuidString + ".prune")
        do {
            try encoded.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            return file
        } catch { try? FileManager.default.removeItem(at: file); return nil }
    }
    private func retained(_ item: Snapshot, after cutoff: Int64?) -> Snapshot? {
        guard let cutoff, item.plot.range.upperBound >= cutoff else { return nil }
        let range = cutoff...item.plot.range.upperBound
        let plot = CloudHistoryPlot(range: range,
            samples: item.plot.samples.mapValues { $0.filter { $0.timestamp >= cutoff } },
            totals: [:], counts: [:], statisticsPartial: true)
        return Snapshot(key: item.key, scope: item.scope, sensor: item.sensor, plot: plot,
            coverage: item.coverage.compactMap {
                $0.upperBound >= cutoff ? max(cutoff, $0.lowerBound)...$0.upperBound : nil
            })
    }
}
