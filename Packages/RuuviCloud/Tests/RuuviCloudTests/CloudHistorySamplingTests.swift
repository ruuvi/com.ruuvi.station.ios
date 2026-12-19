@testable import RuuviCloud
import Foundation
import XCTest

@available(iOS 15.0, macOS 12.0, *)
final class CloudHistorySamplingTests: XCTestCase {
    private let sensor = "AA:BB:CC:DD:EE:FF"

    func testThreeYearsOfMinuteReadingsRetainsRealExtremaAndBoundedPlot() throws {
        let count = 1095 * 1440 + 1
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 100 + Int64(count - 1) * 60, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        let peak = 999_999
        for start in stride(from: 0, to: count, by: 1500).reversed() {
            sampler.addPage((start..<min(start + 1500, count)).reversed().map { index in
                (100 + Int64(index) * 60, [.temperature: index == peak ? 1234 : Double(index % 101)])
            })
        }
        let series = sampler.series
        let points = series.samples(.temperature)
        XCTAssertLessThanOrEqual(points.count, 400)
        XCTAssertEqual(series.history?.counts[.temperature], count)
        XCTAssertEqual(series.statistics(.temperature)?.max, 1234)
        XCTAssertEqual(points.first?.timestamp, query.since)
        XCTAssertEqual(points.last?.timestamp, query.until)
        XCTAssertTrue(points.contains { $0.timestamp == 100 + Int64(peak) * 60 && $0.value == 1234 })
        XCTAssertEqual(Set(points.map(\.segment)).count, 1, "Sparse display samples must not create raw-data gaps")
        for point in points {
            let index = (point.timestamp - 100) / 60
            XCTAssertEqual(point.value, index == peak ? 1234 : Double(index % 101))
        }
    }

    func testTimeWeightedStatisticsAreIndependentOfPageOrderAndDisplaySamples() throws {
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(200, [.temperature: 10])])
        sampler.addPage([(110, [.temperature: 10]), (100, [.temperature: 0])])
        let stats = try XCTUnwrap(sampler.series.statistics(.temperature))
        XCTAssertEqual(try XCTUnwrap(stats.mean), 9.5, accuracy: 0.000001)
        XCTAssertEqual(stats.min, 0); XCTAssertEqual(stats.max, 10)
        XCTAssertNil(sampler.series.statistics(.temperature, in: 150...200))
    }

    func testRawGapsPreserveEdgesAndExistingAverageFormula() throws {
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 10000, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 0]), (110, [.temperature: 10]), (10000, [.temperature: 20])])
        let points = sampler.series.samples(.temperature)
        XCTAssertEqual(points.map(\.segment), [0, 0, 1])
        XCTAssertEqual(try XCTUnwrap(sampler.series.statistics(.temperature)?.mean),
                       (50 + 9890 * 15) / 9900.0, accuracy: 0.000001)
    }

    func testExtremeZoomBoundsCannotOverflowStatisticsConversion() throws {
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 2]), (200, [.temperature: 4])])
        XCTAssertNil(sampler.series.statistics(.temperature, in: -.infinity...Double.infinity))
        XCTAssertEqual(sampler.series.statistics(.temperature, in: -1e100...1e100)?.mean, 3)
    }

    func testExplicitRecentRefreshCanReplaceStaleReadingsWithoutReloadingArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let now = Date(); let end = Int64(now.timeIntervalSince1970)
        let query = try CloudGraphQuery(sensors: [sensor], since: end - 5 * 86400, until: end, metrics: [.temperature])
        for (mode, lower, upper) in [(CloudHistoryPageQuery.Mode.sparse, query.since, end - 86400), (.dense, end - 86400 + 1, end)] {
            let pageQuery = try CloudHistoryPageQuery(sensor: sensor, since: lower, until: upper, mode: mode)
            try await cache.save(.init(sensor: sensor, measurements: [.init(timestamp: upper, data: "01", rssi: nil)]),
                                 query: pageQuery, covered: lower...upper, scope: "fixture", now: now.addingTimeInterval(-30 * 86400))
        }
        let calls = RefreshTestCalls()
        var final: CloudHistoryProgress?
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "fixture",
            options: .init(cache: cache, now: now, refresh: .init(recentHours: 48, now: now)),
            load: { request in
                await calls.record(request)
                return .init(sensor: request.sensor, measurements: [])
            }, decode: { _, _ in [.temperature: 1] }) { final = update }
        let requests = await calls.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.map(\.mode), [.dense, .sparse])
        XCTAssertEqual(requests.map(\.since).min(), end - 48 * 3600)
        XCTAssertTrue(try XCTUnwrap(final).complete)
        XCTAssertEqual(final?.readings, 0, "An authoritative empty refresh removes stale recent readings")
    }
}

