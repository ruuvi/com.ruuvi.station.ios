@testable import RuuviCloud
import Foundation
import XCTest

@available(iOS 15.0, macOS 12.0, *)
final class CloudHistoryPaginationTests: XCTestCase {
    private let sensor = "AA:BB:CC:DD:EE:FF"
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func values(_ row: CloudHistoryPage.Reading, _ sensor: String) -> [CloudGraphMetricName: Double] {
        [.temperature: Double(row.timestamp % 100), .movementCounter: Double(row.timestamp % 256)]
    }

    func testThreeYearsProgressesThroughShortPagesAndSecondRunUsesCacheWithoutDuplicates() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let end = Int64(Date().timeIntervalSince1970) - 2 * 86400
        let start = end - 1096 * 86400
        let query = try CloudGraphQuery(sensors: [sensor], since: start, until: end,
                                        metrics: [.temperature, .movementCounter])
        let calls = HistoryTestCalls()
        let count = 1096 * 96 + 1
        var final: CloudHistoryProgress?
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "synthetic", options: .init(cache: cache, decoderKey: "temperature-and-counter-v1"),
            load: { request in
                await calls.record(request)
                XCTAssertEqual(request.mode, .sparse)
                // Deliberately short pages must not terminate pagination.
                let last = start + (request.until - start) / 900 * 900
                let rows = stride(from: last, through: request.since, by: -900).prefix(1400).map {
                    CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: nil)
                }
                return CloudHistoryPage(sensor: request.sensor, measurements: Array(rows))
            }, decode: values) {
            XCTAssertLessThanOrEqual(update.series.samples(.temperature).count, 400)
            final = update
        }
        let completed = try XCTUnwrap(final)
        XCTAssertTrue(completed.complete)
        XCTAssertEqual(completed.readings, count)
        XCTAssertEqual(completed.completedFraction, 1)
        XCTAssertEqual(completed.series.history?.counts[.temperature], count)
        let requested = await calls.requests
        XCTAssertGreaterThan(requested.count, 70)
        XCTAssertTrue(zip(requested, requested.dropFirst()).allSatisfy { $0.until > $1.until })
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "synthetic", options: .init(cache: cache, decoderKey: "temperature-and-counter-v1"),
            load: { _ in
                XCTFail("Complete historical cache must not redownload"); throw CancellationError()
            },
            decode: { _, _ in
                XCTFail("Prepared cached values must not re-decode BLE"); return [:]
            }) {
            final = update
        }
        XCTAssertEqual(final?.readings, count)
        XCTAssertEqual(final?.networkPages, 0)
        XCTAssertEqual(final?.series.samples(.temperature).map(\.timestamp), completed.series.samples(.temperature).map(\.timestamp))
    }

    func testOverlappingCachedZoomAndOverviewDoNotCountReadingsTwice() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let end = Int64(Date().timeIntervalSince1970) - 86400 * 2
        for offset in [50, 100, 25] {
            let query = try CloudGraphQuery(sensors: [sensor], since: end - Int64(offset), until: end, metrics: [.temperature])
            var final: CloudHistoryProgress?
            for try await update in CloudHistoryStream.snapshots(
                query: query, scope: "synthetic", options: .init(cache: cache),
                load: { request in
                    let rows = stride(from: request.until, through: request.since, by: -1).prefix(17).map {
                        CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: -80)
                    }
                    return CloudHistoryPage(sensor: request.sensor, measurements: Array(rows))
                }, decode: values) { final = update }
            XCTAssertEqual(final?.readings, offset + 1)
            XCTAssertEqual(final?.completedFraction, 1)
        }
    }

    func testRecentAndHistoricalRequestsUseSeparateModes() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let now = Date(); let end = Int64(now.timeIntervalSince1970)
        let query = try CloudGraphQuery(sensors: [sensor], since: end - 2 * 86400, until: end)
        let calls = HistoryTestCalls()
        for try await _ in CloudHistoryStream.snapshots(
            query: query, scope: "synthetic", options: .init(cache: cache, now: now),
            load: { request in
                await calls.record(request); return CloudHistoryPage(sensor: request.sensor, measurements: [])
            }, decode: values) {}
        let requests = await calls.requests
        XCTAssertEqual(requests.map(\.mode), [.dense, .sparse])
        XCTAssertEqual(requests[0].since, requests[1].until + 1)
        XCTAssertEqual(requests[0].until, end)
        XCTAssertEqual(requests[1].since, query.since)
    }

    func testPageValidationRejectsDuplicatesWrongBoundsAndForeignSensors() throws {
        let query = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .sparse)
        for times: [Int64] in [[200, 200], [100, 101], [201], [99]] {
            XCTAssertThrowsError(try query.validate(.init(sensor: sensor, measurements: times.map {
                .init(timestamp: $0, data: "00", rssi: -70)
            })))
        }
        XCTAssertThrowsError(try query.validate(.init(sensor: "11:22:33:44:55:66", measurements: [])))
        XCTAssertThrowsError(try query.validate(.init(sensor: sensor, measurements: [.init(timestamp: 150, data: "ZZ", rssi: nil)])))
        XCTAssertNoThrow(try query.validate(.init(sensor: sensor, measurements: [.init(timestamp: 150, data: "00", rssi: nil)])))
    }

    func testCoveragePreservesHolesAndMergesTouchingIntervals() {
        var coverage = CloudHistoryRanges()
        coverage.insert(20...30); coverage.insert(40...50); coverage.insert(29...39)
        XCTAssertEqual(coverage.ranges, [20...50])
        XCTAssertEqual(coverage.missing(in: 10...60), [10...19, 51...60])
        XCTAssertEqual(coverage.missing(in: 25...45), [])
    }

    func testCacheIsolatesSessionsAndEvictsWithinByteBudget() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root, maximumBytes: 230)
        for timestamp: Int64 in [100, 200, 300] {
            let request = try CloudHistoryPageQuery(sensor: sensor, since: timestamp, until: timestamp, mode: .sparse)
            try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: timestamp, data: "00", rssi: nil)]),
                                 query: request, covered: timestamp...timestamp, scope: "first")
        }
        let first = try await cache.candidates(scope: "first", sensor: sensor)
        let second = try await cache.candidates(scope: "second", sensor: sensor)
        XCTAssertLessThan(first.count, 3)
        XCTAssertTrue(second.isEmpty)
        let pageBytes = first.reduce(0) { $0 + $1.bytes }
        XCTAssertLessThanOrEqual(pageBytes, 230)
    }
}

