import Foundation

/// Keeps an overview, exact visible detail and two bounded neighboring drawings. A saved drawing preview may supply the initial overview.
public struct CloudGraphViewport: Sendable {
    public struct Window: Equatable, Sendable {
        public let since: Int64
        public let until: Int64
        public init(since: Int64, until: Int64) { self.since = since; self.until = until }
        public var range: ClosedRange<Double> { Double(since)...Double(until) }
    }

    public struct Request: Equatable, Sendable {
        public let id: UUID
        public let window: Window
    }

    public private(set) var overview: CloudGraphSeries
    public private(set) var detail: CloudGraphSeries?
    public private(set) var contexts: [CloudGraphSeries] = []
    public private(set) var visible: Window
    public var historyFailed = false
    public var historyLoading = false
    public private(set) var pending: Request?
    private var detailWindow: Window?
    public var timeline: Window { Window(since: overview.since, until: overview.until) }
    public var isZoomed: Bool { visible != timeline }
    public var hasCompleteVisibleDetail: Bool { pending == nil && detail != nil && detailWindow == visible }

    public init(overview: CloudGraphSeries) {
        self.overview = overview
        visible = Window(since: overview.since, until: overview.until)
    }

    /// Round outwards so fractional chart coordinates cannot omit edge readings.
    /// Returning to the overview invalidates any outstanding detail response.
    public mutating func move(to range: ClosedRange<Double>, force: Bool = false) -> Request? {
        guard range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
        let lower = max(Double(overview.since), range.lowerBound)
        let upper = min(Double(overview.until), range.upperBound)
        guard lower < upper else { return nil }
        let proposed = Window(since: Int64(floor(lower)), until: Int64(ceil(upper)))
        let window: Window
        if proposed.since - timeline.since <= 1 && timeline.until - proposed.until <= 1 { window = timeline }
        else if abs(proposed.since - visible.since) <= 1 && abs(proposed.until - visible.until) <= 1 { window = visible }
        else { window = proposed }
        if !force, visible == window, pending != nil { return nil }
        visible = window
        historyFailed = false
        pending = nil
        if window == timeline {
            detail = nil
            detailWindow = nil
            return nil
        }
        if !force, detail != nil, detailWindow == window { return nil }
        let request = Request(id: UUID(), window: window)
        pending = request
        return request
    }

    @discardableResult
    public mutating func accept(_ series: CloudGraphSeries, for request: Request, complete: Bool = true) -> Bool {
        guard pending == request, series.sensor == overview.sensor,
              series.since >= request.window.since, series.since <= request.window.until,
              series.until >= series.since, series.until <= request.window.until else { return false }
        historyFailed = false
        detail = series
        detailWindow = complete ? request.window : nil
        if complete { pending = nil }
        return true
    }

    public mutating func invalidatePreparedContexts() {
        contexts.removeAll()
        detailWindow = nil
    }

    public mutating func retainContext(_ series: CloudGraphSeries) {
        guard series.sensor == overview.sensor, series.history != nil else { return }
        contexts.removeAll { $0.since == series.since && $0.until == series.until }
        contexts = Array(contexts.suffix(1)) + [series]
    }

    public mutating func replaceOverview(_ series: CloudGraphSeries) {
        guard series.sensor == overview.sensor, series.since == overview.since, series.until == overview.until else { return }
        historyFailed = false
        overview = series
    }

    public mutating func fail(_ request: Request) {
        if pending == request { pending = nil }
    }

    // Drop whole overview buckets that intersect the detail window. Keeping part of
    // their aggregate would double count observations or invent finer measurements.
    private var displaySeries: [CloudGraphSeries] {
        if overview.history != nil {
            // Finer prepared windows win, regardless of which request finished last.
            let series = ([overview] + (isZoomed ? contexts : []) + (detail.map { [$0] } ?? [])).enumerated().sorted {
                let a = $0.element.until - $0.element.since
                let b = $1.element.until - $1.element.since
                return a == b ? $0.offset < $1.offset : a > b
            }.map(\.element)
            return series.enumerated().map { index, item in
                var result = item
                var excluded = CloudHistoryRanges()
                for later in series.dropFirst(index + 1) {
                    for range in later.loadedRanges ?? [later.since...later.until] { excluded.insert(range) }
                }
                result.loadedRanges = (item.loadedRanges ?? [item.since...item.until]).flatMap { excluded.missing(in: $0) }
                if let history = item.history {
                    result.history = CloudHistoryPlot(range: history.range,
                        samples: history.samples.mapValues { Self.excluding($0, ranges: excluded.ranges) },
                        totals: history.totals, counts: history.counts, statisticsPartial: history.statisticsPartial)
                }
                return result
            }
        }
        guard let detail else { return [overview] }
        let detailRanges = detail.loadedRanges ?? [detail.since...detail.until]
        let points = overview.points.filter { point in
            !detailRanges.contains { point.timestamp <= $0.upperBound && point.timestamp + overview.resolutionSeconds > $0.lowerBound }
        }
        var outside = CloudGraphSeries(
            sensor: overview.sensor, name: overview.name, since: overview.since, until: overview.until,
            resolutionSeconds: overview.resolutionSeconds,
            offsetTemperature: overview.offsetTemperature, offsetHumidity: overview.offsetHumidity,
            offsetPressure: overview.offsetPressure, points: points
        )
        if let ranges = overview.loadedRanges {
            var excluded = CloudHistoryRanges()
            for range in detailRanges { excluded.insert(range) }
            outside.loadedRanges = ranges.flatMap { excluded.missing(in: $0) }
        }
        if let history = overview.history {
            outside.history = CloudHistoryPlot(range: history.range,
                samples: history.samples.mapValues { Self.excluding($0, ranges: detailRanges) },
                totals: [:], counts: [:])
        }
        return [outside, detail]
    }

