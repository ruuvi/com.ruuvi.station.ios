import Foundation

public struct CloudHistoryProgress: Sendable {
    public let series: CloudGraphSeries
    public let completedFraction: Double
    public let complete: Bool
    public let readings: Int
    public let networkPages: Int
    public let cachedPages: Int
    public let downloading: Bool
    public var preview = false
}

/// A bounded background producer. At most one prepared snapshot waits for the UI.
@available(iOS 15.0, macOS 12.0, *)
public enum CloudHistoryStream {
    public typealias Load = (CloudHistoryPageQuery) async throws -> CloudHistoryPage
    public typealias Decode = (CloudHistoryPage.Reading, String) -> [CloudGraphMetricName: Double]

    /// A stream keeps its original account/environment even when its next page
    /// starts after a sign-in change. Reject before requesting and before caching.
    public static func scopedLoad(scope: String, currentScope: @escaping () -> String?,
                                  load: @escaping Load) -> Load {
        { query in
            try Task.checkCancellation()
            guard currentScope() == scope else { throw CloudGraphError.unauthorized }
            let page = try await load(query)
            try Task.checkCancellation()
            guard currentScope() == scope else { throw CloudGraphError.unauthorized }
            return page
        }
    }

    public struct Refresh: Sendable {
        /// Gateway delivery can trail a reading's timestamp. Recheck this small overlap;
        /// the rest of the saved history remains authoritative.
        public static let liveOverlap: Int64 = 300
        public static func tail(after end: Int64, now: Date) -> Refresh {
            let start = max(0, end - liveOverlap)
            var value = Refresh(since: start, started: now)
            value.networkSince = start
            return value
        }
        /// Quick returns reuse recently verified pages; older pages still catch delayed uploads.
        public static func reopening(now: Date) -> Refresh {
            Refresh(since: max(0, Int64(now.timeIntervalSince1970) - 3600), started: now.addingTimeInterval(-60))
        }
        public let since: Int64
        public let started: Date
        public var networkSince: Int64?
        public var cacheOnly = false
        public var renderPoints = 400
        public init(recentHours: Int? = nil, now: Date = Date()) {
            since = recentHours.map { Int64(now.timeIntervalSince1970) - Int64($0) * 3600 } ?? .max
            started = now
        }
        public init(since: Int64, started: Date) { self.since = since; self.started = started }
    }

    public struct Options {
        public let cache: CloudHistoryPageCache
        public let now: Date
        public let decoderKey: String?
        public let refresh: Refresh?
        public let local: CloudHistoryLocalMerger.Load?
        public let previewKey: String?

        public init(
            cache: CloudHistoryPageCache = .shared, now: Date = Date(), decoderKey: String? = nil,
            refresh: Refresh? = nil, local: CloudHistoryLocalMerger.Load? = nil, previewKey: String? = nil
        ) {
            self.cache = cache
            self.now = now
            self.decoderKey = decoderKey
            self.refresh = refresh
            self.local = local
            self.previewKey = previewKey
        }
    }

