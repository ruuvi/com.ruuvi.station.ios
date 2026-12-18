import Foundation
@testable import RuuviCloud
import XCTest

@MainActor
final class HistoryInteractionTests: XCTestCase {
    private func eventually(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<150 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Synthetic history state did not settle", file: file, line: line)
    }

    func testScrollingKeepsAnUnchangedOverviewRequestAndItsProgress() async throws {
        let source = InteractionHistorySource(blockedCall: 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var starts = 0
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" }, cache: .init(directory: root),
            callbacks: .init(
                changed: { _, _ in }, progress: { if $0 == 0 { starts += 1 } },
                failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { await source.calls == 1 }
        let range = try XCTUnwrap(loader.viewport?.timeline.range)
        let initialStarts = starts
        for _ in 0..<3 {
            loader.setInteraction(active: true)
            loader.move(to: range)
            loader.setInteraction(active: false)
        }
        await source.release()
        await eventually { loader.viewport?.historyLoading == false }
        let calls = await source.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(starts, initialStarts)
    }

    func testZoomOutCancelsPendingDetailAndRestoresCompletedOverviewState() async throws {
        let source = InteractionHistorySource(blockedCall: 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "zoom-out" }, cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in },
                failed: { _, _ in XCTFail("Cancelled detail must not fail the overview") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 240, metrics: [.temperature], decode: { _, _ in [:] })
        // Ten days uses two lanes. Block the second lane only after overview completes.
        await source.release()
        await eventually { loader.viewport?.historyLoading == false }
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        let before = await source.calls
        await source.blockNext()
        loader.move(to: Double(timeline.until - 7200)...Double(timeline.until - 3600))
        await eventually { await source.calls > before && loader.viewport?.historyLoading == true }
        loader.setInteraction(active: true)
        loader.move(to: timeline.range)
        loader.setInteraction(active: false)
        XCTAssertFalse(try XCTUnwrap(loader.viewport).historyLoading, "The complete overview must not inherit cancelled detail loading")
        XCTAssertNil(loader.viewport?.pending)
        XCTAssertNil(loader.viewport?.detail)
        await source.release()
        try await Task.sleep(nanoseconds: 300_000_000)
        let calls = await source.calls
        XCTAssertEqual(calls, before + 1, "Zoom out must not restart overview downloads")
    }

    func testDetailRequestSurvivesScrollingAndCoordinateRounding() async throws {
        let source = InteractionHistorySource(blockedCall: 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var displays = 0
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" },
            cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in displays += 1 }, progress: { _ in },
                failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { loader.viewport?.historyLoading == false }
        let end = Double(try XCTUnwrap(loader.viewport?.timeline.until))
        loader.move(to: (end - 1800)...(end - 600))
        await eventually { await source.calls == 2 }
        let before = displays
        loader.setInteraction(active: true)
        loader.move(to: (end - 1800.0000001)...(end - 599.9999999))
        await source.release()
        await eventually { loader.viewport?.pending == nil }
        XCTAssertEqual(displays, before, "Do not replace chart data while a gesture is active")
        loader.setInteraction(active: false)
        let calls = await source.calls
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(displays, before + 1, "Publish the pending plot once at the end")
    }

    func testLiveRefreshFinishingDuringScrollDoesNotTurnTheOverviewIntoDetail() async throws {
        let source = InteractionHistorySource(blockedCall: 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = Date()
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" },
            cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { error, _ in XCTFail("Unexpected error: \(error)") },
                isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { loader.viewport?.historyLoading == false }
        loader.move(to: try XCTUnwrap(loader.viewport?.timeline.range))
        now = now.addingTimeInterval(65)
        loader.refresh(silent: true)
        await eventually { await source.calls == 2 }
        loader.setInteraction(active: true)
        await source.release()
        await eventually { loader.viewport?.timeline.until == Int64(now.timeIntervalSince1970) }
        loader.setInteraction(active: false)
        XCTAssertFalse(try XCTUnwrap(loader.viewport).isZoomed)
        XCTAssertNil(loader.viewport?.pending)
        let calls = await source.calls
        XCTAssertEqual(calls, 2)
    }

    func testBackgroundFailureDuringGestureDoesNotReplaceChartData() async throws {
        let source = InteractionHistorySource(blockedCall: 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var displays = 0
        var now = Date()
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" },
            cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in displays += 1 }, progress: { _ in },
                failed: { error, _ in XCTFail("Background refresh must retain the graph: \(error)") },
                isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { loader.viewport?.historyLoading == false }
        now = now.addingTimeInterval(65)
        loader.refresh(silent: true, reportFailure: false)
        await eventually { await source.calls == 2 }
        loader.setInteraction(active: true)
        let before = displays
        await source.fail()
        await source.release()
        await eventually { loader.viewport?.historyFailed == true }
        XCTAssertEqual(displays, before)
        loader.setInteraction(active: false)
        XCTAssertEqual(displays, before + 1)
    }

    func testBackgroundFailureKeepsThePlotWithoutOpeningAnAlert() async throws {
        let source = InteractionHistorySource()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var errors = 0
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" },
            cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { _, _ in errors += 1 }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { loader.viewport?.historyLoading == false }
        let timeline = loader.viewport?.timeline
        await source.fail()
        loader.refresh(reportFailure: false)
        await eventually { loader.viewport?.historyFailed == true }
        XCTAssertEqual(errors, 0)
        XCTAssertEqual(loader.viewport?.timeline, timeline)
        loader.refresh()
        await eventually { errors == 1 }
    }

    func testPartialDetailStatisticsStayStaleEvenWithCompleteOverviewCoverage() throws {
        let sensor = "AA:BB:CC:DD:EE:FF"
        var overview = CloudHistorySampler(query: try .init(sensors: [sensor], since: 100, until: 200, metrics: [.temperature]))
        overview.addPage([(120, [.temperature: 10]), (160, [.temperature: 11])])
        var series = overview.series; series.loadedRanges = [100...200]
        var viewport = CloudGraphViewport(overview: series)
        let request = try XCTUnwrap(viewport.move(to: 110...180))
        var detail = CloudHistorySampler(query: try .init(sensors: [sensor], since: 110, until: 180, metrics: [.temperature]))
        detail.addPage([(160, [.temperature: 12])])
        series = detail.series; series.loadedRanges = [150...180]
        XCTAssertTrue(viewport.accept(series, for: request, complete: false))
        XCTAssertNil(viewport.statistics(.temperature, in: 110...180))
        XCTAssertNotEqual(viewport.statisticsPreview(.temperature, in: 110...180).phase, .ready)
    }

    func testClearStopsAnInFlightPageAndKeepsItsCacheEmpty() async throws {
        let source = InteractionHistorySource(blockedCall: 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "interaction" }, cache: cache,
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { error, _ in XCTFail("Unexpected error: \(error)") },
                isVisible: { true }))
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], decode: { _, _ in [:] })
        await eventually { await source.calls == 1 }
        let clearing = loader.clear()
        XCTAssertNil(loader.viewport)
        await source.release()
        try await clearing.value
        let remaining = try await cache.candidates(scope: "interaction", sensor: "AA:BB:CC:DD:EE:FF")
        XCTAssertTrue(remaining.isEmpty)
    }

    func testPartialDetailKeepsTheOverviewInUnloadedAreas() throws {
        func series(_ start: Int64, _ end: Int64, _ values: [(Int64, Double)]) -> CloudGraphSeries {
            CloudGraphSeries(sensor: "AA:BB:CC:DD:EE:FF", name: "Synthetic", since: start, until: end,
                resolutionSeconds: 1, offsetTemperature: 0, offsetHumidity: 0, offsetPressure: 0,
                points: values.map { time, value in CloudGraphPoint(timestamp: time,
                    metrics: ["temperature": CloudGraphMetric(mean: value, min: value, max: value, count: 1, last: nil)]) })
        }
        var overview = series(100, 200, [(120, 10), (160, 11)])
        overview.loadedRanges = [100...200]
        var viewport = CloudGraphViewport(overview: overview)
        let request = try XCTUnwrap(viewport.move(to: 110...180))
        var detail = series(110, 180, [(160, 12)])
        detail.loadedRanges = [150...180]
        XCTAssertTrue(viewport.accept(detail, for: request, complete: false))
        let points = viewport.segments(.temperature).flatMap { $0 }
        XCTAssertEqual(points.map(\.timestamp), [120, 160])
        XCTAssertTrue(viewport.isLoaded(110...180))
    }
}

