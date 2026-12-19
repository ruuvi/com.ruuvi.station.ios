import XCTest
@testable import RuuviCloud

final class CloudGraphViewportTests: XCTestCase {
    private func series(since: Int64 = 100, until: Int64 = 200, resolution: Int64 = 10,
                        samples: [(Int64, Double, Int64)] = [(100, 90, 10), (110, 90, 10), (120, 90, 10), (130, 90, 10)]) -> CloudGraphSeries {
        CloudGraphSeries(sensor: "AA:BB:CC:DD:EE:FF", name: "Test", since: since, until: until,
                          resolutionSeconds: resolution, offsetTemperature: 1, offsetHumidity: 0, offsetPressure: 0,
                          points: samples.map { time, value, count in
            CloudGraphPoint(timestamp: time, metrics: ["temperature": CloudGraphMetric(
                mean: value, min: value - 1, max: value + 1, count: count, last: nil),])
        })
    }

    func testFailedPartialDetailRetainsReadingsAndCanRetryTheSameWindow() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 110...180))
        XCTAssertTrue(viewport.accept(series(since: 110, until: 180), for: request, complete: false))
        viewport.fail(request)
        XCTAssertNotNil(viewport.detail)
        let retry = try XCTUnwrap(viewport.move(to: 110...180))
        XCTAssertNotEqual(retry.id, request.id)
        XCTAssertTrue(viewport.accept(series(since: 110, until: 180), for: retry))
        XCTAssertNil(viewport.move(to: 110...180))
    }

    func testZoomRoundsOutwardsAndKeepsFullTimeline() throws {
        var viewport = CloudGraphViewport(overview: series(since: 100, until: 63_072_100))
        let request = try XCTUnwrap(viewport.move(to: 123.7...345.1))
        XCTAssertEqual(request.window.since, 123)
        XCTAssertEqual(request.window.until, 346)
        XCTAssertEqual(viewport.timeline.until, 63_072_100)
        XCTAssertTrue(viewport.isZoomed)
        XCTAssertNil(viewport.move(to: 123.7...345.1), "Repeated gesture coordinates must coalesce")
        XCTAssertEqual(viewport.pending, request)
    }

    func testLateResponseCannotReplaceNewPanOrOverview() throws {
        var viewport = CloudGraphViewport(overview: series())
        let first = try XCTUnwrap(viewport.move(to: 110...130))
        let second = try XCTUnwrap(viewport.move(to: 130...150))
        XCTAssertFalse(viewport.accept(series(since: 110, until: 130), for: first))
        XCTAssertTrue(viewport.accept(series(since: 130, until: 150), for: second))
        let third = try XCTUnwrap(viewport.move(to: 150...170))
        XCTAssertNil(viewport.move(to: 99...201))
        XCTAssertNil(viewport.pending)
        XCTAssertNil(viewport.detail)
        XCTAssertFalse(viewport.accept(series(since: 150, until: 170), for: third))
        XCTAssertFalse(viewport.isZoomed)
    }

    func testDetailReplacesOverlappingBucketsAndUsesTheirOwnCounts() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 111...129))
        XCTAssertTrue(viewport.accept(series(since: 111, until: 129, resolution: 2,
                                             samples: [(110, 10, 1), (112, 20, 3)]), for: request))
        let samples = viewport.segments(.temperature).flatMap { $0 }
        XCTAssertEqual(samples.map(\.timestamp).sorted(), [100, 111, 112, 130])
        XCTAssertFalse(samples.contains { $0.timestamp == 120 }, "Coarse values must not survive inside detail")
        let stats = try XCTUnwrap(viewport.statistics(.temperature, in: 111...129))
        XCTAssertEqual(stats.min, 10)
        XCTAssertEqual(stats.max, 22)
        XCTAssertEqual(try XCTUnwrap(stats.mean), 18.5, accuracy: 0.0001)
        XCTAssertEqual(viewport.segments(.temperature).count, 3, "Do not draw lines between overview and detail")
    }

    func testEmptyDetailLeavesAGapAndStillAllowsPanning() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 111...129))
        XCTAssertTrue(viewport.accept(series(since: 111, until: 129, resolution: 1, samples: []), for: request))
        XCTAssertNil(viewport.statistics(.temperature, in: 111...129))
        XCTAssertEqual(viewport.segments(.temperature).flatMap { $0 }.map(\.timestamp), [100, 130])
        XCTAssertTrue(viewport.hasMetric(.temperature))
        XCTAssertNotNil(viewport.move(to: 140...160))
    }

    func testRefreshAndRetryDoNotReuseStaleRequests() throws {
        var viewport = CloudGraphViewport(overview: series())
        let first = try XCTUnwrap(viewport.move(to: 110...130))
        XCTAssertTrue(viewport.accept(series(since: 110, until: 130), for: first))
        XCTAssertNil(viewport.move(to: 110...130))
        let refresh = try XCTUnwrap(viewport.move(to: 110...130, force: true))
        XCTAssertNotEqual(first.id, refresh.id)
        viewport.fail(first)
        XCTAssertEqual(viewport.pending, refresh)
        viewport.fail(refresh)
        let retry = try XCTUnwrap(viewport.move(to: 110...130, force: true))
        XCTAssertNotEqual(retry.id, refresh.id)
    }

    func testRetentionClampIsAcceptedWithoutRepeatedRequests() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 100...130))
        XCTAssertTrue(viewport.accept(series(since: 102, until: 130), for: request))
        XCTAssertNil(viewport.move(to: 100...130))
        XCTAssertEqual(viewport.detail?.since, 102)
    }
    func testServerClockClampClearsPendingAndAllowsRefresh() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 110...190))
        XCTAssertTrue(viewport.accept(series(since: 112, until: 187), for: request))
        XCTAssertNil(viewport.pending)
        XCTAssertNil(viewport.move(to: 110...190))
        XCTAssertEqual(viewport.visible, request.window)
        XCTAssertEqual(viewport.detail?.until, 187)
        XCTAssertNotNil(viewport.move(to: 110...190, force: true))
    }

    func testDetailRejectsOutOfRequestOrReversedBounds() throws {
        var viewport = CloudGraphViewport(overview: series())
        let request = try XCTUnwrap(viewport.move(to: 110...190))
        for (since, until): (Int64, Int64) in [(109, 190), (110, 191), (180, 179)] {
            XCTAssertFalse(viewport.accept(series(since: since, until: until), for: request))
            XCTAssertEqual(viewport.pending, request)
            XCTAssertNil(viewport.detail)
        }
    }

}