private actor RefreshTestCalls {
    var requests: [CloudHistoryPageQuery] = []
    func record(_ request: CloudHistoryPageQuery) { requests.append(request) }
}

extension CloudHistorySamplingTests {
    func testStatisticsPreviewUsesRawPartialTotalsAndNeverClipsOverviewStatistics() throws {
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(100, [.temperature: 0]), (150, [.temperature: 30]), (200, [.temperature: 0])])
        var series = sampler.series
        series.loadedRanges = [100...200]
        var viewport = CloudGraphViewport(overview: series)
        XCTAssertEqual(viewport.statisticsPreview(.temperature, in: 100...200).phase, .ready)
        let request = try XCTUnwrap(viewport.move(to: 120...180))
        XCTAssertEqual(viewport.statisticsPreview(.temperature, in: 120...180).phase, .updating)
        let detailQuery = try CloudGraphQuery(sensors: query.sensors, since: 120, until: 180, metrics: [.temperature])
        var detailSampler = CloudHistorySampler(query: detailQuery)
        detailSampler.addPage([(160, [.temperature: 4]), (180, [.temperature: 8])])
        var detail = detailSampler.series; detail.loadedRanges = [160...180]
        XCTAssertTrue(viewport.accept(detail, for: request, complete: false))
        let partial = viewport.statisticsPreview(.temperature, in: 120...180)
        XCTAssertEqual(partial.phase, .partial)
        XCTAssertEqual(partial.values?.mean, 6)
        detail.loadedRanges = [120...180]
        XCTAssertTrue(viewport.accept(detail, for: request))
        XCTAssertEqual(viewport.statisticsPreview(.temperature, in: 120...180).phase, .ready)
        viewport.historyFailed = true
        XCTAssertEqual(viewport.statisticsPreview(.temperature, in: 120...180).phase, .failed)
    }
}


extension CloudHistorySamplingTests {
    func testPartialTailReplacesCheckedOverlapIncludingAnEmptyAuthoritativeAnswer() throws {
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 0, until: 1100, metrics: [.temperature])
        var previous = CloudHistorySummary(query: query).series
        previous.history = .init(range: 0...1100, samples: [.temperature: [
            .init(timestamp: 100, value: 10, segment: 0), .init(timestamp: 950, value: 20, segment: 0)
        ]], totals: [:], counts: [:])
        previous.loadedRanges = [0...1100]
        for fresh in [[], [CloudGraphSample(timestamp: 950, value: 30, segment: 0),
                            CloudGraphSample(timestamp: 1000, value: 40, segment: 0)]] {
            var update = CloudHistorySummary(query: query).series
            update.history = .init(range: 0...1100, samples: [.temperature: fresh], totals: [:], counts: [:], statisticsPartial: true)
            update.loadedRanges = [900...1100]
            let merged = update.preservingLoadedHistory(previous)
            XCTAssertEqual(merged.samples(.temperature).map(\.timestamp), [100] + fresh.map(\.timestamp))
            XCTAssertEqual(merged.samples(.temperature).map(\.value), [10] + fresh.map(\.value))
            XCTAssertEqual(merged.samples(.temperature).map(\.segment), Array(repeating: 0, count: fresh.count + 1))
            XCTAssertTrue(merged.history?.statisticsPartial == true)
        }
    }
}