private actor InteractionHistorySource {
    private(set) var calls = 0
    private var blockedCall: Int?
    private var released = false
    private var failing = false
    init(blockedCall: Int? = nil) { self.blockedCall = blockedCall }
    func release() { released = true }
    func blockNext() { blockedCall = calls + 1; released = false }
    func fail() { failing = true }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        calls += 1
        if calls == blockedCall {
            while !released { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        if failing { throw CloudGraphError.http(status: 404, retryAfter: nil) }
        return CloudHistoryPage(sensor: query.sensor, measurements: [])
    }
}


extension HistoryInteractionTests {
    func testThreeYearPanningUsesPreparedNeighborsWithoutCloudDuringGesture() async throws {
        let now: Int64 = 1_900_000_000
        let source = BufferedHistorySource(now: now)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "buffered" }, cache: .init(directory: root),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { error, _ in XCTFail("Unexpected error: \(error)") },
                isVisible: { true }), clock: { Date(timeIntervalSince1970: Double(now)) })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "FA:00:00:00:00:01", hours: 1096*24, metrics: [.temperature], decode: { _, _ in [.temperature: 20] })
        await eventually { await source.blocked }
        let beforeZoom = await source.calls.count
        let lower = now - 10*86400
        loader.move(to: Double(lower)...Double(lower+3600))
        await eventually { loader.viewport?.contexts.contains { ($0.loadedRanges ?? []).contains { $0.lowerBound < lower && $0.upperBound > lower+3600 } } == true }
        let beforePan = await source.calls.count
        loader.setInteraction(active: true)
        loader.move(to: Double(lower+900)...Double(lower+4500))
        let samples = try XCTUnwrap(loader.viewport).segments(.temperature).flatMap { $0 }
        XCTAssertTrue(samples.contains { $0.timestamp <= lower+900 })
        XCTAssertTrue(samples.contains { $0.timestamp >= lower+4500 })
        try await Task.sleep(nanoseconds: 150_000_000)
        let duringPan = await source.calls.count
        XCTAssertEqual(beforePan, duringPan, "Only cached preparation may run while touching")
        loader.setInteraction(active: false)
        await eventually { loader.viewport?.detail?.since == lower+900 && loader.viewport?.pending == nil }
        let viewport = try XCTUnwrap(loader.viewport)
        XCTAssertLessThanOrEqual(viewport.contexts.count, 2)
        XCTAssertTrue(viewport.contexts.allSatisfy { $0.samples(.temperature).count <= 1200 })
        XCTAssertEqual(viewport.statistics(.temperature, in: Double(lower+900)...Double(lower+4500))?.mean, 20)
        let calls = await source.calls
        XCTAssertTrue(calls.dropFirst(beforeZoom).allSatisfy { $0.until - $0.since <= 10803 })
    }
}

