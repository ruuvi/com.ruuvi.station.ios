import Foundation

public enum CloudHistoryLocalMerger {
    public typealias Reading = (Int64, [CloudGraphMetricName: Double])
    public struct Page {
        public let readings: [Reading]
        public let next: String?
        public init(readings: [Reading], next: String?) { self.readings = readings; self.next = next }
    }
    public typealias Load = (ClosedRange<Int64>, String?) async throws -> Page
    public struct ValuePage<Value> {
        public let values: [Value]
        public let next: String?
        public init(values: [Value], next: String?) { self.values = values; self.next = next }
    }

    /// Both sources are traversed newest first with one bounded page resident.
    /// Cloud wins equal-second ties; local-only seconds are preserved. This rule
    /// is shared by plots and exports instead of counting both copies.
    public static func merge(cloud: [Reading], range: ClosedRange<Int64>, local: Load,
                             consume: ([Reading]) -> Void) async throws {
        try await mergeValues(cloud: cloud, range: range, timestamp: { $0.0 }, local: { range, cursor in
            let page = try await local(range, cursor)
            return ValuePage(values: page.readings, next: page.next)
        }, consume: consume)
    }

    public static func mergeValues<Value>(cloud: [Value], range: ClosedRange<Int64>, timestamp: (Value) -> Int64,
        local: (ClosedRange<Int64>, String?) async throws -> ValuePage<Value>, consume: ([Value]) throws -> Void) async throws {
        let cloud = cloud.sorted { timestamp($0) > timestamp($1) }
        var cloudIndex = 0
        var localIndex = 0
        var page = try await local(range, nil)
        var cursor: String?
        var previousLocal = range.upperBound
        var last: Int64?
        var buffer: [Value] = []
        while true {
            try Task.checkCancellation()
            guard page.values.count <= 1500, page.next == nil || !page.values.isEmpty else {
                throw CloudGraphError.invalid("Invalid local history page size.")
            }
            if localIndex == page.values.count, let next = page.next {
                guard next != cursor else { throw CloudGraphError.invalid("Local history cursor did not advance.") }
                cursor = next; page = try await local(range, next); localIndex = 0
                continue
            }
            let row: Value
            if localIndex < page.values.count {
                let localRow = page.values[localIndex]
                guard range.contains(timestamp(localRow)), timestamp(localRow) <= previousLocal else {
                    throw CloudGraphError.invalid("Invalid local history order.")
                }
                if cloudIndex < cloud.count, timestamp(cloud[cloudIndex]) >= timestamp(localRow) {
                    row = cloud[cloudIndex]; cloudIndex += 1
                } else {
                    row = localRow; localIndex += 1; previousLocal = timestamp(row)
                }
            } else if cloudIndex < cloud.count {
                row = cloud[cloudIndex]; cloudIndex += 1
            } else { break }
            guard last != timestamp(row) else { continue }
            last = timestamp(row); buffer.append(row)
            if buffer.count == 1500 { try consume(buffer); buffer.removeAll(keepingCapacity: true) }
        }
        if !buffer.isEmpty { try consume(buffer) }
    }
}
