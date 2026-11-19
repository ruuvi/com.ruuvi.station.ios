import Foundation

/// Keeps one overview and one detail response. A saved drawing preview may supply the initial overview.
public struct CloudGraphViewport: Sendable {
    public struct Window: Equatable, Sendable {
        public let since: Int64
        public let until: Int64
        public var range: ClosedRange<Double> { Double(since)...Double(until) }
    }

    public struct Request: Equatable, Sendable {
        public let id: UUID
        public let window: Window
    }

    public private(set) var overview: CloudGraphSeries
    public private(set) var detail: CloudGraphSeries?
    public private(set) var visible: Window
    public var historyFailed = false
    public var historyLoading = false
    public private(set) var pending: Request?
    private var detailWindow: Window?
    public var timeline: Window { Window(since: overview.since, until: overview.until) }
    public var isZoomed: Bool { visible != timeline }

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
        let window = Window(since: Int64(floor(lower)), until: Int64(ceil(upper)))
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
        detailWindow = request.window
        if complete { pending = nil }
        return true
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
        guard let detail else { return [overview] }
        let points = overview.points.filter {
            $0.timestamp + overview.resolutionSeconds <= detail.since || $0.timestamp > detail.until
        }
        var outside = CloudGraphSeries(
            sensor: overview.sensor, name: overview.name, since: overview.since, until: overview.until,
            resolutionSeconds: overview.resolutionSeconds,
            offsetTemperature: overview.offsetTemperature, offsetHumidity: overview.offsetHumidity,
            offsetPressure: overview.offsetPressure, points: points
        )
        if let ranges = overview.loadedRanges {
            var excluded = CloudHistoryRanges()
            excluded.insert(detail.since...detail.until)
            outside.loadedRanges = ranges.flatMap { excluded.missing(in: $0) }
        }
        if let history = overview.history {
            outside.history = CloudHistoryPlot(range: history.range,
                samples: history.samples.mapValues { $0.filter { $0.timestamp < detail.since || $0.timestamp > detail.until } },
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
        let lower = Int64(floor(start)), upper = Int64(ceil(end))
        var covered = CloudHistoryRanges()
        for range in ranges { covered.insert(range) }
        return covered.missing(in: lower...upper).isEmpty
    }

    public func segments(_ metric: CloudGraphMetricName) -> [[CloudGraphSample]] {
        displaySeries.flatMap { series in
            let samples = series.samples(metric)
            let groups = Dictionary(grouping: samples, by: \.segment)
            return groups.keys.sorted().map { groups[$0]! }
        }.sorted { ($0.first?.timestamp ?? 0) < ($1.first?.timestamp ?? 0) }
    }

    public func hasMetric(_ metric: CloudGraphMetricName) -> Bool {
        !overview.samples(metric).isEmpty || !(detail?.samples(metric).isEmpty ?? true)
    }

    /// Partial values describe loaded readings in this window, not selected drawing vertices.
    public func statisticsPreview(_ metric: CloudGraphMetricName, in range: ClosedRange<Double>) -> CloudHistoryStatisticsDisplay {
        guard range.lowerBound.isFinite, range.upperBound.isFinite else {
            return CloudHistoryStatisticsDisplay(values: nil, phase: .updating)
        }
        let source = detail.flatMap { item in
            item.history.flatMap { history in
                floor(range.lowerBound) <= Double(history.range.lowerBound)
                    && ceil(range.upperBound) >= Double(history.range.upperBound) ? item : nil
            }
        } ?? overview
        let values = source.history?.statistics(metric, in: range)
        let matches = source.history.map { floor(range.lowerBound) <= Double($0.range.lowerBound)
            && ceil(range.upperBound) >= Double($0.range.upperBound) } == true
        let phase: CloudHistoryStatisticsPhase = historyFailed ? .failed
            : (source.history?.statisticsPartial == true ? .partial
                : (matches && isLoaded(range) ? .ready : (values != nil ? .partial : .updating)))
        return CloudHistoryStatisticsDisplay(values: values, phase: phase)
    }

    public func statistics(_ metric: CloudGraphMetricName, in range: ClosedRange<Double>) -> CloudGraphStatistics? {
        guard isLoaded(range) else { return nil }
        if overview.history != nil {
            if overview.history?.statisticsPartial == true && detail == nil { return nil }
            if detail?.history?.statisticsPartial == true { return nil }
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