    public var loadedRanges: [ClosedRange<Int64>]? {
        let series = displaySeries
        guard series.contains(where: { $0.loadedRanges != nil }) else { return nil }
        var covered = CloudHistoryRanges()
        for item in series {
            for range in item.loadedRanges ?? [item.since...item.until] { covered.insert(range) }
        }
        return covered.ranges
    }

    public func isLoaded(_ range: ClosedRange<Double>) -> Bool {
        guard let ranges = loadedRanges else { return true }
        let start = max(Double(timeline.since), range.lowerBound)
        let end = min(Double(timeline.until), range.upperBound)
        guard start.isFinite, end.isFinite, start <= end else { return true }
        let lower = Int64(floor(start))
        let upper = Int64(ceil(end))
        var covered = CloudHistoryRanges()
        for range in ranges { covered.insert(range) }
        return covered.missing(in: lower...upper).isEmpty
    }

    public func segments(_ metric: CloudGraphMetricName) -> [[CloudGraphSample]] {
        if overview.history != nil { return rawSegments(metric) }
        return displaySeries.flatMap { Self.coveredSegments($0, metric: metric) }
            .sorted { ($0.first?.timestamp ?? 0) < ($1.first?.timestamp ?? 0) }
    }

    private static func excluding(_ samples: [CloudGraphSample], ranges: [ClosedRange<Int64>]) -> [CloudGraphSample] {
        samples.filter { sample in !ranges.contains { $0.contains(sample.timestamp) } }
    }

    private static func coveredSegments(_ series: CloudGraphSeries, metric: CloudGraphMetricName)
        -> [[CloudGraphSample]] {
        let samples = series.samples(metric)
        var covered: [[CloudGraphSample]] = []
        if let ranges = series.loadedRanges {
            for range in ranges { covered.append(samples.filter { range.contains($0.timestamp) }) }
        } else {
            covered = [samples]
        }
        return covered.flatMap { samples in
            let groups = Dictionary(grouping: samples, by: \.segment)
            return groups.keys.sorted().map { groups[$0]! }
        }
    }

    /// Raw overview and detail are drawings of the same readings. Their request
    /// boundary must not become a gap: at minute zoom that can leave just one
    /// isolated point and remove the line/fill on both sides of it.
    private func rawSegments(_ metric: CloudGraphMetricName) -> [[CloudGraphSample]] {
        typealias Located = (sample: CloudGraphSample, source: Int)
        var byTime: [Int64: Located] = [:]
        var coverage = CloudHistoryRanges()
        for (source, series) in displaySeries.enumerated() {
            let ranges = series.loadedRanges ?? [series.since...series.until]
            for range in ranges { coverage.insert(range) }
            for sample in series.samples(metric) where ranges.contains(where: { $0.contains(sample.timestamp) }) {
                // Detail follows overview, so an exact timestamp always uses detail.
                byTime[sample.timestamp] = (sample, source)
            }
        }
        // A reduced overview can have drawing vertices hours apart even when its
        // original readings were continuous. Preserve that known continuity at a
        // detail seam, instead of treating drawing distance as a measurement gap.
        let continuous = ([overview] + contexts + (detail.map { [$0] } ?? [])).flatMap { series in
            Dictionary(grouping: series.samples(metric), by: \.segment).values.compactMap { samples -> ClosedRange<Int64>? in
            guard let first = samples.first, let last = samples.last else { return nil }
            return first.timestamp...last.timestamp
            }
        }
        // A newer, authoritative empty interval overrides continuity inferred
        // from an older reduced plot. Do not bridge a confirmed hour-long gap.
        let empty = displaySeries.flatMap { series -> [ClosedRange<Int64>] in
            var populated = CloudHistoryRanges()
            for rows in Dictionary(grouping: series.samples(metric), by: \.segment).values {
                if let first = rows.first, let last = rows.last { populated.insert(first.timestamp...last.timestamp) }
            }
            return (series.loadedRanges ?? [series.since...series.until]).flatMap { populated.missing(in: $0) }
        }
        var result: [[CloudGraphSample]] = []
        var previous: Located?
        for point in byTime.values.sorted(by: { $0.sample.timestamp < $1.sample.timestamp }) {
            var joins = false
            if let previous {
                let range = previous.sample.timestamp...point.sample.timestamp
                if previous.source == point.source {
                    joins = previous.sample.segment == point.sample.segment
                } else {
                    joins = range.upperBound - range.lowerBound <= 3600 || continuous.contains {
                        $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound
                    }
                }
                // Never bridge an interval whose raw pages have not been loaded.
                joins = joins && coverage.missing(in: range).isEmpty && !empty.contains {
                    min($0.upperBound, range.upperBound) - max($0.lowerBound, range.lowerBound) >= 3600
                }
            }
            if joins { result[result.count - 1].append(point.sample) }
            else { result.append([point.sample]) }
            previous = point
        }
        return result
    }

