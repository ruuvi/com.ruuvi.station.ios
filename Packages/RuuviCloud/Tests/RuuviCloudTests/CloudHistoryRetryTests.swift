@testable import RuuviCloud
import Foundation
import XCTest

@available(iOS 15.0, macOS 12.0, *)
final class CloudHistoryRetryTests: XCTestCase {
    private func query() throws -> CloudHistoryPageQuery {
        try CloudHistoryPageQuery(sensor: "AA:BB:CC:DD:EE:FF", since: 100, until: 200, mode: .sparse)
    }

    func testTransientFailuresRetrySamePageWithoutSlowingSuccessfulPages() async throws {
        let query = try query()
        var calls = 0
        var waits: [TimeInterval] = []
        var loader = CloudHistoryPageLoader(load: { request in
            calls += 1
            XCTAssertEqual(request.until, query.until)
            if calls == 1 { throw CloudGraphError.http(status: 500, retryAfter: nil) }
            if calls == 2 { throw URLError(.networkConnectionLost) }
            return CloudHistoryPage(sensor: request.sensor, measurements: [])
        }, sleep: { waits.append($0) }, jitter: { 1 })
        _ = try await loader.next(query)
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(waits, [2, 4])
        XCTAssertEqual(loader.spacing, 0)
        _ = try await loader.next(query)
        _ = try await loader.next(query)
        XCTAssertEqual(waits, [2, 4])
        XCTAssertEqual(loader.spacing, 0)
    }

    func testThrottleStillPacesFollowingRequests() async throws {
        var calls = 0
        var waits: [Double] = []
        var loader = CloudHistoryPageLoader(load: { request in
            calls += 1
            if calls == 1 { throw CloudGraphError.http(status: 429, retryAfter: 5) }
            return CloudHistoryPage(sensor: request.sensor, measurements: [])
        }, sleep: { waits.append($0) }, jitter: { 1 })
        _ = try await loader.next(query()); _ = try await loader.next(query())
        XCTAssertEqual(waits, [5, 5])
    }