    public static func snapshots(
        query: CloudGraphQuery, scope: String, options: Options = .init(),
                                 load: @escaping Load, decode: @escaping Decode)
        -> AsyncThrowingStream<CloudHistoryProgress, Error> {
        let producer = Producer(query: query, scope: scope, options: options, load: load, decode: decode)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .userInitiated) { await producer.produce(to: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Producer {
        let query: CloudGraphQuery
        let scope: String
        let options: Options
        let load: Load
        let decode: Decode

        private var cache: CloudHistoryPageCache { options.cache }
        private var now: Date { options.now }
        private var decoderKey: String? { options.decoderKey }
        private var refresh: Refresh? { options.refresh }
        private var local: CloudHistoryLocalMerger.Load? { options.local }
        private var previewKey: String? { options.previewKey }

        func produce(to continuation: AsyncThrowingStream<CloudHistoryProgress, Error>.Continuation) async {
            do {
                guard query.sensors.count == 1 else { throw CloudGraphError.invalid("Expected one history sensor.") }
                let savedPreview = (refresh?.cacheOnly == true ? nil : previewKey).flatMap {
                    cache.previews.read(scope: scope, key: $0, query: query)
                }
                if let saved = savedPreview {
                    continuation.yield(
                        CloudHistoryProgress(
                            series: saved, completedFraction: 0, complete: false,
                            readings: 0, networkPages: 0, cachedPages: 0, downloading: false, preview: true))
                }
                var run = Run(
                    query: query, split: Int64(now.timeIntervalSince1970) - 86400,
                    renderPoints: refresh?.renderPoints ?? 400)
                run.displayPreview = savedPreview
                let restored = try await restoreCache(initial: run, to: continuation)
                run = restored.run
                let hasStaleRecent = restored.hasStaleRecent
                let pageLoader = CloudHistoryPagePipeline(load: load)
                let requests = try requests(for: run)
                run.networkTotal = requests.reduce(0) { $0 + $1.until - $1.since + 1 }
                for request in refresh?.cacheOnly == true ? [] : requests {
                    run.downloading = true
                    run.publish(to: continuation, force: true)
                    try await pageLoader.pages(request) { page, request, covered in
                        let values = try await run.include(
                            page, ranges: [covered], mode: request.mode, decode: decode, local: local)
                        run.networkPages += 1
                        run.networkCovered += covered.upperBound - covered.lowerBound + 1
                        try await cache.save(
                            page, query: request, covered: covered, scope: scope, now: now,
                            decoderKey: decoderKey, values: decoderKey == nil ? nil : values)
                        let refreshingRecent = hasStaleRecent && refresh.map { covered.lowerBound >= $0.since } == true
                        if !refreshingRecent { run.publish(to: continuation, force: run.networkPages == 1) }
                    }
                }
                if let previewKey, refresh?.cacheOnly != true {
                    var series = run.summary.series
                    series.loadedRanges = run.combinedCoverage.ranges
                    series.history?.statisticsPartial = !run.combinedCoverage.missing(in: query.since...query.until)
                        .isEmpty
                    cache.previews.save(scope: scope, key: previewKey, series: series)
                }
                run.publish(to: continuation, force: true, complete: true)
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }

        private func requests(for run: Run) throws -> [CloudHistoryPageQuery] {
            // Stored coverage is independent of today's dense/sparse request boundary.
            var requests: [CloudHistoryPageQuery] = []
            let stored = run.combinedCoverage
            for mode in [CloudHistoryPageQuery.Mode.dense, .sparse] {
                guard let lane = run.lane(mode) else { continue }
                let lower = max(lane.lowerBound, options.refresh?.networkSince ?? lane.lowerBound)
                guard lower <= lane.upperBound else { continue }
                for gap in stored.missing(in: lower...lane.upperBound).reversed() {
                    requests.append(
                        try CloudHistoryPageQuery(
                            sensor: query.sensors[0], since: gap.lowerBound, until: gap.upperBound, mode: mode))
                }
            }
            return requests
        }

        private func restoreCache(
            initial: Run, to continuation: AsyncThrowingStream<CloudHistoryProgress, Error>.Continuation
        ) async throws -> (run: Run, hasStaleRecent: Bool) {
            var run = initial
            var preview = initial
            var hasStaleRecent = false
            let candidates = try await cache.candidates(scope: scope, sensor: query.sensors[0], now: now)
            for entry in candidates {
                try Task.checkCancellation()
                let lane = query.since...query.until
                guard entry.lower <= lane.upperBound,
                    entry.upper >= lane.lowerBound
                else { continue }
                let range = max(entry.lower, lane.lowerBound)...min(entry.upper, lane.upperBound)
                let loaded = preview.combinedCoverage
                let missing = loaded.missing(in: range)
                guard !missing.isEmpty, let cached = try await cache.read(entry, sensor: query.sensors[0]) else {
                    continue
                }
                let prepared = decoderKey != nil && cached.decoderKey == decoderKey ? cached.values : nil
                let values = try await preview.include(
                    cached.page, ranges: missing, mode: entry.mode, decode: decode, prepared: prepared, local: local
                )
                preview.cachedPages += 1
                var reusable = missing
                if let refresh, refresh.since != .max,
                    !(await cache.isFresh(entry, since: refresh.started)) {
                    hasStaleRecent = hasStaleRecent || missing.contains { $0.upperBound >= refresh.since }
                    reusable = missing.compactMap { range in
                        let upper = min(range.upperBound, refresh.since - 1)
                        return upper >= range.lowerBound ? range.lowerBound...upper : nil
                    }
                }
                if !hasStaleRecent {
                    // Until a stale recent interval is encountered these
                    // states are identical. Reuse the reduction instead of
                    // re-reading local pages and sampling every row twice.
                    run = preview
                } else {
                    _ = try await run.include(
                        cached.page, ranges: reusable, mode: entry.mode, decode: decode, prepared: values,
                        local: local)
                    run.cachedPages += 1
                }
                preview.publish(to: continuation)
            }
            preview.publish(to: continuation, force: true)
            return (run, hasStaleRecent)
        }
    }

    private struct Run {
        let query: CloudGraphQuery
        let split: Int64
        var summary: CloudHistorySampler
        var coverage: [CloudHistoryPageQuery.Mode: CloudHistoryRanges] = [:]
        var networkPages = 0
        var displayPreview: CloudGraphSeries?
        var cachedPages = 0
        var downloading = false
        var networkTotal: Int64 = 0
        var networkCovered: Int64 = 0
        var combinedCoverage: CloudHistoryRanges {
            var combined = CloudHistoryRanges()
            for range in coverage.values.flatMap(\.ranges) { combined.insert(range) }
            return combined
        }
        var lastPublish: TimeInterval = 0
        init(query: CloudGraphQuery, split: Int64, renderPoints: Int) {
            self.query = query; self.split = split; summary = CloudHistorySampler(query: query, maximumPoints: renderPoints)
        }
        func lane(_ mode: CloudHistoryPageQuery.Mode) -> ClosedRange<Int64>? {
            let lower = mode == .dense ? max(query.since, split + 1) : query.since
            let upper = mode == .sparse ? min(query.until, split) : query.until
            return lower <= upper ? lower...upper : nil
        }
        mutating func include(_ page: CloudHistoryPage, ranges: [ClosedRange<Int64>],
                              mode: CloudHistoryPageQuery.Mode, decode: Decode,
                              prepared: [[String: Double]]? = nil, local: CloudHistoryLocalMerger.Load? = nil) async throws -> [[String: Double]] {
            var saved: [[String: Double]] = []
            var rows: [(Int64, [CloudGraphMetricName: Double])] = []
            for (index, row) in page.measurements.enumerated() {
                try Task.checkCancellation()
                guard ranges.contains(where: { $0.contains(row.timestamp) }) else { saved.append([:]); continue }
                let values: [CloudGraphMetricName: Double]
                if let prepared {
                    values = Dictionary(uniqueKeysWithValues: prepared[index].compactMap { key, value in
                        CloudGraphMetricName(rawValue: key).map { ($0, value) }
                    })
                } else { values = decode(row, query.sensors[0]) }
                rows.append((row.timestamp, values))
                saved.append(Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) }))
            }
            for range in ranges {
                let cloudRows = rows.filter { range.contains($0.0) }
                if let local {
                    var merged = summary
                    try await CloudHistoryLocalMerger.merge(cloud: cloudRows, range: range, local: local) { merged.addPage($0) }
                    summary = merged
                } else { summary.addPage(cloudRows) }
                coverage[mode, default: CloudHistoryRanges()].insert(range)
            }
            return saved
        }
        mutating func publish(to continuation: AsyncThrowingStream<CloudHistoryProgress, Error>.Continuation,
                              force: Bool = false, complete: Bool = false) {
            let clock = ProcessInfo.processInfo.systemUptime
            guard force || clock - lastPublish >= 0.25 else { return }
            lastPublish = clock
            let fraction: Double
            if complete {
                fraction = 1
            } else {
                fraction = networkTotal > 0 ? min(1, Double(networkCovered) / Double(networkTotal)) : 0
            }
            let combined = combinedCoverage
            var series = summary.series
            series.loadedRanges = combined.ranges
            series.history?.statisticsPartial = complete && !combined.missing(in: query.since...query.until).isEmpty
            continuation.yield(CloudHistoryProgress(series: complete ? series : displayPreview ?? series, completedFraction: fraction,
                complete: complete, readings: summary.readingCount, networkPages: networkPages, cachedPages: cachedPages,
                downloading: downloading && !complete, preview: displayPreview != nil && !complete))
        }
    }
}