private actor HistoryTestCalls {
    var requests: [CloudHistoryPageQuery] = []
    func record(_ request: CloudHistoryPageQuery) { requests.append(request) }
}

extension CloudHistoryPaginationTests {
    private func findPage(_ entry: CloudHistoryPageCache.Entry, root: URL) throws -> URL {
        let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }
        return try XCTUnwrap(urls.first { $0.lastPathComponent == entry.id.uuidString + ".json" })
    }

    func testCacheOnlyLoadingHasNoDownloadStateAndMissingPageRepairsOnlyItsInterval() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 6100, metrics: [.temperature])
        let calls = HistoryTestCalls()
        let source: CloudHistoryStream.Load = { request in
            await calls.record(request)
            return CloudHistoryPage(sensor: request.sensor, measurements: stride(from: request.until, through: request.since, by: -1).prefix(1500).map {
                .init(timestamp: $0, data: "00", rssi: nil)
            })
        }
        let cache = CloudHistoryPageCache(directory: root)
        for try await _ in CloudHistoryStream.snapshots(
            query: query, scope: "fixture", options: .init(cache: cache, refresh: .init()), load: source, decode: values
        ) {}
        let initialCalls = await calls.requests.count
        var final: CloudHistoryProgress?
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "fixture", options: .init(cache: .init(directory: root), refresh: .init()),
            load: source, decode: values) {
            XCTAssertFalse(update.downloading); final = update
        }
        let warmCalls = await calls.requests.count
        XCTAssertEqual(initialCalls, warmCalls); XCTAssertEqual(final?.readings, 6001)
        let candidates = try await cache.candidates(scope: "fixture", sensor: sensor)
        let missing = try XCTUnwrap(candidates.first { $0.lower > query.since && $0.upper < query.until })
        try FileManager.default.removeItem(at: findPage(missing, root: root))
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "fixture", options: .init(cache: .init(directory: root), refresh: .init()),
            load: source, decode: values) { final = update }
        let repaired = await calls.requests.dropFirst(initialCalls)
        XCTAssertFalse(repaired.isEmpty)
        XCTAssertTrue(repaired.allSatisfy { $0.since >= missing.lower && $0.until <= missing.upper })
        XCTAssertEqual(final?.readings, 6001)
    }

    func testIncrementalPagesCompactAndNewOverlapReplacesOnlyItsOwnInterval() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        for index: Int64 in 0..<100 {
            let request = try CloudHistoryPageQuery(sensor: sensor, since: index * 60, until: index * 60 + 59, mode: .dense)
            try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: request.until, data: "00", rssi: nil)]),
                query: request, covered: request.since...request.until, scope: "fixture", now: Date(timeIntervalSince1970: 1000))
        }
        let candidates = try await CloudHistoryPageCache(directory: root).candidates(scope: "fixture", sensor: sensor)
        XCTAssertEqual(candidates.count, 1)
        let first = try XCTUnwrap(candidates.first)
        XCTAssertEqual(first.range, 0...5999)
        let original = try await cache.read(first, sensor: sensor)
        XCTAssertEqual(original?.page.measurements.count, 100)
        let request = try CloudHistoryPageQuery(sensor: sensor, since: 60, until: 119, mode: .dense)
        try await cache.save(.init(sensor: sensor, measurements: []), query: request, covered: 60...119, scope: "fixture", now: Date(timeIntervalSince1970: 1000))
        let merged = try await cache.candidates(scope: "fixture", sensor: sensor)
        XCTAssertEqual(merged.count, 1)
        let page = try await cache.read(merged[0], sensor: sensor)
        XCTAssertEqual(page?.page.measurements.count, 99)
        XCTAssertFalse(page!.page.measurements.contains { (60...119).contains($0.timestamp) })
    }

    func testLegacyMigrationPreservesValuesCoverageAndOriginalFiles() async throws {
        let seed = directory(), legacy = directory(), destination = directory()
        defer { for root in [seed, legacy, destination] { try? FileManager.default.removeItem(at: root) } }
        let cache = CloudHistoryPageCache(directory: seed)
        let request = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .sparse)
        try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: 200, data: "00", rssi: nil)]),
            query: request, covered: 100...200, scope: "fixture", decoderKey: "v", values: [["temperature": 20]])
        let entries = try await cache.candidates(scope: "fixture", sensor: sensor)
        let entry = try XCTUnwrap(entries.first)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let original = legacy.appendingPathComponent(entry.id.uuidString + ".json")
        try FileManager.default.copyItem(at: findPage(entry, root: seed), to: original)
        try JSONEncoder().encode(entries).write(to: legacy.appendingPathComponent("index.json"))
        for _ in 0..<2 {
            let imported = CloudHistoryPageCache(directory: destination, legacyDirectory: legacy)
            let candidates = try await imported.candidates(scope: "fixture", sensor: sensor)
            XCTAssertEqual(candidates.count, 1); XCTAssertEqual(candidates[0].range, entry.range)
            let saved = try await imported.read(candidates[0], sensor: sensor)
            XCTAssertEqual(saved?.values, [["temperature": 20]])
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testDamagedIndexDoesNotErasePageFiles() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let request = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .sparse)
        try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: 200, data: "00", rssi: nil)]), query: request, covered: 100...200, scope: "fixture")
        let entries = try await cache.candidates(scope: "fixture", sensor: sensor)
        let path = try findPage(entries[0], root: root)
        try Data("broken".utf8).write(to: path.deletingLastPathComponent().appendingPathComponent("index.json"))
        do { _ = try await CloudHistoryPageCache(directory: root).candidates(scope: "fixture", sensor: sensor); XCTFail("Damaged index must report failure") }
        catch { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
    }
}

