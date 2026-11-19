import Foundation

/// Serial GETs with bounded, cancellable recovery. Once the server slows us down,
/// retain spacing between pages instead of immediately starting another burst.
@available(iOS 15.0, macOS 12.0, *)
struct CloudHistoryPageLoader {
    var load: CloudHistoryStream.Load
    var sleep: (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    var jitter: () -> Double = { Double.random(in: 1...1.25) }
    private(set) var spacing: TimeInterval = 0
    private var successes = 0

    init(load: @escaping CloudHistoryStream.Load,
         sleep: @escaping (TimeInterval) async throws -> Void = { seconds in
             try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
         }, jitter: @escaping () -> Double = { Double.random(in: 1...1.25) }) {
        self.load = load; self.sleep = sleep; self.jitter = jitter
    }

    mutating func next(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        try Task.checkCancellation()
        if spacing > 0 { try await sleep(spacing) }
        for attempt in 0..<6 {
            try Task.checkCancellation()
            do {
                let page = try await load(query)
                try Task.checkCancellation()
                try query.validate(page)
                successes += 1
                if successes >= 3 { spacing *= 0.75; successes = 0 }
                return page
            } catch {
                try Task.checkCancellation()
                guard attempt < 5, let delay = Self.retryDelay(error, attempt: attempt,
                    spacing: spacing, jitter: jitter()) else { throw error }
                successes = 0
                // Retain pacing only for an explicit throttle, not an ordinary
                // transient server/network error that has already recovered.
                if case let CloudGraphError.http(status, _) = error, status == 429 {
                    spacing = max(spacing, min(30, delay))
                }
                try await sleep(delay)
            }
        }
        preconditionFailure("Every bounded attempt returns or throws")
    }

    static func retryDelay(_ error: Error, attempt: Int, spacing: TimeInterval = 0,
                           jitter: Double = 1) -> TimeInterval? {
        var retryAfter: TimeInterval = 0
        if let error = error as? CloudGraphError {
            guard case let .http(status, suppliedDelay) = error,
                  [408, 429, 500, 502, 503, 504].contains(status) else { return nil }
            if let suppliedDelay, suppliedDelay.isFinite, suppliedDelay > 0 { retryAfter = suppliedDelay }
            // Long Retry-After values go back to the UI scheduler, never retry early.
            guard retryAfter <= 120 else { return nil }
        } else if let error = error as? URLError {
            guard [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                   .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                   .resourceUnavailable].contains(error.code) else { return nil }
        } else { return nil }
        let backoff = min(30, max(spacing, 2 * pow(2, Double(attempt))))
        return max(retryAfter, backoff * min(1.25, max(1, jitter)))
    }
}

/// Fetches only one page ahead. The task group cancels/joins the actual request on exit.
@available(iOS 15.0, macOS 12.0, *)
actor CloudHistoryPagePipeline {
    private var loader: CloudHistoryPageLoader
    init(load: @escaping CloudHistoryStream.Load) { loader = CloudHistoryPageLoader(load: load) }
    private func next(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        var current = loader
        let page = try await current.next(query)
        loader = current
        return page
    }
    nonisolated func pages(_ initial: CloudHistoryPageQuery,
                           consume: (CloudHistoryPage, CloudHistoryPageQuery, ClosedRange<Int64>) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: CloudHistoryPage.self) { group in
            var query = initial
            group.addTask { try await self.next(initial) }
            while let page = try await group.next() {
                try Task.checkCancellation()
                let lower = page.measurements.last?.timestamp ?? query.since
                let covered = lower...query.until
                let following = lower > query.since
                    ? try CloudHistoryPageQuery(sensor: query.sensor, since: query.since, until: lower - 1, mode: query.mode) : nil
                if let following { group.addTask { try await self.next(following) } }
                try await consume(page, query, covered)
                try Task.checkCancellation()
                if let following { query = following }
            }
        }
    }
}