extension CloudGraphViewportTests {
    private func rawSeries(_ range: ClosedRange<Int64>, _ values: [(Int64, Double)]) throws -> CloudGraphSeries {
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: range.lowerBound,
                                       until: range.upperBound, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage(values.map { ($0.0, [.temperature: $0.1]) })
        var result = sampler.series
        result.loadedRanges = [range]
        return result
    }

    func testAuthoritativeEmptyDetailBreaksAnOlderContinuousOverview() throws {
        let values: [(Int64, Double)] = stride(from: Int64(0), through: 20_000, by: 60).map { ($0, 20) }
        var viewport = CloudGraphViewport(overview: try rawSeries(0...20_000, values))
        let request = try XCTUnwrap(viewport.move(to: 5000...15_000))
        XCTAssertTrue(viewport.accept(try rawSeries(5000...15_000, []), for: request))
        let segments = viewport.segments(.temperature)
        XCTAssertEqual(segments.count, 2)
        XCTAssertTrue(segments[0].allSatisfy { $0.timestamp < 5000 })
        XCTAssertTrue(segments[1].allSatisfy { $0.timestamp > 15_000 })
    }

    func testRawDetailKeepsContinuousLineThroughBothViewportEdges() throws {
        var viewport = CloudGraphViewport(overview: try rawSeries(0...864_000,
            [(100, 20), (160, 21), (220, 22), (280, 23), (340, 24)]))
        let request = try XCTUnwrap(viewport.move(to: 200...260))
        XCTAssertTrue(viewport.accept(try rawSeries(200...260, [(220, 22)]), for: request))
        let segments = viewport.segments(.temperature)
        XCTAssertEqual(segments.count, 1, "A detail boundary is not a gap in the measurements")
        XCTAssertEqual(segments.flatMap { $0 }.map(\.timestamp), [100, 160, 220, 280, 340])
        let statistics = try XCTUnwrap(viewport.statistics(.temperature, in: 200...260))
        XCTAssertEqual(statistics.min, 22, "Context outside the viewport must not enter its statistics")
        XCTAssertEqual(statistics.max, 22)
    }