extension CloudHistoryPaginationTests {
    func testManySensorsRetainSeparateArchivesAfterTheirIndexesLeaveMemory() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root, maximumBytes: 230)
        let sensors = (1...12).map { String(format: "AA:BB:CC:DD:EE:%02X", $0) }
        for sensor in sensors {
            let request = try CloudHistoryPageQuery(sensor: sensor, since: 1, until: 1, mode: .dense)
            try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: 1, data: "00", rssi: nil)]),
                                 query: request, covered: 1...1, scope: "fixture")
        }
        for sensor in sensors {
            let entries = try await cache.candidates(scope: "fixture", sensor: sensor)
            XCTAssertEqual(entries.count, 1)
            let entry = try XCTUnwrap(entries.first)
            let page = try await cache.read(entry, sensor: sensor)
            XCTAssertEqual(page?.page.measurements.map(\.timestamp), [1])
        }
    }
}

extension CloudHistoryPaginationTests {
    func testCompactionCannotHideNewReadingsBehindAnotherOlderOverlappingPage() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        func save(_ range: ClosedRange<Int64>, times: [Int64], date: TimeInterval, payload: String) async throws {
            let request = try CloudHistoryPageQuery(sensor: sensor, since: range.lowerBound, until: range.upperBound, mode: .sparse)
            let rows = times.sorted(by: >).map { CloudHistoryPage.Reading(timestamp: $0, data: payload, rssi: nil) }
            try await cache.save(.init(sensor: sensor, measurements: rows), query: request, covered: range, scope: "fixture", now: Date(timeIntervalSince1970: date))
        }
        try await save(0...2999, times: Array(stride(from: 0, through: 2998, by: 2)), date: 1, payload: "00")
        try await save(1000...3999, times: Array(stride(from: 1001, through: 3999, by: 2)), date: 2, payload: "00")
        try await save(1400...1499, times: Array(stride(from: 1400, through: 1498, by: 2)), date: 3, payload: "64")
        var final: CloudHistoryProgress?
        let query = try CloudGraphQuery(sensors: [sensor], since: 0, until: 3999, metrics: [.temperature])
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "fixture", options: .init(cache: cache, refresh: .init()),
            load: { _ in
                XCTFail("Stored coverage must be reused"); throw CancellationError()
            }, decode: { row, _ in [.temperature: Double(Int(row.data, radix: 16)!)] }) { final = update }
        XCTAssertEqual(final?.readings, 2000)
        XCTAssertEqual(final?.series.statistics(.temperature, in: 0...3999)?.max, 100)
    }
}


