import Foundation

/// Backpressured raw page traversal for exports. Reads cache files lazily and
/// downloads only holes; a slow consumer cannot accumulate pages in memory.
@available(iOS 15.0, macOS 12.0, *)
public enum CloudHistoryPageReader {
    public static func read(query: CloudGraphQuery, scope: String, cache: CloudHistoryPageCache = .shared,
                            now: Date = Date(), refresh: CloudHistoryStream.Refresh? = nil,
                            load: @escaping CloudHistoryStream.Load,
                            consume: (CloudHistoryPage, ClosedRange<Int64>) async throws -> Void) async throws {
        guard query.sensors.count == 1 else { throw CloudGraphError.invalid("Expected one history sensor.") }
        let sensor = query.sensors[0]
        func candidates() async throws -> [(entry: CloudHistoryPageCache.Entry, upper: Int64)] {
            var reusable: [(entry: CloudHistoryPageCache.Entry, upper: Int64)] = []
            for entry in try await cache.candidates(scope: scope, sensor: sensor, now: now) {
                let fresh = if let refresh { await cache.isFresh(entry, since: refresh.started) } else { true }
                let upper = fresh ? entry.upper : min(entry.upper, (refresh?.since ?? Int64.max) - 1)
                if upper >= entry.lower { reusable.append((entry, upper)) }
            }
            return reusable
        }
        var reusable = try await candidates()
        var loader = CloudHistoryPageLoader(load: load)
        let split = Int64(now.timeIntervalSince1970) - 86400
        for mode in [CloudHistoryPageQuery.Mode.dense, .sparse] {
            let lower = mode == .dense ? max(query.since, split + 1) : query.since
            var cursor = mode == .sparse ? min(query.until, split) : query.until
            while cursor >= lower {
                try Task.checkCancellation()
                let matching = reusable.filter { $0.upper >= lower && $0.entry.lower <= cursor }
                if let index = matching.firstIndex(where: { $0.entry.lower <= cursor && cursor <= $0.upper }) {
                    let entry = matching[index].entry
                    guard let cached = try await cache.read(entry, sensor: sensor) else {
                        reusable = try await candidates(); continue
                    }
                    // Never walk an older page across a newer overlapping page.
                    let newerBoundary = matching.prefix(index).filter { $0.upper < cursor }.map { $0.upper + 1 }.max() ?? lower
                    let start = max(lower, entry.lower, newerBoundary)
                    let range = start...cursor
                    let rows = cached.page.measurements.filter { range.contains($0.timestamp) }
                    try await consume(CloudHistoryPage(sensor: sensor, measurements: rows), range)
                    cursor = start - 1
                } else {
                    let start = max(lower, (matching.map(\.upper).max() ?? (lower - 1)) + 1)
                    let request = try CloudHistoryPageQuery(sensor: sensor, since: start, until: cursor, mode: mode)
                    let page = try await loader.next(request)
                    try request.validate(page)
                    let checked = (page.measurements.last?.timestamp ?? start)...cursor
                    try await cache.save(page, query: request, covered: checked, scope: scope)
                    reusable = try await candidates()
                    try await consume(page, checked)
                    cursor = checked.lowerBound - 1
                }
            }
        }
    }
}