    func testRawDetailPreservesActualGapsAndUndownloadedIslands() throws {
        var overview = try rawSeries(0...30_000, [(100, 20), (160, 21), (10_000, 22), (10_060, 23)])
        var viewport = CloudGraphViewport(overview: overview)
        let request = try XCTUnwrap(viewport.move(to: 9_980...10_020))
        XCTAssertTrue(viewport.accept(try rawSeries(9_980...10_020, [(10_000, 22)]), for: request))
        XCTAssertEqual(viewport.segments(.temperature).map { $0.map(\.timestamp) }, [[100, 160], [10_000, 10_060]])
        overview.loadedRanges = [0...160, 10_000...30_000]
        viewport = CloudGraphViewport(overview: overview)
        XCTAssertEqual(viewport.segments(.temperature).count, 2)
    }

    func testRawDetailJoinsAContinuousDownsampledOverviewEvenAcrossWideDrawingIntervals() throws {
        let readings: [(Int64, Double)] = stride(from: Int64(0), through: 864_000, by: 60).map { ($0, 20) }
        var viewport = CloudGraphViewport(overview: try rawSeries(0...864_000, readings))
        let request = try XCTUnwrap(viewport.move(to: 431_970...432_030))
        XCTAssertTrue(viewport.accept(try rawSeries(431_970...432_030, [(432_000, 20)]), for: request))
        XCTAssertEqual(viewport.segments(.temperature).count, 1)
        XCTAssertLessThanOrEqual(viewport.segments(.temperature).flatMap { $0 }.count, 401)
    }
}


extension CloudGraphViewportTests {
    func testPreparedNeighborsSurviveDetailReplacementAndKeepExactStatisticsSeparate() throws {
        func raw(_ range: ClosedRange<Int64>, step: Int = 60, value: Double = 20) throws -> CloudGraphSeries {
            var sampler = CloudHistorySampler(query: try CloudGraphQuery(
                sensors: ["AA:BB:CC:DD:EE:FF"], since: range.lowerBound, until: range.upperBound,
                metrics: [.temperature]), maximumPoints: 1200)
            sampler.addPage(stride(from: range.lowerBound, through: range.upperBound, by: step).map { ($0,[.temperature:value]) })
            var series = sampler.series; series.loadedRanges = [range]; return series
        }
        var viewport = CloudGraphViewport(overview: try raw(100...94_000_000, step: 86400))
        viewport.retainContext(try raw(10_000...20_000, value: 40))
        let request = try XCTUnwrap(viewport.move(to: 12_000...13_000))
        XCTAssertTrue(viewport.accept(try raw(12_000...13_000), for: request))
        let samples = viewport.segments(.temperature).flatMap { $0 }
        XCTAssertTrue(samples.contains { $0.timestamp == 10_000 && $0.value == 40 })
        XCTAssertTrue(samples.contains { $0.timestamp == 12_000 && $0.value == 20 })
        XCTAssertEqual(viewport.statistics(.temperature, in: 12_000...13_000)?.mean, 20)
        for offset: Int64 in [20000,30000,40000] { viewport.retainContext(try raw(offset...(offset+10000))) }
        XCTAssertEqual(viewport.contexts.count,2)
        _ = viewport.move(to: viewport.timeline.range)
        XCTAssertEqual(viewport.segments(.temperature).flatMap { $0 }.count,viewport.overview.samples(.temperature).count)
    }
}
