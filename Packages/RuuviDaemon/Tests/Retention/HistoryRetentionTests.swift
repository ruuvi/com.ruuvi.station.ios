import Foundation
import RuuviOntology
import RuuviCloud
#if canImport(RuuviLocalUserDefaults)
@testable import RuuviLocalUserDefaults
#else
@testable import RuuviLocal
#endif
#if !SWIFT_PACKAGE
@testable import RuuviDaemon
#endif
import XCTest

@available(iOS 15.0, macOS 12.0, *)
final class HistoryRetentionTests: XCTestCase {
    func testLocalFreeOwnerPlanAndUnknownRetention() {
        XCTAssertEqual(SensorHistoryRetention.days(isCloud: false, maxHistoryDays: 1096), 10)
        XCTAssertEqual(SensorHistoryRetention.days(isCloud: true, maxHistoryDays: 0), 10)
        XCTAssertNil(SensorHistoryRetention.days(isCloud: true, maxHistoryDays: nil))
        XCTAssertNil(SensorHistoryRetention.days(isCloud: true, maxHistoryDays: -1))
        for days in [92, 731, 1096] {
            XCTAssertEqual(SensorHistoryRetention.days(isCloud: true, maxHistoryDays: days), days)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SensorHistoryRetention.cutoff(isCloud: false, maxHistoryDays: nil, now: now), now.addingTimeInterval(-10 * 86400))
    }

    func testTenDayDefaultPreservesExplicitAllAndDuration() {
        let defaults = UserDefaults.standard
        let keys = ["SettingsUserDefaults.chartShowAll", "SettingsUserDegaults.chartDurationHours"]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach(defaults.removeObject(forKey:))
        let settings = RuuviLocalSettingsUserDefaults()
        XCTAssertFalse(settings.chartShowAll)
        XCTAssertEqual(settings.chartDurationHours, 240)
        settings.chartShowAll = true
        settings.chartDurationHours = 72
        let reopened = RuuviLocalSettingsUserDefaults()
        XCTAssertTrue(reopened.chartShowAll)
        XCTAssertEqual(reopened.chartDurationHours, 72)
    }

    func testCachePruningTrimsRowsPreparedValuesAndCoverageAcrossSessions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CloudHistoryPageCache(directory: directory)
        let sensor = "AA:BB:CC:DD:EE:FF"
        let other = "11:22:33:DD:EE:FF"
        let rows = stride(from: Int64(1000), through: 600, by: -100).map { CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: nil) }
        for scope in ["a", "b"] {
            let query = try CloudHistoryPageQuery(sensor: sensor, since: 0, until: 1000, mode: .sparse)
            try await cache.save(.init(sensor: sensor, measurements: rows), query: query, covered: 0...1000,
                                 scope: scope, decoderKey: "v1", values: rows.map { ["temperature": Double($0.timestamp)] })
        }
        try await cache.save(.init(sensor: other, measurements: rows), query: .init(sensor: other, since: 0, until: 1000, mode: .sparse),
                             covered: 0...1000, scope: "a")
        try await cache.prune(sensor: sensor, before: 900)
        let reopened = CloudHistoryPageCache(directory: directory)
        for scope in ["a", "b"] {
            let entries = try await reopened.candidates(scope: scope, sensor: sensor)
            let entry = try XCTUnwrap(entries.first)
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entry.range, 900...1000)
            let page = try await reopened.read(entry, sensor: sensor)
            XCTAssertEqual(page?.page.measurements.map(\.timestamp), [1000, 900])
            XCTAssertEqual(page?.values?.compactMap { $0["temperature"] }, [1000, 900])
        }
        try await reopened.prune(sensor: sensor, before: 1001)
        let pruned = try await reopened.candidates(scope: "a", sensor: sensor)
        let untouched = try await reopened.candidates(scope: "a", sensor: other)
        XCTAssertTrue(pruned.isEmpty)
        XCTAssertEqual(untouched.first?.lower, 0)
    }
}