    public func hasMetric(_ metric: CloudGraphMetricName) -> Bool {
        !overview.samples(metric).isEmpty || !(detail?.samples(metric).isEmpty ?? true) || contexts.contains { !$0.samples(metric).isEmpty }
    }

    /// Partial values describe loaded readings in this window, not selected drawing vertices.
    public func statisticsPreview(_ metric: CloudGraphMetricName, in range: ClosedRange<Double>) -> CloudHistoryStatisticsDisplay {
        guard range.lowerBound.isFinite, range.upperBound.isFinite else {
            return CloudHistoryStatisticsDisplay(values: nil, phase: .updating)
        }
        let source = detail.flatMap { item in
            item.history.flatMap { history in
                abs(range.lowerBound - Double(history.range.lowerBound)) <= 1
                    && abs(range.upperBound - Double(history.range.upperBound)) <= 1 ? item : nil
            }
        } ?? overview
        let values = source.history?.statistics(metric, in: range)
        let matches = source.history.map { abs(range.lowerBound - Double($0.range.lowerBound)) <= 1
            && abs(range.upperBound - Double($0.range.upperBound)) <= 1 } == true
        var sourceCoverage = CloudHistoryRanges()
        for range in source.loadedRanges ?? [source.since...source.until] { sourceCoverage.insert(range) }
        let sourceComplete = sourceCoverage.missing(in: source.since...source.until).isEmpty
        let phase: CloudHistoryStatisticsPhase
        if historyFailed {
            phase = .failed
        } else if source.history?.statisticsPartial == true {
            phase = .partial
        } else if matches && sourceComplete {
            phase = .ready
        } else {
            phase = values != nil ? .partial : .updating
        }
        return CloudHistoryStatisticsDisplay(values: values, phase: phase)
    }

    public func statistics(_ metric: CloudGraphMetricName, in range: ClosedRange<Double>) -> CloudGraphStatistics? {
        guard isLoaded(range) else { return nil }
        if overview.history != nil {
            if overview.history?.statisticsPartial == true && detail == nil { return nil }
            if detail?.history?.statisticsPartial == true { return nil }
            if let detail, let ranges = detail.loadedRanges {
                var covered = CloudHistoryRanges()
                for range in ranges { covered.insert(range) }
                if !covered.missing(in: detail.since...detail.until).isEmpty { return nil }
            }
            if let detail, let stats = detail.history?.statistics(metric, in: range),
               Double(detail.since) <= range.lowerBound + 1, Double(detail.until) >= range.upperBound - 1 {
                return stats
            }
            return overview.history?.statistics(metric, in: range)
        }
        var minimum: Double?
        var maximum: Double?
        var weightedSum = 0.0
        var count = 0.0
        for series in displaySeries {
            let offset = series.offset(metric)
            for point in series.points {
                let start = max(Double(series.since), Double(point.timestamp))
                let end = min(Double(series.until) + 1, Double(point.timestamp + series.resolutionSeconds))
                guard start <= range.upperBound, end > range.lowerBound,
                      let value = point.metrics[metric.rawValue], value.count > 0 else { continue }
                if let low = value.min { minimum = min(minimum ?? .infinity, low + offset) }
                if let high = value.max { maximum = max(maximum ?? -.infinity, high + offset) }
                if let mean = value.mean {
                    weightedSum += (mean + offset) * Double(value.count)
                    count += Double(value.count)
                }
            }
        }
        guard let minimum, let maximum else { return nil }
        return CloudGraphStatistics(min: minimum, max: maximum,
                                     mean: count > 0 && !metric.isCounter ? weightedSum / count : nil)
    }
}
