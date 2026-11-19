import Foundation

/// Inclusive whole-second intervals, including confirmed empty history.
public struct CloudHistoryRanges: Sendable {
    public private(set) var ranges: [ClosedRange<Int64>] = []
    public init() {}
    public mutating func insert(_ range: ClosedRange<Int64>) {
        var merged: [ClosedRange<Int64>] = []
        for item in (ranges + [range]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, item.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, item.upperBound)
            } else { merged.append(item) }
        }
        ranges = merged
    }
    public func missing(in range: ClosedRange<Int64>) -> [ClosedRange<Int64>] {
        var cursor = range.lowerBound
        var gaps: [ClosedRange<Int64>] = []
        for item in ranges where item.upperBound >= cursor && item.lowerBound <= range.upperBound {
            if item.lowerBound > cursor { gaps.append(cursor...min(range.upperBound, item.lowerBound - 1)) }
            cursor = max(cursor, item.upperBound + 1)
            if cursor > range.upperBound { return gaps }
        }
        if cursor <= range.upperBound { gaps.append(cursor...range.upperBound) }
        return gaps
    }
    public func contains(_ timestamp: Int64) -> Bool { ranges.contains { $0.contains(timestamp) } }
}

/// Incremental bounded summaries. Raw pages remain in the cache for finer zooms.
public struct CloudHistorySummary: Sendable {
    private struct Value: Sendable {
        var min: Double; var max: Double; var sum: Double; var count: Int64
        var last: Double; var lastTime: Int64
        mutating func add(_ value: Double, at timestamp: Int64) {
            min = Swift.min(min, value); max = Swift.max(max, value)
            sum += value; count += 1
            if timestamp >= lastTime { last = value; lastTime = timestamp }
        }
        var metric: CloudGraphMetric {
            CloudGraphMetric(mean: sum / Double(count), min: min, max: max, count: count, last: last)
        }
    }
    private let query: CloudGraphQuery
    private let resolution: Int64
    private var buckets: [Int64: [String: Value]] = [:]
    public private(set) var readingCount = 0
    public init(query: CloudGraphQuery) {
        self.query = query
        resolution = max(1, (query.until - query.since + 999) / 1000)
    }
    public mutating func add(timestamp: Int64, values: [CloudGraphMetricName: Double]) {
        guard timestamp >= query.since, timestamp <= query.until else { return }
        readingCount += 1
        let bucket = timestamp / resolution * resolution
        for metric in query.metrics {
            guard let value = values[metric], value.isFinite else { continue }
            if buckets[bucket]?[metric.rawValue] != nil {
                buckets[bucket]![metric.rawValue]!.add(value, at: timestamp)
            } else {
                buckets[bucket, default: [:]][metric.rawValue] = Value(
                    min: value, max: value, sum: value, count: 1, last: value, lastTime: timestamp)
            }
        }
    }
    public var series: CloudGraphSeries {
        CloudGraphSeries(sensor: query.sensors[0], name: "", since: query.since, until: query.until,
            resolutionSeconds: resolution, offsetTemperature: 0, offsetHumidity: 0, offsetPressure: 0,
            points: buckets.keys.sorted().map { timestamp in
                CloudGraphPoint(timestamp: timestamp, metrics: buckets[timestamp]!.mapValues(\.metric))
            })
    }
}