extension HistoryRetentionTests {
    func testLowercaseSensorPrunesTheCanonicalRawArchiveAndBothPreviewCaches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let sensor = "AA:BB:CC:DD:EE:FF"
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        let page = CloudHistoryPage(sensor: sensor, measurements: [200, 100].map {
            .init(timestamp: Int64($0), data: "00", rssi: nil)
        })
        try await cache.save(page, query: .init(sensor: sensor, since: 100, until: 200, mode: .sparse),
                             covered: 100...200, scope: "fixture", decoderKey: "v1",
                             values: [["temperature": 20], ["temperature": 10]])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 10]), (200, [.temperature: 20])])
        var series = sampler.series; series.loadedRanges = [100...200]
        cache.previews.save(scope: "fixture", key: "preview", series: series)
        try await cache.prune(sensor: sensor.lowercased(), before: 150)
        let entries = try await cache.candidates(scope: "fixture", sensor: sensor.lowercased())
        let entry = try XCTUnwrap(entries.first)
        let trimmed = try await cache.read(entry, sensor: sensor.lowercased())
        XCTAssertEqual(entry.range, 150...200)
        XCTAssertEqual(trimmed?.page.measurements.map(\.timestamp), [200])
        XCTAssertEqual(trimmed?.values, [["temperature": 20]])
        let warmPreview = cache.previews.peek(scope: "fixture", key: "preview", query: query)
        XCTAssertEqual(warmPreview?.samples(.temperature).map(\.timestamp), [200])
        let reopened = CloudHistoryPageCache(directory: root)
        let diskPreview = reopened.previews.read(scope: "fixture", key: "preview", query: query)
        XCTAssertEqual(diskPreview?.samples(.temperature).map(\.timestamp), [200])
        try await reopened.prune(sensor: sensor.lowercased(), before: 201)
        let empty = try await reopened.candidates(scope: "fixture", sensor: sensor)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(reopened.previews.peek(scope: "fixture", key: "preview", query: query))
    }
}

#if !SWIFT_PACKAGE
final class PruningOperationCancellationTests: XCTestCase {
    func testArchiveFailureDoesNotBlockRecordsButCancellationDoes() async throws {
        var records = 0
        try await RuuviTagDataPruningOperation.pruneStores(archive: { throw CocoaError(.fileReadCorruptFile) }, records: { records += 1 })
        XCTAssertEqual(records, 1)
        do {
            try await RuuviTagDataPruningOperation.pruneStores(archive: { throw CancellationError() }, records: { records += 1 })
            XCTFail("Cancellation must propagate")
        } catch is CancellationError { }
        XCTAssertEqual(records, 1)
    }

    func testCancelBeforeStartDoesNotRunWork() {
        let operation = RuuviTagDataPruningOperation { _ in XCTFail("Cancelled work ran") }
        operation.cancel()
        operation.start()
        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(operation.isFinished)
    }

    func testCancelWaitsForActiveWorkAndCancelsTask() async {
        let started = expectation(description: "active batch")
        let finished = expectation(description: "operation finished")
        let gate = DispatchSemaphore(value: 0)
        let operation = RuuviTagDataPruningOperation { cancelled in
            started.fulfill()
            gate.wait()
            XCTAssertTrue(cancelled())
            XCTAssertTrue(Task.isCancelled)
        }
        operation.completionBlock = { finished.fulfill() }
        let queue = OperationQueue()
        queue.addOperation(operation)
        await fulfillment(of: [started], timeout: 3)
        operation.cancel()
        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(operation.isExecuting)
        XCTAssertFalse(operation.isFinished, "Cancellation cannot finish an active database batch")
        gate.signal()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(operation.isFinished)
    }

    func testBackgroundCompletionWaitsForActiveAndQueuedOperations() {
        var results: [Bool] = []
        let completion = PruningCompletion(count: 3) { results.append($0) }
        completion.finished(cancelled: true)
        completion.finished(cancelled: true)
        XCTAssertTrue(results.isEmpty, "Cancelling queued operations must not finish the background task")
        completion.finished(cancelled: true)
        XCTAssertEqual(results, [false])
    }
}

#endif