extension CloudHistoryPaginationTests {
    func testDrawingPreviewsAreBoundedIsolatedClippedAndInvalidatedWithRawHistory() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let archive = CloudHistoryPageCache(directory: root)
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 10]), (200, [.temperature: 20])])
        var series = sampler.series; series.loadedRanges = [100...200]
        let store = archive.previews
        store.save(scope: "account-prod", key: "v1:10days", series: series)
        XCTAssertNotNil(store.peek(scope: "account-prod", key: "v1:10days", query: query))
        XCTAssertNil(store.peek(scope: "account-test", key: "v1:10days", query: query))
        XCTAssertNil(store.peek(scope: "account-prod", key: "v2:10days", query: query))
        XCTAssertNil(store.peek(scope: "account-prod", key: "v1:3years", query: query))
        let other = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:01"], since: 100, until: 200, metrics: [.temperature])
        XCTAssertNil(store.peek(scope: "account-prod", key: "v1:10days", query: other))
        let rolling = try CloudGraphQuery(sensors: [sensor], since: 150, until: 250, metrics: [.temperature])
        let clipped = try XCTUnwrap(store.peek(scope: "account-prod", key: "v1:10days", query: rolling))
        XCTAssertEqual(clipped.samples(.temperature).map(\.timestamp), [200])
        XCTAssertEqual(clipped.loadedRanges, [150...200]); XCTAssertTrue(clipped.history?.statisticsPartial == true)
        let fresh = CloudHistoryPageCache(directory: root)
        XCTAssertNotNil(fresh.previews.read(scope: "account-prod", key: "v1:10days", query: query))
        try await archive.prune(sensor: sensor, before: 150)
        let pruned = try XCTUnwrap(CloudHistoryPageCache(directory: root).previews.read(scope: "account-prod", key: "v1:10days", query: rolling))
        XCTAssertEqual(pruned.samples(.temperature).map(\.timestamp), [200])
        XCTAssertTrue(pruned.history?.totals.isEmpty == true)
        try await archive.prune(sensor: sensor, before: 201)
        XCTAssertNil(store.peek(scope: "account-prod", key: "v1:10days", query: query))
        store.save(scope: "account-prod", key: "v1", series: series)
        try await archive.remove(scope: "account-prod", sensor: sensor)
        XCTAssertNil(CloudHistoryPageCache(directory: root).previews.read(scope: "account-prod", key: "v1", query: query))
        for i in 0..<66 { store.save(scope: "account-prod", key: "key:\(i)", series: series) }
        XCTAssertNil(store.peek(scope: "account-prod", key: "key:0", query: query))
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("previews"), includingPropertiesForKeys: nil)
        XCTAssertLessThanOrEqual(files.count, 64)
        for file in files { try Data("broken".utf8).write(to: file) }
        XCTAssertNil(CloudHistoryPageCache(directory: root).previews.read(scope: "account-prod", key: "key:65", query: query))
    }
}

