import Foundation

/// A display sample is not a measurement bucket. Values and timestamps are real
/// readings; statistics describe all readings in the requested window.
public struct CloudHistoryPlot: Codable, Sendable {
    public let range: ClosedRange<Int64>
    public let samples: [CloudGraphMetricName: [CloudGraphSample]]
    public let totals: [CloudGraphMetricName: CloudGraphStatistics]
    public let counts: [CloudGraphMetricName: Int]
    public var statisticsPartial = false

    public func statistics(_ metric: CloudGraphMetricName, in visible: ClosedRange<Double>) -> CloudGraphStatistics? {
        // A clipped overview cannot supply exact detail statistics. Keep them
        // pending until the viewport's own raw-reading reduction is available.
        guard visible.lowerBound.isFinite, visible.upperBound.isFinite,
              floor(visible.lowerBound) <= Double(range.lowerBound),
              ceil(visible.upperBound) >= Double(range.upperBound) else { return nil }
        return totals[metric]
    }
}

/// Page-wise extrema reduction. Memory is independent of the number of readings:
/// 400 samples per metric plus page summaries and actual gaps (at least an hour).
public struct CloudHistorySampler: Sendable {
    public static let maximumPoints = 400
    private static let bucketCount = (maximumPoints - 2) / 2
    private struct Point: Sendable {
        let time: Int64
        let value: Double
    }
    private struct Piece: Sendable {
        let first: Point
        var last: Point
        var minimum: Double
        var maximum: Double
        var area: Double = 0
        var count = 1
        mutating func add(_ point: Point) {
            area += Double(point.time - last.time) * (last.value + point.value) / 2
            minimum = min(minimum, point.value)
            maximum = max(maximum, point.value)
            last = point
            count += 1
        }
    }
    private struct Reduction: Sendable {
        let maximumPoints: Int
        var bucketCount: Int { (maximumPoints - 2) / 2 }
        var low: [Int: Point] = [:]
        var high: [Int: Point] = [:]
        var small: [Point]? = []
        var pieces: [Piece] = []
        var gapEnds: [Int64] = []
        var gapEdges: [Point] = []

        mutating func add(_ points: [Point], range: ClosedRange<Int64>) {
            guard let first = points.first else { return }
            var piece = Piece(first: first, last: first, minimum: first.value, maximum: first.value)
            for (index, point) in points.enumerated() {
                if index > 0 {
                    if point.time - piece.last.time > 3600 {
                        gapEnds.append(point.time)
                        if gapEdges.count < maximumPoints - 4 { gapEdges += [piece.last, point] }
                    }
                    piece.add(point)
                }
                let bin = min(bucketCount - 1, Int(Double(point.time - range.lowerBound)
                    / Double(max(1, range.upperBound - range.lowerBound + 1)) * Double(bucketCount)))
                if low[bin] == nil || point.value < low[bin]!.value
                    || (point.value == low[bin]!.value && point.time < low[bin]!.time) { low[bin] = point }
                if high[bin] == nil || point.value > high[bin]!.value
                    || (point.value == high[bin]!.value && point.time > high[bin]!.time) { high[bin] = point }
                if small != nil {
                    if small!.count < maximumPoints { small!.append(point) } else { small = nil }
                }
            }
            pieces.append(piece)
        }

        func finish() -> (samples: [CloudGraphSample], statistics: CloudGraphStatistics, count: Int)? {
            let ordered = pieces.sorted { $0.first.time < $1.first.time }
            guard let first = ordered.first?.first, let last = ordered.last?.last else { return nil }
            var ends = gapEnds
            var edges = gapEdges
            var area = 0.0
            var minimum = Double.infinity
            var maximum = -Double.infinity
            var count = 0
            var previous: Point?
            for piece in ordered {
                if let previous {
                    area += Double(piece.first.time - previous.time) * (previous.value + piece.first.value) / 2
                    if piece.first.time - previous.time > 3600 {
                        ends.append(piece.first.time)
                        if edges.count < maximumPoints - 4 { edges += [previous, piece.first] }
                    }
                }
                area += piece.area
                minimum = min(minimum, piece.minimum); maximum = max(maximum, piece.maximum)
                count += piece.count
                previous = piece.last
            }
            let extrema = Array(low.values) + Array(high.values)
            var retained: [Int64: Point] = [:]
            if let small {
                for point in small { retained[point.time] = point }
            } else {
                // Preserve endpoints and global extrema before spending the
                // remaining budget on gap edges and representative bin extrema.
                let byValue: (Point, Point) -> Bool = { ($0.value, $0.time) < ($1.value, $1.time) }
                for point in [first, last] + [extrema.min(by: byValue), extrema.max(by: byValue)].compactMap({ $0 }) {
                    retained[point.time] = point
                }
                if ends.count * 2 < maximumPoints - 4 {
                    for point in edges { retained[point.time] = point }
                }
                let candidates = extrema.filter { retained[$0.time] == nil }.sorted { $0.time < $1.time }
                let capacity = maximumPoints - retained.count
                for index in 0..<min(capacity, candidates.count) {
                    let point = candidates[index * candidates.count / min(capacity, candidates.count)]
                    retained[point.time] = point
                }
            }
            let points = retained.values.sorted { $0.time < $1.time }
            ends.sort()
            var gap = 0
            var samples: [CloudGraphSample] = []
            for point in points {
                guard samples.last?.timestamp != point.time else { continue }
                while gap < ends.count && ends[gap] <= point.time { gap += 1 }
                samples.append(CloudGraphSample(timestamp: point.time, value: point.value, segment: gap))
            }
            let average = last.time > first.time ? area / Double(last.time - first.time) : last.value
            return (samples, CloudGraphStatistics(min: minimum, max: maximum, mean: average), count)
        }
    }
    private let maximumPoints: Int
    private let query: CloudGraphQuery
    private var reductions: [CloudGraphMetricName: Reduction] = [:]
    public private(set) var readingCount = 0