private actor BufferedHistorySource {
    let now: Int64
    var calls: [CloudHistoryPageQuery] = []
    var blocked = false
    init(now: Int64) { self.now = now }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        calls.append(query)
        if query.until-query.since > 86400 {
            blocked = true
            try await Task.sleep(nanoseconds: 60_000_000_000)
            try Task.checkCancellation()
        }
        let rows = stride(from: query.until, through: query.since, by: -60).prefix(1500).map {
            CloudHistoryPage.Reading(timestamp: $0, data: "14", rssi: nil)
        }
        return CloudHistoryPage(sensor: query.sensor, measurements: Array(rows))
    }
}

extension HistoryInteractionTests {
    func testDetailPagesAppearBeforeCompletionAndSurviveALaterFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = PartialDetailHistorySource()
        var emitted: [CloudGraphViewport] = []
        var errors = 0
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "partial-detail" },
            cache: .init(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { view, _ in emitted.append(view) }, progress: { _ in }, failed: { _, _ in errors += 1 },
                isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature],
                     decode: { row, _ in [.temperature: Double(Int(row.data, radix: 16)!)] })
        await eventually { loader.viewport?.historyLoading == false }
        let end = Double(try XCTUnwrap(loader.viewport?.timeline.until))
        let range = (end - 1800)...(end - 600)
        loader.move(to: range)
        await eventually { loader.viewport?.detail?.samples(.temperature).isEmpty == false }
        let detail = try XCTUnwrap(loader.viewport?.detail)
        XCTAssertNotNil(loader.viewport?.pending)
        XCTAssertTrue(loader.viewport?.historyLoading == true)
        XCTAssertTrue(emitted.contains { $0.pending != nil && $0.detail?.samples(.temperature).isEmpty == false })
        XCTAssertEqual(detail.samples(.temperature).map(\.value), Array(repeating: 20, count: 6))
        let visible = loader.viewport?.visible
        await source.failRemainingPage()
        await eventually { errors == 1 }
        XCTAssertEqual(loader.viewport?.detail?.samples(.temperature).map(\.timestamp),
                       detail.samples(.temperature).map(\.timestamp))
        XCTAssertEqual(loader.viewport?.visible, visible)
        XCTAssertTrue(loader.viewport?.historyFailed == true)
        XCTAssertNil(loader.viewport?.pending)
        emitted.removeAll()
        loader.refresh()
        await eventually { errors == 2 }
        XCTAssertTrue(emitted.allSatisfy {
            $0.detail?.samples(.temperature).map(\.timestamp) == detail.samples(.temperature).map(\.timestamp)
        }, "A retry without any downloaded coverage must retain the previously plotted detail")
    }
}

private actor PartialDetailHistorySource {
    var calls = 0
    var failRemaining = false
    func failRemainingPage() { failRemaining = true }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        calls += 1
        if calls == 1 {
            return .init(sensor: query.sensor, measurements: [query.until, query.since].map {
                .init(timestamp: $0, data: "0A", rssi: nil)
            })
        }
        if calls == 2 {
            let times = stride(from: query.until, through: query.until - 300, by: -60)
            return .init(sensor: query.sensor, measurements: times.map {
                .init(timestamp: $0, data: "14", rssi: nil)
            })
        }
        while !failRemaining { try await Task.sleep(nanoseconds: 10_000_000) }
        throw CloudGraphError.http(status: 404, retryAfter: nil)
    }
}
