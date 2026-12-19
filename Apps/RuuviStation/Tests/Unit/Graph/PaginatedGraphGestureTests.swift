@testable import station
import Foundation
import RuuviCloud
import XCTest

@MainActor
final class PaginatedGraphGestureTests: XCTestCase {
    func testCompletedOverviewDoesNotReloadAtZoomOutLimitEvenAfterCacheEviction() async throws {
        let source = GestureHistorySource()
        let initial = expectation(description: "overview complete")
        let refreshed = expectation(description: "explicit refresh complete")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var starts = 0
        var completions = 0
        var began = false
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "gesture-test" },
            cache: CloudHistoryPageCache(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in },
                progress: { value in
                if value == 0 { starts += 1 }
                if value != nil { began = true }
                if value == nil && began {
                    began = false
                    completions += 1
                    if completions == 1 { initial.fulfill() }
                    if completions == 2 { refreshed.fulfill() }
                }
                }, failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1096 * 24, metrics: [.temperature], decode: { _, _ in [:] })
        await fulfillment(of: [initial], timeout: 3)
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        let requests = await source.requests
        let initialStarts = starts
        XCTAssertEqual(requests.count, 2, "Dense and sparse coverage should each be read once")
        for _ in 0..<5 {
            loader.setInteraction(active: true)
            loader.move(to: Double(timeline.since - 1)...Double(timeline.until + 1))
            loader.setInteraction(active: false)
            loader.move(to: timeline.range)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterGestures = await source.requests
        XCTAssertEqual(afterGestures.count, requests.count, "Zooming out at the limit must reuse the retained overview")
        XCTAssertEqual(starts, initialStarts, "A no-op gesture must not restart the loading indicator")
        XCTAssertEqual(loader.viewport?.timeline, timeline)
        loader.refresh()
        await fulfillment(of: [refreshed], timeout: 3)
        let afterRefresh = await source.requests
        XCTAssertGreaterThan(afterRefresh.count, afterGestures.count, "An explicit refresh must still read cloud history")
    }

    func testCompletedDetailDoesNotReloadForAnUnchangedHorizontalRange() async throws {
        let source = GestureHistorySource()
        let initial = expectation(description: "overview complete")
        let detail = expectation(description: "detail complete")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var began = false
        var completions = 0
        var starts = 0
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "gesture-test" },
            cache: CloudHistoryPageCache(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in },
                progress: { value in
                if value != nil { began = true }
                if value == 0 { starts += 1 }
                if value == nil && began {
                    began = false; completions += 1
                    if completions == 1 { initial.fulfill() }
                    if completions == 2 { detail.fulfill() }
                }
                }, failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 24, metrics: [.temperature], decode: { _, _ in [:] })
        await fulfillment(of: [initial], timeout: 3)
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        let range = Double(timeline.until - 7200)...Double(timeline.until - 3600)
        loader.move(to: range)
        await fulfillment(of: [detail], timeout: 3)
        let before = await source.requests.count
        let previousStarts = starts
        loader.setInteraction(active: true)
        loader.move(to: range)
        loader.setInteraction(active: false)
        try await Task.sleep(nanoseconds: 400_000_000)
        let after = await source.requests.count
        XCTAssertEqual(after, before, "A Y-only or clamped gesture must not reload the same detail")
        XCTAssertEqual(starts, previousStarts)
        loader.move(to: timeline.range)
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterZoomOut = await source.requests.count
        XCTAssertEqual(afterZoomOut, before, "Returning from detail must reuse the completed overview")
        XCTAssertNil(loader.viewport?.detail)
    }

    func testUnchangedOverviewContinuesItsInFlightPageThroughAGesture() async throws {
        let paused = expectation(description: "sparse request started")
        let finished = expectation(description: "resumed overview complete")
        let source = GestureHistorySource(blockSecondRequest: { paused.fulfill() })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var began = false
        var completed = false
        let loader = PaginatedCloudGraphLoader(
            load: { try await source.load($0) }, scope: { "gesture-test" },
            cache: CloudHistoryPageCache(directory: root),
            callbacks: .init(
                changed: { _, _ in },
                progress: { value in
                if value != nil { began = true }
                if value == nil && began && !completed { completed = true; finished.fulfill() }
                }, failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true }))
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1096 * 24, metrics: [.temperature], decode: { _, _ in [:] })
        await fulfillment(of: [paused], timeout: 3)
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        loader.setInteraction(active: true)
        loader.move(to: timeline.range)
        loader.setInteraction(active: false)
        await fulfillment(of: [finished], timeout: 3)
        let requests = await source.requests
        XCTAssertEqual(requests.count, 2, "An unchanged gesture must not cancel and reissue the sparse page")
        XCTAssertTrue(try XCTUnwrap(loader.viewport).isLoaded(timeline.range))
    }
}

private actor GestureHistorySource {
    private(set) var requests: [CloudHistoryPageQuery] = []
    private let blockSecondRequest: (() -> Void)?
    init(blockSecondRequest: (() -> Void)? = nil) { self.blockSecondRequest = blockSecondRequest }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        requests.append(query)
        if requests.count == 2, let blockSecondRequest {
            blockSecondRequest()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        return CloudHistoryPage(sensor: query.sensor, measurements: [])
    }
}
