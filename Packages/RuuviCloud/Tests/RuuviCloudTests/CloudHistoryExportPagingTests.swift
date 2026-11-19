@testable import RuuviCloud
import Foundation
import XCTest

final class CloudHistoryExportPagingTests: XCTestCase {
    private let sensor = "AA:BB:CC:DD:EE:FF"

    func testRawExportContinuesShortPagesAndReusesArchiveAfterRecentRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let end = Int64(now.timeIntervalSince1970)
        let lower = end - 5 * 86400
        let query = try CloudGraphQuery(sensors: [sensor], since: lower, until: end)
        let archive = try CloudHistoryPageQuery(sensor: sensor, since: lower, until: end - 86400, mode: .sparse)
        let archived = [end - 86400, end - 3 * 86400, lower]
        try await cache.save(page(archived), query: archive, covered: lower...(end - 86400), scope: "fixture",
                             now: now.addingTimeInterval(-30 * 86400))
        let calls = ExportPagingCalls()
        var exported: [Int64] = []
        try await CloudHistoryPageReader.read(query: query, scope: "fixture", cache: cache, now: now,
            refresh: .init(recentHours: 48, now: now), load: { request in
                let count = await calls.record(request)
                // A short nonempty page is not proof that the interval is complete.
                return .init(sensor: request.sensor, measurements: count == 1 ? [.init(timestamp: end - 60, data: "01", rssi: nil)] : [])
            }, consume: { page, _ in exported += page.measurements.map(\.timestamp) })
        let requests = await calls.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[1].until, end - 61)
        XCTAssertEqual(requests.map(\.since).min(), end - 48 * 3600)
        XCTAssertEqual(exported, [end - 60, end - 3 * 86400, lower], "Stale recent rows must not leak into a complete export")
    }

    func testMissingCachedPageIsRefetchedRatherThanExportedAsEmpty() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let request = try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .sparse)
        try await cache.save(page([200, 100]), query: request, covered: 100...200, scope: "fixture")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }
        for url in files where UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            try FileManager.default.removeItem(at: url)
        }
        let calls = ExportPagingCalls()
        var exported: [Int64] = []
        try await CloudHistoryPageReader.read(query: .init(sensors: [sensor], since: 100, until: 200),
            scope: "fixture", cache: cache, load: { request in
                _ = await calls.record(request)
                return self.page([200, 100])
            }, consume: { page, _ in exported += page.measurements.map(\.timestamp) })
        XCTAssertEqual(exported, [200, 100])
        let requests = await calls.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testLocalCloudMergePreservesLocalOnlyRowsAndCloudWinsTiesAcrossPages() async throws {
        typealias Row = (time: Int64, value: String)
        var output: [Row] = []
        try await CloudHistoryLocalMerger.mergeValues(cloud: [Row(10, "cloud"), Row(6, "cloud")],
            range: 1...10, timestamp: { $0.time }, local: { _, cursor in
                if cursor == nil { return .init(values: [Row(10, "local"), Row(9, "local"), Row(6, "local")], next: "page2") }
                return .init(values: [Row(6, "duplicate"), Row(3, "local"), Row(1, "local")], next: nil)
            }, consume: { output += $0 })
        XCTAssertEqual(output.map(\.time), [10, 9, 6, 3, 1])
        XCTAssertEqual(output.map(\.value), ["cloud", "local", "cloud", "local", "local"])
    }

    func testExportPropagatesAReadFailureInsteadOfReturningAPartialSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ExportPagingCalls()
        var received = 0
        do {
            try await CloudHistoryPageReader.read(query: .init(sensors: [sensor], since: 100, until: 200),
                scope: "fixture", cache: .init(directory: root), load: { request in
                    if await calls.record(request) == 1 { return self.page([200]) }
                    throw CloudGraphError.unauthorized
                }, consume: { page, _ in received += page.measurements.count })
            XCTFail("A failed subsequent page must fail the export")
        } catch CloudGraphError.unauthorized { }
        XCTAssertEqual(received, 1)
    }

    private func page(_ timestamps: [Int64]) -> CloudHistoryPage {
        .init(sensor: sensor, measurements: timestamps.map { .init(timestamp: $0, data: "01", rssi: nil) })
    }
}

private actor ExportPagingCalls {
    var requests: [CloudHistoryPageQuery] = []
    func record(_ query: CloudHistoryPageQuery) -> Int { requests.append(query); return requests.count }
}

extension CloudHistoryExportPagingTests {
    func testExportKeepsUsingArchiveWhenNewTailCompactsAnUnreadCachedPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let stored = try CloudHistoryPageQuery(sensor: sensor, since: 10, until: 50, mode: .sparse)
        try await cache.save(page(Array(stride(from: Int64(50), through: 10, by: -1))), query: stored, covered: 10...50, scope: "fixture")
        let calls = ExportPagingCalls()
        var exported: [Int64] = []
        try await CloudHistoryPageReader.read(query: .init(sensors: [sensor], since: 0, until: 100), scope: "fixture", cache: cache, refresh: .init(),
            load: { request in
                _ = await calls.record(request)
                return self.page(Array(stride(from: request.until, through: request.since, by: -1)))
            }, consume: { page, _ in exported += page.measurements.map(\.timestamp) })
        XCTAssertEqual(exported, Array(stride(from: Int64(100), through: 0, by: -1)))
        let requested = await calls.requests
        XCTAssertEqual(requested.map { $0.since...$0.until }, [51...100, 0...9])
    }
}