    public init(query: CloudGraphQuery, maximumPoints: Int = 400) {
        self.query = query; self.maximumPoints = min(1200, max(400, maximumPoints))
    }

    /// Rows must belong to disjoint, validated page coverage. A page is sorted
    /// once, off the main thread; no per-measurement objects reach DGCharts.
    public mutating func addPage(_ rows: [(Int64, [CloudGraphMetricName: Double])]) {
        let rows = rows.filter { query.since <= $0.0 && $0.0 <= query.until }.sorted { $0.0 < $1.0 }
        readingCount += rows.count
        for metric in query.metrics {
            let points = rows.compactMap { time, values -> Point? in
                guard let value = values[metric], value.isFinite else { return nil }
                return Point(time: time, value: value)
            }
            reductions[metric, default: Reduction(maximumPoints: maximumPoints)].add(points, range: query.since...query.until)
        }
    }

    public var series: CloudGraphSeries {
        var samples: [CloudGraphMetricName: [CloudGraphSample]] = [:]
        var totals: [CloudGraphMetricName: CloudGraphStatistics] = [:]
        var counts: [CloudGraphMetricName: Int] = [:]
        for (metric, reduction) in reductions {
            guard let finished = reduction.finish() else { continue }
            samples[metric] = finished.samples
            totals[metric] = finished.statistics
            counts[metric] = finished.count
        }
        var series = CloudGraphSeries(sensor: query.sensors[0], name: "", since: query.since, until: query.until,
            resolutionSeconds: 1, offsetTemperature: 0, offsetHumidity: 0, offsetPressure: 0, points: [])
        series.history = CloudHistoryPlot(range: query.since...query.until, samples: samples, totals: totals, counts: counts)
        return series
    }
}

public enum CloudHistoryStatisticsPhase: Sendable { case ready, updating, partial, failed }
public struct CloudHistoryStatisticsDisplay: Sendable {
    public let values: CloudGraphStatistics?
    public let phase: CloudHistoryStatisticsPhase
    public init(values: CloudGraphStatistics?, phase: CloudHistoryStatisticsPhase) {
        self.values = values; self.phase = phase
    }
}

public extension CloudGraphSeries {
    /// Retain an already-loaded plot when disposable raw pages were evicted. The newly checked tail, including its late-arrival overlap, replaces it.
    /// Statistics remain explicitly partial and always come from actual available readings, not these plot samples.
    func preservingLoadedHistory(_ previous: CloudGraphSeries) -> CloudGraphSeries {
        guard var history, history.statisticsPartial, let prior = previous.history else { return self }
        var result = self
        var merged: [CloudGraphMetricName: [CloudGraphSample]] = [:]
        for metric in Set(prior.samples.keys).union(history.samples.keys) {
            let checked = loadedRanges ?? []
            let old = prior.samples[metric, default: []].filter { row in
                since <= row.timestamp && row.timestamp <= until && !checked.contains { $0.contains(row.timestamp) }
            }
            let points = Self.joinLiveSamples(old: old, fresh: history.samples[metric, default: []])
            merged[metric] = Self.reduceLiveSamples(points, since: since, until: until)
        }
        history = CloudHistoryPlot(range: history.range, samples: merged, totals: history.totals, counts: history.counts, statisticsPartial: true)
        result.history = history
        var coverage = CloudHistoryRanges()
        for range in (previous.loadedRanges ?? []) + (loadedRanges ?? []) {
            let lower = max(since, range.lowerBound)
            let upper = min(until, range.upperBound)
            if lower <= upper { coverage.insert(lower...upper) }
        }
        result.loadedRanges = coverage.ranges
        return result
    }
    /// Segment IDs are local to each plot. Preserve each source's real gaps and
    /// join across the refreshed boundary only when the readings are within an hour.
    private static func joinLiveSamples(old: [CloudGraphSample], fresh: [CloudGraphSample]) -> [CloudGraphSample] {
        let rows = (old.map { ($0, false) } + fresh.map { ($0, true) }).sorted { $0.0.timestamp < $1.0.timestamp }
        var segment = 0
        return rows.enumerated().map { index, item in
            let (row, source) = item
            if index > 0 {
                let (before, previousSource) = rows[index - 1]
                let joined = source == previousSource ? before.segment == row.segment : row.timestamp - before.timestamp <= 3600
                if !joined { segment += 1 }
            }
            return CloudGraphSample(timestamp: row.timestamp, value: row.value, segment: segment)
        }
    }
    private static func reduceLiveSamples(_ points: [CloudGraphSample], since: Int64, until: Int64) -> [CloudGraphSample] {
        guard points.count > CloudHistorySampler.maximumPoints else { return points }
        let bins = (CloudHistorySampler.maximumPoints - 2) / 2
        var selected: [Int64: CloudGraphSample] = [:]
        if let first = points.first { selected[first.timestamp] = first }
        if let last = points.last { selected[last.timestamp] = last }
        let groups = Dictionary(grouping: points) { min(bins - 1, max(0, Int(Double($0.timestamp - since) / Double(until - since + 1) * Double(bins)))) }
        for group in groups.values {
            if let low = group.min(by: { $0.value < $1.value }) { selected[low.timestamp] = low }
            if let high = group.max(by: { $0.value < $1.value }) { selected[high.timestamp] = high }
        }
        return selected.values.sorted { $0.timestamp < $1.timestamp }
    }
}