extension CloudHistoryPaginationTests {
    func testNewSparseRefreshReplacesOlderDenseValuesForGraphAndExport() async throws {
        for empty in [false, true] {
            let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
            let cache = CloudHistoryPageCache(directory: root)
            let dense = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 300, mode: .dense)
            let old = [300, 250, 200, 150, 100].map {
                CloudHistoryPage.Reading(timestamp: Int64($0), data: "0A", rssi: nil)
            }
            try await cache.save(.init(sensor: sensor, measurements: old), query: dense, covered: 100...300,
                                 scope: "freshness", now: Date(timeIntervalSince1970: 1000))
            let sparse = try CloudHistoryPageQuery(sensor: sensor, since: 140, until: 220, mode: .sparse)
            let updated: [CloudHistoryPage.Reading] = empty ? [] : [.init(timestamp: 200, data: "16", rssi: nil)]
            try await cache.save(.init(sensor: sensor, measurements: updated), query: sparse, covered: 140...220,
                                 scope: "freshness", now: Date(timeIntervalSince1970: 2000))
            let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 300, metrics: [.temperature])
            let load: CloudHistoryStream.Load = { _ in
                XCTFail("Complete archive must not download"); throw CancellationError()
            }
            var result: CloudHistoryProgress?
            for try await update in CloudHistoryStream.snapshots(
                query: query, scope: "freshness", options: .init(cache: cache), load: load,
                decode: { row, _ in [.temperature: Double(Int(row.data, radix: 16)!)] })
            { result = update }
            let expected: [Int64] = empty ? [100, 250, 300] : [100, 200, 250, 300]
            XCTAssertEqual(result?.series.samples(.temperature).map(\.timestamp), expected)
            XCTAssertEqual(result?.series.statistics(.temperature)?.max, empty ? 10 : 22)
            var exported: [CloudHistoryPage.Reading] = []
            try await CloudHistoryPageReader.read(query: query, scope: "freshness", cache: cache,
                load: load, consume: { page, _ in exported += page.measurements })
            XCTAssertEqual(exported.map(\.timestamp).sorted(), expected)
            XCTAssertEqual(exported.first { $0.timestamp == 200 }?.data, empty ? nil : "16")
        }
    }

    func testAdjacentPagesKeepFreshnessWhenAnIntermediateResponseArrivesLast() async throws {
        for empty in [false, true] {
            let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
            let cache = CloudHistoryPageCache(directory: root)
            for (bounds, time, data): (ClosedRange<Int64>, Double, String?) in [
                (100...199, 1000, "01"), (200...299, 3000, empty ? nil : "03"), (200...299, 2000, "02")
            ] {
                let query = try CloudHistoryPageQuery(sensor: sensor, since: bounds.lowerBound, until: bounds.upperBound, mode: .dense)
                let rows = data.map { [CloudHistoryPage.Reading(timestamp: bounds.upperBound, data: $0, rssi: nil)] } ?? []
                try await cache.save(.init(sensor: sensor, measurements: rows), query: query, covered: bounds,
                    scope: "compaction-order", now: Date(timeIntervalSince1970: time))
            }
            let reopened = CloudHistoryPageCache(directory: root)
            let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 299, metrics: [.temperature])
            let load: CloudHistoryStream.Load = { _ in XCTFail("Stored coverage must be reused"); throw CancellationError() }
            var exported: [CloudHistoryPage.Reading] = []
            try await CloudHistoryPageReader.read(query: query, scope: "compaction-order", cache: reopened,
                load: load, consume: { page, _ in exported += page.measurements })
            XCTAssertEqual(exported.sorted { $0.timestamp < $1.timestamp }.map(\.data), empty ? ["01"] : ["01", "03"])
            var result: CloudHistoryProgress?
            for try await progress in CloudHistoryStream.snapshots(query: query, scope: "compaction-order",
                options: .init(cache: reopened), load: load, decode: { row, _ in [.temperature: Double(Int(row.data, radix: 16)!)] }) {
                result = progress
            }
            XCTAssertEqual(result?.series.statistics(.temperature)?.max, empty ? 1 : 3)
        }
    }

    func testDelayedOlderResponsesCannotReplaceNewerReadingsOrEmptyCoverage() async throws {
        for empty in [false, true] {
            let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
            let cache = CloudHistoryPageCache(directory: root)
            let query = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 300, mode: .dense)
            let newer: [CloudHistoryPage.Reading] = empty ? [] : [.init(timestamp: 200, data: "02", rssi: nil)]
            try await cache.save(.init(sensor: sensor, measurements: newer), query: query,
                covered: 100...300, scope: "ordered", now: Date(timeIntervalSince1970: 2000))
            try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: 200, data: "01", rssi: nil)]),
                query: query, covered: 100...300, scope: "ordered", now: Date(timeIntervalSince1970: 1000))
            var rows: [CloudHistoryPage.Reading] = []
            let graph = try CloudGraphQuery(sensors: [sensor], since: 100, until: 300)
            try await CloudHistoryPageReader.read(query: graph, scope: "ordered", cache: cache,
                load: { _ in XCTFail("Already covered"); throw CancellationError() }, consume: { page, _ in rows += page.measurements })
            XCTAssertEqual(rows.map(\.data), empty ? [] : ["02"])
        }
    }

    func testEqualTimestampWriteOrderSurvivesPruningAndRestart() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        for (bounds, value): (ClosedRange<Int64>, String) in [(100...1700, "01"), (1000...2600, "02")] {
            let query = try CloudHistoryPageQuery(sensor: sensor, since: bounds.lowerBound, until: bounds.upperBound, mode: .dense)
            let rows = (0..<1500).reversed().map { CloudHistoryPage.Reading(timestamp: bounds.lowerBound + Int64($0), data: value, rssi: nil) }
            try await cache.save(.init(sensor: sensor, measurements: rows), query: query, covered: bounds,
                                 scope: "ties", now: Date(timeIntervalSince1970: 3000))
        }
        try await cache.prune(sensor: sensor, before: 500)
        let reopened = CloudHistoryPageCache(directory: root)
        var rows: [CloudHistoryPage.Reading] = []
        try await CloudHistoryPageReader.read(query: .init(sensors: [sensor], since: 1000, until: 1100),
            scope: "ties", cache: reopened, load: { _ in XCTFail("Already covered"); throw CancellationError() },
            consume: { page, _ in rows += page.measurements })
        XCTAssertEqual(rows.count, 101)
        XCTAssertTrue(rows.allSatisfy { $0.data == "02" })
    }

    func testFailedIndexPublicationRemovesOnlyTheUnpublishedPage() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let query = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .dense)
        let page = CloudHistoryPage(sensor: sensor, measurements: [.init(timestamp: 200, data: "01", rssi: nil)])
        try await cache.save(page, query: query, covered: 100...200, scope: "index")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }
        let index = try XCTUnwrap(files.first { $0.lastPathComponent == "index.json" })
        let bytes = try Data(contentsOf: index)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        try Data().write(to: index.appendingPathComponent("block"))
        do { try await cache.save(page, query: query, covered: 100...200, scope: "index"); XCTFail("Expected publication failure") }
        catch { }
        try FileManager.default.removeItem(at: index)
        try bytes.write(to: index)
        let remaining = try FileManager.default.contentsOfDirectory(at: index.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.filter { $0.pathExtension == "json" }.count, 2, "Only the original index and raw page remain")
        let reopened = CloudHistoryPageCache(directory: root)
        let entries = try await reopened.candidates(scope: "index", sensor: sensor)
        let stored = try await reopened.read(XCTUnwrap(entries.first), sensor: sensor)
        XCTAssertEqual(stored?.page.measurements.map(\.data), ["01"])
    }

    func testPrunedPagesSurviveAnAuthorizationErrorAfterIndexPublication() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let query = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .dense)
        let readings = [200, 100].map { CloudHistoryPage.Reading(timestamp: Int64($0), data: "00", rssi: nil) }
        try await cache.save(.init(sensor: sensor, measurements: readings), query: query,
                             covered: 100...200, scope: "prune", now: Date(timeIntervalSince1970: 1000))
        var publications = 0
        do {
            try await cache.prune(sensor: sensor, before: 150) { publish in
                try publish()
                publications += 1
                if publications == 2 { throw CocoaError(.fileWriteUnknown) }
                return true
            }
            XCTFail("Expected transaction completion to fail")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
        let reopened = CloudHistoryPageCache(directory: root)
        let entries = try await reopened.candidates(scope: "prune", sensor: sensor)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entry.lower...entry.upper, 150...200)
        let page = try await reopened.read(entry, sensor: sensor)
        XCTAssertEqual(page?.page.measurements.map(\.timestamp), [200])
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }
        XCTAssertEqual(files.filter { $0.pathExtension == "json" }.count, 2)
    }

    func testPreviewPruningStagesBeforeAuthorizationAndPreservesFilesWhenDenied() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 10]), (200, [.temperature: 20])])
        var series = sampler.series; series.loadedRanges = [100...200]
        cache.previews.save(scope: "preview", key: "plot", series: series)
        let folder = root.appendingPathComponent("previews")
        let original = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil).first)
        let bytes = try Data(contentsOf: original)
        for allowed in [false, true] {
            try await cache.prune(sensor: sensor, before: 150) { mutation in
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                XCTAssertEqual(files.filter { $0.pathExtension == "prune" }.count, 1,
                               "Encoding/writing must finish before taking the database lock")
                XCTAssertEqual(try Data(contentsOf: original), bytes,
                               "Preparation must not publish before authorization")
                if allowed { try mutation() }
                return allowed
            }
            let expected: [Int64] = allowed ? [200] : [100, 200]
            let memory = cache.previews.peek(scope: "preview", key: "plot", query: query)
            XCTAssertEqual(memory?.samples(.temperature).map(\.timestamp), expected)
            let reopened = CloudHistoryPageCache(directory: root).previews.read(
                scope: "preview", key: "plot", query: query)
            XCTAssertEqual(reopened?.samples(.temperature).map(\.timestamp), expected)
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            XCTAssertTrue(files.allSatisfy { $0.pathExtension == "json" }, "No staged files should remain")
        }
    }
}