    func testPipelineOverlapsOneRequestWithProcessingAndCancelsPrefetch() async throws {
        let source = PipelineProbe()
        let query = try CloudHistoryPageQuery(sensor: "AA:BB:CC:DD:EE:FF", since: 1, until: 5, mode: .sparse)
        let pipeline = CloudHistoryPagePipeline(load: { try await source.load($0) })
        let began = ProcessInfo.processInfo.systemUptime
        try await pipeline.pages(query) { _, _, _ in
            try await Task.sleep(nanoseconds: 100_000_000)
            await source.consumed()
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        let counts = await source.counts
        XCTAssertEqual(counts.calls, 5)
        XCTAssertEqual(counts.maximumActive, 1)
        XCTAssertLessThanOrEqual(counts.maximumAhead, 2)
        print("Synthetic Swift pipeline: 5 pages, serial work budget=1s; pipelined elapsed=\(elapsed)s")
        // Check overlap through counters rather than a flaky wall-clock threshold.
        XCTAssertEqual(counts.maximumAhead, 2)

        let started = expectation(description: "prefetch started")
        let cancelled = expectation(description: "prefetch cancelled")
        let blocking = CloudHistoryPagePipeline(load: { request in
            if request.until == 4 {
                started.fulfill()
                do { try await Task.sleep(nanoseconds: 30_000_000_000) }
                catch { cancelled.fulfill(); throw error }
            }
            return CloudHistoryPage(sensor: request.sensor, measurements: [.init(timestamp: request.until, data: "00", rssi: nil)])
        })
        let work = Task { try await blocking.pages(query) { _, _, _ in try await Task.sleep(nanoseconds: 30_000_000_000) } }
        await fulfillment(of: [started], timeout: 3)
        work.cancel()
        do { try await work.value; XCTFail("Cancellation ignored") } catch { }
        await fulfillment(of: [cancelled], timeout: 3)
    }

    func testPermanentFailuresNeverRetry() async throws {
        let errors: [Error] = [CloudGraphError.unauthorized, CloudGraphError.invalid("Malformed page"),
            CloudGraphError.http(status: 400, retryAfter: nil), CloudGraphError.http(status: 401, retryAfter: nil),
            CloudGraphError.http(status: 403, retryAfter: nil), CloudGraphError.http(status: 413, retryAfter: nil),
            URLError(.cancelled), URLError(.serverCertificateUntrusted)]
        for error in errors {
            var calls = 0
            var loader = CloudHistoryPageLoader(load: { _ in calls += 1; throw error },
                sleep: { _ in XCTFail("Permanent failure retried") })
            do { _ = try await loader.next(query()); XCTFail("Expected failure") } catch { }
            XCTAssertEqual(calls, 1)
        }
    }

    func testPersistentFailureHasFiniteRetryBudgetAndHonorsServerDelay() async throws {
        var calls = 0
        var waits: [TimeInterval] = []
        var loader = CloudHistoryPageLoader(load: { _ in
            calls += 1
            throw CloudGraphError.http(status: 503, retryAfter: 10)
        }, sleep: { waits.append($0) }, jitter: { 1 })
        do { _ = try await loader.next(query()); XCTFail("Expected failure") } catch { }
        XCTAssertEqual(calls, 6)
        XCTAssertEqual(waits, [10, 10, 10, 16, 30])
        XCTAssertNil(CloudHistoryPageLoader.retryDelay(CloudGraphError.http(status: 429, retryAfter: 300), attempt: 0))
    }

    func testCancellingBackoffDoesNotIssueAnotherRequest() async throws {
        let waiting = expectation(description: "backoff started")
        let request = try query()
        var calls = 0
        let task = Task {
            var loader = CloudHistoryPageLoader(load: { _ in
                calls += 1
                throw CloudGraphError.http(status: 500, retryAfter: nil)
            }, sleep: { _ in
                waiting.fulfill()
                try await Task.sleep(nanoseconds: 30_000_000_000)
            })
            return try await loader.next(request)
        }
        await fulfillment(of: [waiting], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled backoff succeeded") } catch is CancellationError { }
        XCTAssertEqual(calls, 1)
    }

    func testStreamRetainsEarlierPagesAndRetriesOnlyTheFailedCursor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 100, until: 200, metrics: [.temperature])
        let calls = RetryTestCalls()
        var final: CloudHistoryProgress?
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "retry-test", options: .init(cache: cache),
            load: { request in
                let count = await calls.record(request.until)
                if request.until == 150 && count == 1 { throw CloudGraphError.http(status: 500, retryAfter: nil) }
                return CloudHistoryPage(sensor: request.sensor, measurements: Array(stride(from: request.until,
                    through: request.since, by: -1).prefix(50).map { .init(timestamp: $0, data: "00", rssi: nil) }))
            }, decode: { _, _ in [.temperature: 20] }) { final = update }
        XCTAssertTrue(final?.complete == true)
        XCTAssertEqual(final?.readings, 101)
        XCTAssertEqual(final?.networkPages, 3)
        let cursors = await calls.cursors
        XCTAssertEqual(cursors, [200, 150, 150, 100])
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "retry-test", options: .init(cache: cache),
            load: { _ in
                XCTFail("Completed cache redownloaded after retry"); throw CancellationError()
            }, decode: { _, _ in [.temperature: 20] }) { final = update }
        XCTAssertEqual(final?.readings, 101)
        XCTAssertEqual(final?.networkPages, 0)
    }
}

private actor RetryTestCalls {
    var cursors: [Int64] = []
    func record(_ until: Int64) -> Int {
        cursors.append(until)
        return cursors.filter { $0 == until }.count
    }
}

private actor PipelineProbe {
    var calls = 0, finished = 0, active = 0, maximumActive = 0, maximumAhead = 0
    var counts: (calls: Int, maximumActive: Int, maximumAhead: Int) { (calls, maximumActive, maximumAhead) }
    func consumed() { finished += 1 }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        calls += 1; active += 1
        maximumActive = max(maximumActive, active); maximumAhead = max(maximumAhead, calls - finished)
        try await Task.sleep(nanoseconds: 100_000_000)
        active -= 1
        return CloudHistoryPage(sensor: query.sensor, measurements: [.init(timestamp: query.until, data: "00", rssi: nil)])
    }
}
