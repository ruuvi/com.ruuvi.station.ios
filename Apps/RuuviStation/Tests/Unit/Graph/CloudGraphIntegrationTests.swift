@testable import station
@testable import RuuviCloud
@testable import RuuviLocal
import RuuviLocalization
import RuuviOntology
import RuuviService
import DGCharts
import UIKit
import XCTest

@MainActor
final class CloudGraphIntegrationTests: XCTestCase {
    func testThreeYearOverviewZoomPanAndShortDurationKeepTheSameTimelineAndBoundedData() async throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings,
                                                                  emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1095 * 24)
        let variants: [MeasurementDisplayVariant] = [.init(type: .temperature), .init(type: .humidity), .init(type: .pressure)]
        controller.createChartViews(from: variants)
        let initial = expectation(description: "three year overview rendered")
        let detail = expectation(description: "zoomed detail rendered")
        let pan = expectation(description: "panned detail rendered")
        let short = expectation(description: "one hour rendered")
        var requests: [CloudGraphQuery] = []
        var displays = 0
        var renderTimes: [Double] = []
        let loader = CloudGraphLoader(load: { query in
            requests.append(query)
            return try Self.response(query)
        }, changed: { viewport, preserving in
            let began = CACurrentMediaTime()
            let models = variants.compactMap { CloudGraphAdapter.model(viewport: viewport, variant: $0, settings: settings) }
            controller.setChartViewData(from: models, settings: settings, preservingViewport: preserving)
            controller.view.layoutIfNeeded()
            let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
            for chart in charts {
                let renderer = UIGraphicsImageRenderer(size: chart.bounds.size)
                _ = renderer.image { _ in chart.draw(chart.bounds) }
            }
            renderTimes.append((CACurrentMediaTime() - began) * 1000)
            XCTAssertEqual(charts.count, 3)
            for model in models { XCTAssertLessThanOrEqual(model.chartData?.entryCount ?? 0, 3000) }
            displays += 1
            switch displays {
            case 1: initial.fulfill()
            case 2: detail.fulfill()
            case 3: pan.fulfill()
            case 4: short.fulfill()
            default: XCTFail("Unexpected repeated data replacement")
            }
        }, failed: { error, _ in XCTFail("Synthetic graph failed: \(error)") }, isVisible: { true })
        defer { loader.stop(clear: true) }
        output.loader = loader
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1095 * 24)
        await fulfillment(of: [initial], timeout: 10)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].until - requests[0].since, 1095 * 86400)
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        let start = Double(timeline.until - 86400)
        loader.setInteraction(active: true)
        for index in 0..<100 { loader.move(to: (start - Double(index))...(start + 3600 - Double(index))) }
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(requests.count, 1, "No network request while the gesture is active")
        loader.setInteraction(active: false)
        await fulfillment(of: [detail], timeout: 10)
        XCTAssertEqual(requests.count, 2, "All plots share one settled detail request")
        XCTAssertEqual(loader.viewport?.timeline, timeline)
        loader.move(to: (start - 7200)...(start - 3600))
        await fulfillment(of: [pan], timeout: 10)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(loader.viewport?.timeline, timeline)
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1)
        await fulfillment(of: [short], timeout: 10)
        XCTAssertEqual(requests.last!.until - requests.last!.since, 3600)
        XCTAssertNil(loader.viewport?.detail)
        print("Synthetic simulator graph model/layout/draw milliseconds: \(renderTimes)")
    }

    func testCoalescedZeroTouchPanMovesTheViewportAndNotifiesDetailLoading() throws {
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        chart.data = LineChartData(dataSet: LineChartDataSet(entries: [
            ChartDataEntry(x: 0, y: 1), ChartDataEntry(x: 1000, y: 2),
        ]))
        chart.notifyDataSetChanged()
        chart.layoutIfNeeded()
        chart.zoom(scaleX: 4, scaleY: 1, x: 0, y: 0)
        let installedPan = try XCTUnwrap(chart.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
        XCTAssertEqual(installedPan.allowedScrollTypesMask, .all)
        let delegate = GraphPanDelegate()
        chart.chartDelegate = delegate
        let pan = CoalescedGraphPan()
        let handler = NSSelectorFromString("graphGestureChanged:")
        let original = chart.viewPortHandler.touchMatrix
        pan.testState = .began
        pan.testTranslation = CGPoint(x: -40, y: 0)
        chart.perform(handler, with: pan)
        XCTAssertEqual(chart.viewPortHandler.touchMatrix.tx, original.tx - 40, accuracy: 0.001)
        pan.testState = .ended
        pan.testTranslation = CGPoint(x: -90, y: 0)
        chart.perform(handler, with: pan)
        XCTAssertEqual(chart.viewPortHandler.touchMatrix.tx, original.tx - 90, accuracy: 0.001)
        XCTAssertEqual(delegate.translations, 2)
        XCTAssertEqual(chart.viewPortHandler.touchMatrix.a, original.a)

        // An ordinary touch pan is still handled only by DGCharts.
        pan.testTouches = 1
        pan.testState = .began
        pan.testTranslation = CGPoint(x: -200, y: 0)
        chart.perform(handler, with: pan)
        XCTAssertEqual(delegate.translations, 2)
        pan.testState = .ended
        chart.perform(handler, with: pan)
        XCTAssertEqual(delegate.translations, 2)
    }

    /// Explicit, reserved-Test-only check. No credentials or sensor IDs enter logs
    /// or the repository; normal test runs skip it.
    func testLiveTestBackendOverviewZoomPanAndRecentDetail() async throws {
        guard let path = ProcessInfo.processInfo.environment["RUUVI_GRAPH_LIVE_CONFIG"] else {
            throw XCTSkip("Live Test configuration not supplied")
        }
        let config = try JSONDecoder().decode(LiveGraphConfig.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard config.synthetic, config.base == "https://testnet.ruuvi.com" else {
            return XCTFail("Live graph check requires a synthetic Test fixture")
        }
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings,
                                                                  emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let variants: [MeasurementDisplayVariant] = [.init(type: .temperature), .init(type: .humidity), .init(type: .pressure)]
        controller.createChartViews(from: variants)
        let phases = ["overview", "old-two-days", "old-hour", "old-pan-hour", "recent-hour"]
        let finished = phases.map { expectation(description: $0) }
        var displays = 0
        var resolutions: [Int64] = []
        var counts: [Int] = []
        let loader = CloudGraphLoader(load: { query in
            let started = ProcessInfo.processInfo.systemUptime
            let response = try await CloudGraphTransport.load(query, baseURL: URL(string: config.base)!, authorization: config.token)
            print("LIVE_GRAPH download_decode_ms=\((ProcessInfo.processInfo.systemUptime - started) * 1000)")
            return response
        }, changed: { viewport, preserving in
            guard displays < phases.count else { return XCTFail("Unexpected repeated live display") }
            let started = ProcessInfo.processInfo.systemUptime
            let models = variants.compactMap { CloudGraphAdapter.model(viewport: viewport, variant: $0, settings: settings) }
            controller.setChartViewData(from: models, settings: settings, preservingViewport: preserving)
            controller.view.layoutIfNeeded()
            let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
            for chart in charts {
                _ = UIGraphicsImageRenderer(size: chart.bounds.size).image { _ in chart.draw(chart.bounds) }
            }
            let series = viewport.detail ?? viewport.overview
            resolutions.append(series.resolutionSeconds)
            counts.append(series.points.count)
            XCTAssertEqual(charts.count, 3)
            for model in models { XCTAssertLessThanOrEqual(model.chartData?.entryCount ?? 0, 3000) }
            print("LIVE_GRAPH phase=\(phases[displays]) resolution=\(series.resolutionSeconds) buckets=\(series.points.count) render_ms=\((ProcessInfo.processInfo.systemUptime - started) * 1000)")
            finished[displays].fulfill()
            displays += 1
        }, failed: { _, _ in XCTFail("Live graph request failed") }, isVisible: { true })
        output.loader = loader
        defer { loader.stop(clear: true) }
        loader.start(sensor: config.sensor, hours: 1096 * 24, metrics: [.temperature, .humidity, .pressure])
        await fulfillment(of: [finished[0]], timeout: 40)
        let day: Int64 = 86400
        let ranges = [
            (config.now - 731 * day, config.now - 729 * day),
            (config.now - 730 * day, config.now - 730 * day + 3600),
            (config.now - 730 * day + 3600, config.now - 730 * day + 7200),
            (config.now - 3600, config.now),
        ]
        for (index, range) in ranges.enumerated() {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            loader.setInteraction(active: true)
            loader.move(to: Double(range.0)...Double(range.1))
            loader.setInteraction(active: false)
            await fulfillment(of: [finished[index + 1]], timeout: 40)
        }
        XCTAssertEqual(resolutions.count, 5)
        XCTAssertEqual(counts.count, 5)
        guard resolutions.count == 5, counts.count == 5 else { return }
        XCTAssertGreaterThan(resolutions[0], resolutions[1])
        XCTAssertGreaterThan(resolutions[1], resolutions[2])
        XCTAssertEqual(resolutions[2], 60)
        XCTAssertEqual(resolutions[3], 60)
        XCTAssertGreaterThanOrEqual(counts[1], 190)
        XCTAssertEqual(counts[2], 5)
        XCTAssertEqual(counts[3], 5)
        XCTAssertEqual(counts[4], 61)
    }

    func testStoppedAndReplacedRequestsCannotPublishEvenIfTransportIgnoresCancellation() async throws {
        let source = ControlledGraphSource()
        let began = expectation(description: "initial request")
        let updated = expectation(description: "new sensor")
        source.started = { _ in began.fulfill() }
        var sensors: [String] = []
        let loader = CloudGraphLoader(load: { try await source.load($0) }, changed: { viewport, _ in
            sensors.append(viewport.overview.sensor)
            updated.fulfill()
        }, failed: { _, _ in XCTFail("Cancelled request reported as failure") }, isVisible: { true })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 24)
        await fulfillment(of: [began], timeout: 2)
        let next = expectation(description: "replacement request")
        source.started = { _ in next.fulfill() }
        loader.start(sensor: "11:22:33:44:55:66", hours: 24)
        await fulfillment(of: [next], timeout: 2)
        try source.finish(1)
        await fulfillment(of: [updated], timeout: 2)
        try source.finish(0)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sensors, ["11:22:33:44:55:66"])
    }

    func testLongAxisHasBoundedLabelsAndDetailPreservesZoomMatrix() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings,
                                                                  emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.loadViewIfNeeded()
        controller.view.frame = window.bounds
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.createChartViews(from: [variant])
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 1_600_000_000,
                                       until: 1_600_000_000 + 1095 * 86400)
        var viewport = CloudGraphViewport(overview: try XCTUnwrap(Self.response(query).series.first))
        let model = try XCTUnwrap(CloudGraphAdapter.model(viewport: viewport, variant: variant, settings: settings))
        controller.setChartViewData(from: [model], settings: settings, preservingViewport: false)
        controller.view.layoutIfNeeded()
        let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
        let chart = try XCTUnwrap(charts.first)
        chart.xAxisRenderer.computeAxis(min: Double(query.since), max: Double(query.until), inverted: false)
        XCTAssertLessThanOrEqual(chart.xAxis.entries.count, 14)
        chart.zoom(scaleX: 1095, scaleY: 1, x: 200, y: 120)
        let matrix = chart.viewPortHandler.touchMatrix
        let request = try XCTUnwrap(viewport.move(to: Double(query.since + 1000)...Double(query.since + 4600)))
        let detailQuery = try CloudGraphQuery(sensors: query.sensors, since: request.window.since, until: request.window.until)
        XCTAssertTrue(viewport.accept(try XCTUnwrap(Self.response(detailQuery).series.first), for: request))
        let detail = try XCTUnwrap(CloudGraphAdapter.model(viewport: viewport, variant: variant, settings: settings))
        controller.setChartViewData(from: [detail], settings: settings, preservingViewport: true)
        XCTAssertEqual(chart.viewPortHandler.touchMatrix, matrix)
        XCTAssertEqual(chart.xAxis.axisMinimum, Double(query.since))
        XCTAssertEqual(chart.xAxis.axisMaximum, Double(query.until))
    }

    func testOnlySelectedMetricsLoadAndHistoricalWindowsAreNotPolled() async throws {
        let overview = expectation(description: "overview")
        let detail = expectation(description: "detail")
        var requests: [CloudGraphQuery] = []
        var displays = 0
        let loader = CloudGraphLoader(load: { query in
            requests.append(query)
            return try Self.response(query)
        }, changed: { _, _ in
            displays += 1
            if displays == 1 { overview.fulfill() }
            if displays == 2 { detail.fulfill() }
        }, failed: { error, _ in XCTFail("Unexpected error: \(error)") }, isVisible: { true })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 24, metrics: [.temperature, .temperature])
        await fulfillment(of: [overview], timeout: 2)
        XCTAssertEqual(requests.first?.metrics, [.temperature])
        let since = Double(try XCTUnwrap(requests.first).since)
        loader.setInteraction(active: true)
        loader.move(to: (since + 60)...(since + 3600))
        loader.setInteraction(active: false)
        await fulfillment(of: [detail], timeout: 2)
        loader.setInteraction(active: true)
        loader.setInteraction(active: false)
        loader.refresh()
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(requests.count, 2, "Unchanged gestures and old windows must not cause fresh reads")
    }

    func testUnauthorizedRefreshClearsTheRetainedOverviewAndDetail() async throws {
        let overview = expectation(description: "overview")
        let rejected = expectation(description: "access removed")
        var requests = 0
        let loader = CloudGraphLoader(load: { query in
            requests += 1
            if requests > 1 { throw CloudGraphError.unauthorized }
            return try Self.response(query)
        }, changed: { _, _ in overview.fulfill() }, failed: { _, lostAccess in
            XCTAssertTrue(lostAccess)
            rejected.fulfill()
        }, isVisible: { true })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 24)
        await fulfillment(of: [overview], timeout: 2)
        loader.refresh()
        await fulfillment(of: [rejected], timeout: 2)
        XCTAssertNil(loader.viewport)
    }

    func testRetryAfterDelaysManualRefreshWithoutStartingParallelRequests() async throws {
        let rejected = expectation(description: "server busy")
        let recovered = expectation(description: "retry completed")
        var requests = 0
        var failureTime = 0.0
        let loader = CloudGraphLoader(load: { query in
            requests += 1
            if requests == 1 {
                failureTime = CACurrentMediaTime()
                throw CloudGraphError.http(status: 429, retryAfter: 0.4)
            }
            XCTAssertGreaterThanOrEqual(CACurrentMediaTime() - failureTime, 0.35)
            return try Self.response(query)
        }, changed: { _, _ in recovered.fulfill() }, failed: { _, lostAccess in
            XCTAssertFalse(lostAccess)
            rejected.fulfill()
        }, isVisible: { true })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 24)
        await fulfillment(of: [rejected], timeout: 2)
        loader.refresh()
        loader.refresh()
        await fulfillment(of: [recovered], timeout: 3)
        XCTAssertEqual(requests, 2)
    }

    fileprivate static func response(_ query: CloudGraphQuery) throws -> CloudGraphResponse {
        let resolution = max(1, (query.until - query.since) / 1000)
        let points = (0..<1000).map { index -> [String: Any] in
            let metrics = ["temperature": 20.0, "humidity": 40.0, "pressure": 100000.0].filter {
                query.metrics.map(\.rawValue).contains($0.key)
            }.mapValues { base in
                ["mean": base + sin(Double(index) / 20), "min": base - 1, "max": base + 1, "count": 5]
            }
            return ["timestamp": query.since + Int64(index) * resolution, "metrics": metrics]
        }
        let data = try JSONSerialization.data(withJSONObject: ["series": [[
            "sensor": query.sensors[0], "name": "Synthetic", "since": query.since, "until": query.until,
            "resolutionSeconds": resolution, "offsetTemperature": 0, "offsetHumidity": 0, "offsetPressure": 0,
            "points": points,
        ],], "maxPoints": 1500, "targetPoints": 1000,])
        let response = try JSONDecoder().decode(CloudGraphResponse.self, from: data)
        try query.validate(response)
        return response
    }

    private static func descendants<T: UIView>(_ root: UIView) -> [T] {
        root.subviews.flatMap { view in (view as? T).map { [$0] } ?? descendants(view) }
    }
}

extension CloudGraphIntegrationTests {
    func testPaginatedHistoryShowsEmptyTimelineThenPagesAndKeepsZoom() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let variants: [MeasurementDisplayVariant] = [.init(type: .temperature), .init(type: .humidity), .init(type: .pressure)]
        controller.createChartViews(from: variants)
        let now = Int64(Date().timeIntervalSince1970)
        let old = now - 730 * 86400
        let times = [now - 60, now - 120, old, old + 900, old + 1800, old + 2700]
        let finished = expectation(description: "progressive overview completed")
        let zoomed = expectation(description: "cached detail completed")
        var isLoading = false
        var didShowPartial = false
        var didFinish = false
        var didZoom = false
        var displays = 0
        var rejectedPage = false
        let loader = PaginatedCloudGraphLoader(load: { request in
            if request.mode == .sparse && !rejectedPage {
                rejectedPage = true
                throw CloudGraphError.http(status: 500, retryAfter: nil)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
            let rows = times.filter { request.since <= $0 && $0 <= request.until }.sorted(by: >).prefix(2)
                .map { CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: -60) }
            return CloudHistoryPage(sensor: request.sensor, measurements: rows)
        }, scope: { "synthetic-graph-test" }, cache: CloudHistoryPageCache(directory: root), changed: { viewport, preserving in
            let models = variants.compactMap {
                CloudGraphAdapter.model(viewport: viewport, variant: $0, settings: settings, includeEmpty: true)
            }
            controller.setChartViewData(from: models, settings: settings, preservingViewport: preserving)
            controller.setHasChartData(true)
            controller.view.layoutIfNeeded()
            let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
            XCTAssertEqual(charts.count, 3)
            for chart in charts {
                _ = UIGraphicsImageRenderer(size: chart.bounds.size).image { _ in chart.draw(chart.bounds) }
                XCTAssertTrue(chart.xAxis.axisMinimum.isFinite)
                XCTAssertTrue(chart.xAxis.axisMaximum.isFinite)
                XCTAssertEqual(chart.xAxis.axisMaximum - chart.xAxis.axisMinimum, 1096 * 86400, accuracy: 2)
                XCTAssertLessThanOrEqual(chart.xAxis.entries.count, 8)
                XCTAssertLessThanOrEqual(chart.data?.entryCount ?? 0, 2002)
            }
            if displays == 0 { XCTAssertTrue(charts.allSatisfy { $0.data?.entryCount == 0 }) }
            if isLoading && !viewport.overview.samples(.temperature).isEmpty { didShowPartial = true }
            if !isLoading && !viewport.overview.samples(.temperature).isEmpty && !didFinish {
                didFinish = true; finished.fulfill()
            }
            if !isLoading && viewport.detail != nil && !didZoom { didZoom = true; zoomed.fulfill() }
            displays += 1
        }, progress: { isLoading = $0 != nil }, failed: { error, _ in XCTFail("Synthetic pagination failed: \(error)") }, isVisible: { true })
        defer { loader.stop(clear: true) }
        output.paginatedLoader = loader
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1096 * 24, metrics: [.temperature, .humidity, .pressure],
                     decode: { _, _ in [.temperature: 22, .humidity: 50, .pressure: 101000] })
        XCTAssertEqual(displays, 1, "Timeline must display synchronously before downloading")
        await fulfillment(of: [finished], timeout: 10)
        XCTAssertTrue(didShowPartial)
        XCTAssertTrue(rejectedPage)
        output.paginatedLoader = nil
        let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
        for chart in charts { chart.zoom(scaleX: 8, scaleY: 2, x: 0, y: 0) }
        let matrices = charts.map { $0.viewPortHandler.touchMatrix }
        loader.move(to: Double(old)...Double(old + 3600))
        await fulfillment(of: [zoomed], timeout: 10)
        XCTAssertEqual(charts.map { $0.viewPortHandler.touchMatrix }, matrices)
        XCTAssertEqual(Double(loader.viewport?.timeline.until ?? 0), Double(now), accuracy: 2)
    }

    func testUnloadedCachedIslandsHaveNoConnectingLineOrCompleteStatistics() throws {
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 100, until: 200,
                                        metrics: [.temperature])
        var summary = CloudHistorySummary(query: query)
        summary.add(timestamp: 110, values: [.temperature: 20])
        summary.add(timestamp: 190, values: [.temperature: 25])
        var series = summary.series
        series.loadedRanges = [100...120, 180...200]
        let viewport = CloudGraphViewport(overview: series)
        let settings = RuuviLocalSettingsUserDefaults()
        let model = try XCTUnwrap(CloudGraphAdapter.model(viewport: viewport, variant: .init(type: .temperature), settings: settings))
        XCTAssertEqual(model.chartData?.dataSets.count, 2)
        XCTAssertNil(viewport.statistics(.temperature, in: 100...200))
        XCTAssertEqual(viewport.statistics(.temperature, in: 100...120)?.mean, 20)
        for case let dataSet as LineChartDataSet in model.chartData?.dataSets ?? [] {
            XCTAssertEqual(dataSet.circleRadius, 0.8)
        }
    }

}

@MainActor
private final class ControlledGraphSource {
    var started: ((CloudGraphQuery) -> Void)?
    var requests: [(CloudGraphQuery, CheckedContinuation<CloudGraphResponse, Error>)] = []
    func load(_ query: CloudGraphQuery) async throws -> CloudGraphResponse {
        try await withCheckedThrowingContinuation { continuation in
            requests.append((query, continuation))
            started?(query)
        }
    }
    func finish(_ index: Int) throws {
        let (query, continuation) = requests[index]
        continuation.resume(returning: try CloudGraphIntegrationTests.response(query))
    }
}

private final class GraphTestOutput: CardsGraphViewOutput {
    weak var loader: CloudGraphLoader?
    weak var paginatedLoader: PaginatedCloudGraphLoader?
    func viewDidChangeGraphViewport(_ range: ClosedRange<Double>) { loader?.move(to: range); paginatedLoader?.move(to: range) }
    func viewDidChangeGraphInteraction(active: Bool) { loader?.setInteraction(active: active); paginatedLoader?.setInteraction(active: active) }
    func viewDidLoad() { }
    func viewWillAppear() { }
    func viewDidTransition() { }
    func viewDidStartScrolling() { }
    func viewDidEndScrolling() { }
    func viewDidTriggerSync(for snapshot: RuuviTagCardSnapshot?) { }
    func viewDidStartSync(for snapshot: RuuviTagCardSnapshot?) { }
    func viewDidTriggerDoNotShowSyncDialog() { }
    func viewDidAskGraphLongPressTutorialDialog() { }
    func viewDidTriggerDoNotShowGraphLongPressTutorialDialog() { }
    func viewDidTriggerStopSync(for snapshot: RuuviTagCardSnapshot?) { }
    func viewDidTriggerClear(for snapshot: RuuviTagCardSnapshot?) { }
    func viewDidConfirmToClear(for snapshot: RuuviTagCardSnapshot?) { }
    func viewDidConfirmAbortSync(source: GraphHistoryAbortSyncSource) { }
    func viewDidTapOnExportCSV() { }
    func viewDidTapOnExportXLSX() { }
    func viewDidSelectChartHistoryLength(hours: Int) { }
    func viewDidSelectAllChartHistory() { }
    func viewDidSelectLongerHistory() { }
    func viewDidSelectTriggerChartStat(show: Bool) { }
    func viewDidSelectChartsPerScreen(_ count: Int) { }
}

private final class CoalescedGraphPan: UIPanGestureRecognizer {
    var testState: UIGestureRecognizer.State = .possible
    var testTouches = 0
    var testTranslation = CGPoint.zero
    var testVelocity = CGPoint.zero
    override var state: UIGestureRecognizer.State { get { testState } set { testState = newValue } }
    override var numberOfTouches: Int { testTouches }
    override func translation(in view: UIView?) -> CGPoint { testTranslation }
    override func velocity(in view: UIView?) -> CGPoint { testVelocity }
}

private final class GraphPanDelegate: NSObject, CardsGraphInternalViewDelegate {
    var translations = 0
    func chartDidTranslate(_ chartView: CardsGraphInternalView) { translations += 1 }
    func chartValueDidSelect(_ chartView: CardsGraphInternalView, entry: ChartDataEntry, highlight: Highlight) { }
    func chartValueDidDeselect(_ chartView: CardsGraphInternalView) { }
    func chartDidSingleTap(_ chartView: CardsGraphInternalView, location: CGPoint) { }
    func chartMarkerInteractionDidBegin(_ chartView: CardsGraphInternalView) { }
    func chartMarkerInteractionDidEnd(_ chartView: CardsGraphInternalView) { }
}

private struct LiveGraphConfig: Decodable {
    let base: String
    let token: String
    let sensor: String
    let synthetic: Bool
    let now: Int64
}

extension CloudGraphIntegrationTests {
    func testTenDaysRemainsAPresetForLocalAndCloudHistory() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let previousHours = settings.chartDurationHours
        let previousShowAll = settings.chartShowAll
        defer {
            settings.chartDurationHours = previousHours
            settings.chartShowAll = previousShowAll
        }
        settings.chartDurationHours = 240
        settings.chartShowAll = false
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.loadViewIfNeeded()
        controller.setHistoryDurationPresets(enabled: true)
        controller.showChartAll = false
        controller.historyLengthInHours = 240
        for limit: Int? in [nil, 1096 * 24] {
            controller.setCloudHistoryLimit(hours: limit)
            let buttons: [UIButton] = Self.descendants(controller.view)
            let button = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-duration" })
            let actions = try XCTUnwrap(button.menu).children.compactMap { $0 as? UIAction }
            let tenDays = actions.filter { $0.title == RuuviLocalization.day10 }
            XCTAssertEqual(tenDays.count, 1)
            XCTAssertEqual(try XCTUnwrap(tenDays.first).state, UIMenuElement.State.on)
            XCTAssertEqual(button.accessibilityLabel, RuuviLocalization.day10)
        }
        controller.setCloudHistoryLimit(hours: 7 * 24)
        let buttons: [UIButton] = Self.descendants(controller.view)
        let button = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-duration" })
        XCTAssertFalse(button.menu?.children.compactMap { ($0 as? UIAction)?.title }.contains(RuuviLocalization.day10) ?? true)
    }

    func testCloudToBluetoothCardClampsDurationAndAxisThenRestoresCloudSelection() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let previousHours = settings.chartDurationHours
        let previousShowAll = settings.chartShowAll
        defer {
            settings.chartDurationHours = previousHours
            settings.chartShowAll = previousShowAll
        }
        settings.chartDurationHours = 1096 * 24
        settings.chartShowAll = false
        let controller = CardsGraphViewController(output: GraphTestOutput(), settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.createChartViews(from: [variant])
        let now = Date().timeIntervalSince1970
        func render(cloud: Bool) {
            let model = RuuviGraphViewDataModel(upperAlertValue: nil, variant: variant,
                chartData: LineChartData(dataSet: LineChartDataSet(entries: [
                    ChartDataEntry(x: now - 3600, y: 20), ChartDataEntry(x: now, y: 21)
                ])), lowerAlertValue: nil)
            if cloud { model.timelineRange = (now - Double(1096 * 86400))...now }
            controller.setChartViewData(from: [model], settings: settings)
            controller.view.layoutIfNeeded()
        }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        render(cloud: true)
        XCTAssertEqual(controller.historyLengthInHours, 1096 * 24)
        controller.setCloudHistoryLimit(hours: nil)
        render(cloud: false)
        XCTAssertEqual(controller.historyLengthInHours, 240)
        let buttons: [UIButton] = Self.descendants(controller.view)
        let selection = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-duration" })
        XCTAssertEqual(selection.accessibilityLabel, RuuviLocalization.day10)
        let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
        XCTAssertFalse(charts.isEmpty)
        for chart in charts {
            XCTAssertEqual(chart.xAxis.axisMaximum - chart.xAxis.axisMinimum, 10 * 86400, accuracy: 1)
        }
        XCTAssertEqual(settings.chartDurationHours, 1096 * 24, "Browsing a local sensor must not overwrite the cloud preference")
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        render(cloud: true)
        XCTAssertEqual(controller.historyLengthInHours, 1096 * 24)
        for chart in charts {
            XCTAssertEqual(chart.xAxis.axisMaximum - chart.xAxis.axisMinimum, Double(1096 * 86400), accuracy: 1)
        }
        settings.chartDurationHours = 6
        controller.setCloudHistoryLimit(hours: nil)
        render(cloud: false)
        XCTAssertEqual(controller.historyLengthInHours, 6, "Shorter selected periods must stay unchanged")
        for chart in charts {
            XCTAssertEqual(chart.xAxis.axisMaximum - chart.xAxis.axisMinimum, 6 * 3600, accuracy: 1)
        }
    }

    func testExportIndicatorIsScreenOwnedPersistentAndDoesNotMoveLocalOrCloudGraphs() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.createChartViews(from: [variant])
        let now = Date().timeIntervalSince1970
        let model = RuuviGraphViewDataModel(upperAlertValue: nil, variant: variant,
            chartData: LineChartData(dataSet: LineChartDataSet(entries: [
                ChartDataEntry(x: now - 3600, y: 20), ChartDataEntry(x: now, y: 21)
            ])), lowerAlertValue: nil)
        for limit: Int? in [nil, 1096 * 24] {
            controller.setCloudHistoryLimit(hours: limit)
            model.timelineRange = limit.map { (now - Double($0 * 3600))...now }
            controller.setChartViewData(from: [model], settings: settings)
            controller.view.layoutIfNeeded()
            let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
            let chart = try XCTUnwrap(charts.first)
            let frame = chart.frame
            let data = chart.data
            controller.setExportInProgress(true)
            controller.setExportInProgress(true)
            controller.setCloudHistoryProgress(0.5)
            controller.setCloudHistoryProgress(nil)
            controller.view.layoutIfNeeded()
            let status = controller.view.subviews.filter { $0.accessibilityIdentifier == "history-export-progress" }
            XCTAssertEqual(status.count, 1, "Repeated updates must not stack export indicators")
            XCTAssertTrue(status.first?.superview === controller.view)
            XCTAssertTrue(status.first?.window === window)
            let spinners: [UIActivityIndicatorView] = Self.descendants(try XCTUnwrap(status.first))
            XCTAssertTrue(try XCTUnwrap(spinners.first).isAnimating)
            XCTAssertEqual(status.first?.accessibilityLabel, RuuviLocalization.historyPreparingExport)
            XCTAssertEqual(chart.frame, frame)
            XCTAssertTrue(chart.data === data)
            let buttons: [UIButton] = Self.descendants(controller.view)
            let actions = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-actions" })
            XCTAssertFalse(actions.isEnabled)
            controller.setExportInProgress(false)
            controller.view.layoutIfNeeded()
            XCTAssertFalse(controller.view.subviews.contains { $0.accessibilityIdentifier == "history-export-progress" })
            XCTAssertTrue(actions.isEnabled)
            XCTAssertEqual(chart.frame, frame)
        }
    }

    func testEmptyHistoryWindowUsesExistingMessageOnlyAfterSuccessfulCompletion() async throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.setCloudHistoryLimit(hours: 240)
        controller.createChartViews(from: [variant])
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 100, until: 200, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        var series = sampler.series
        series.loadedRanges = [100...200]
        var viewport = CloudGraphViewport(overview: series)
        func render(_ viewport: CloudGraphViewport, empty: Bool) throws {
            let model = try XCTUnwrap(CloudGraphAdapter.model(viewport: viewport, variant: variant, settings: settings, includeEmpty: true))
            controller.setChartViewData(from: [model], settings: settings, preservingViewport: false)
            let isEmpty = CloudGraphAdapter.isEmptyHistoryWindow(viewport, metrics: [.temperature])
            XCTAssertEqual(isEmpty, empty)
            controller.setHasChartData(!isEmpty)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(controller.noDataLabel.alpha, empty ? 1 : 0)
        }
        viewport.historyLoading = true
        try render(viewport, empty: false)
        let labels: [RuuviHistoryStatisticsLabel] = Self.descendants(controller.view)
        let statistics = try XCTUnwrap(labels.first)
        XCTAssertEqual(statistics.alpha, 0, "Do not flash placeholders before the deferred statistics update")
        controller.updateLatestMeasurement([variant: nil], alertStates: [:], settings: settings)
        XCTAssertEqual(statistics.alpha, 0, "Latest-value callbacks must not restore initial dashes")
        XCTAssertFalse(statistics.isAccessibilityElement)
        viewport.historyLoading = false
        try render(viewport, empty: true)
        await Task.yield()
        XCTAssertEqual(controller.noDataLabel.alpha, 1, "Deferred chart updates must preserve the empty state")
        viewport.historyFailed = true
        try render(viewport, empty: false)
        viewport.historyFailed = false
        _ = viewport.move(to: 120...150)
        try render(viewport, empty: false)
        sampler.addPage([(150, [.temperature: 20])])
        series = sampler.series; series.loadedRanges = [100...200]
        try render(CloudGraphViewport(overview: series), empty: false)
        await Task.yield()
        XCTAssertEqual(statistics.alpha, 1, "Completed real readings restore the statistics")
        XCTAssertTrue(statistics.isAccessibilityElement)
    }

}


extension CloudGraphIntegrationTests {
    func testClearViewRemainsAvailableInCloudAndLocalGraphMenus() throws {
        let controller = CardsGraphViewController(output: GraphTestOutput(), settings: RuuviLocalSettingsUserDefaults())
        controller.loadViewIfNeeded()
        for limit: Int? in [nil, 1096 * 24] {
            controller.setCloudHistoryLimit(hours: limit)
            let buttons: [UIButton] = Self.descendants(controller.view)
            let menu = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-actions" }?.menu)
            XCTAssertEqual(menu.children.compactMap { ($0 as? UIAction)?.title }.filter { $0 == RuuviLocalization.clearView }.count, 1)
        }
    }

    func testHorizontalZoomAllowsVerticalScrollingThroughCharts() throws {
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        chart.data = LineChartData(dataSet: LineChartDataSet(entries: [ChartDataEntry(x: 0, y: 10), ChartDataEntry(x: 1000, y: 20)]))
        chart.notifyDataSetChanged(); chart.layoutIfNeeded()
        chart.zoom(scaleX: 8, scaleY: 1, x: 0, y: 0)
        let pan = CoalescedGraphPan()
        pan.testTouches = 1; pan.testVelocity = CGPoint(x: 10, y: -300)
        XCTAssertFalse(chart.gestureRecognizerShouldBegin(pan), "X-only zoom must leave vertical drags to the outer scroll view")
        XCTAssertEqual(chart.viewPortHandler.scaleX, 8, accuracy: 0.01)
    }

    func testProgressivePlotUpdatesKeepTheZoomAndPanMatrix() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let controller = CardsGraphViewController(output: GraphTestOutput(), settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.createChartViews(from: [variant])
        func model(_ count: Int) -> RuuviGraphViewDataModel {
            let entries = (0..<count).map { ChartDataEntry(x: Double($0) * 1000, y: Double($0 % 20)) }
            let model = RuuviGraphViewDataModel(upperAlertValue: nil, variant: variant,
                chartData: LineChartData(dataSet: LineChartDataSet(entries: entries)), lowerAlertValue: nil)
            model.timelineRange = 0...Double(1096 * 86400)
            return model
        }
        controller.setChartViewData(from: [model(100)], settings: settings)
        controller.view.layoutIfNeeded()
        let chart = try XCTUnwrap((Self.descendants(controller.view) as [CardsGraphInternalView]).first)
        chart.zoom(scaleX: 8, scaleY: 1, x: 80, y: 100)
        let before = chart.viewPortHandler.touchMatrix
        for count in [150, 200, 250] {
            controller.setChartViewData(from: [model(count)], settings: settings, preservingViewport: true)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(chart.viewPortHandler.touchMatrix.a, before.a, accuracy: 0.001)
            XCTAssertEqual(chart.viewPortHandler.touchMatrix.tx, before.tx, accuracy: 0.1)
        }
    }
}

extension CloudGraphIntegrationTests {
    func testTenDayCachedGraphMaximumZoomPanAndZoomOutDoNotDownloadAgain() async throws {
        try await cachedGraphJourney(days: 10, spacing: 60)
    }

    func testThreeYearCachedGraphMaximumZoomPanAndZoomOutDoNotDownloadAgain() async throws {
        try await cachedGraphJourney(days: 1096, spacing: 3600)
    }

    private func cachedGraphJourney(days: Int, spacing: Int64) async throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let variants: [MeasurementDisplayVariant] = [.init(type: .temperature), .init(type: .humidity), .init(type: .pressure)]
        controller.createChartViews(from: variants)
        let source = TenDayZoomHistorySource(spacing: spacing)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var downloadUpdates = 0
        let loader = PaginatedCloudGraphLoader(load: { await source.load($0) }, scope: { "ten-day-zoom" },
            cache: CloudHistoryPageCache(directory: root), changed: { viewport, preserving in
                let models = variants.compactMap { CloudGraphAdapter.model(viewport: viewport, variant: $0, settings: settings) }
                controller.setChartViewData(from: models, settings: settings, preservingViewport: preserving)
                controller.view.layoutIfNeeded()
            }, progress: { if $0 != nil { downloadUpdates += 1 } },
            failed: { _, _ in XCTFail("Synthetic history failed") }, isVisible: { true }, clock: { now })
        defer { loader.stop(clear: true) }
        output.paginatedLoader = loader
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: days * 24, metrics: [.temperature, .humidity, .pressure],
            decode: { row, _ in [.temperature: 20 + Double(row.timestamp % 60), .humidity: 50, .pressure: 101_325] })
        func settled() async throws {
            for _ in 0..<500 {
                if loader.viewport?.historyLoading == false && loader.viewport?.pending == nil { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("Synthetic zoom did not settle")
        }
        try await settled()
        let originalCalls = await source.calls
        let originalProgress = downloadUpdates
        XCTAssertGreaterThan(originalCalls, 2, "Exercise real multi-page coverage")
        let timeline = try XCTUnwrap(loader.viewport?.timeline)
        let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
        XCTAssertEqual(charts.count, 3)
        let chart = try XCTUnwrap(charts.first)
        for offset in [4 * 86400 + 30, 4 * 86400 + 90, 4 * 86400 + 600] {
            loader.setInteraction(active: true)
            for chart in charts {
                let scale = Double(timeline.until - timeline.since) / 60
                let translation = -Double(offset) / Double(timeline.until - timeline.since)
                    * chart.viewPortHandler.contentWidth * scale
                chart.viewPortHandler.refresh(newMatrix: .init(a: scale, b: 0, c: 0, d: 1, tx: translation, ty: 0),
                                              chart: chart, invalidate: false)
            }
            loader.move(to: chart.lowestVisibleX...chart.highestVisibleX)
            loader.setInteraction(active: false)
            try await settled()
            XCTAssertEqual(chart.highestVisibleX - chart.lowestVisibleX, 60, accuracy: 0.001)
            XCTAssertFalse(try XCTUnwrap(loader.viewport).segments(.temperature).isEmpty)
        }
        for _ in 0..<3 {
            loader.setInteraction(active: true)
            for chart in charts { chart.fitScreen() }
            loader.move(to: chart.lowestVisibleX...chart.highestVisibleX)
            loader.setInteraction(active: false)
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertFalse(try XCTUnwrap(loader.viewport).isZoomed)
            XCTAssertNil(loader.viewport?.pending)
        }
        let calls = await source.calls
        XCTAssertEqual(calls, originalCalls, "Cached pan/zoom and the zoom-out limit must make no cloud request")
        XCTAssertEqual(downloadUpdates, originalProgress, "Cache-only refinement must not display cloud download progress")
    }
}

private actor TenDayZoomHistorySource {
    private(set) var calls = 0
    let spacing: Int64
    init(spacing: Int64) { self.spacing = spacing }
    func load(_ query: CloudHistoryPageQuery) -> CloudHistoryPage {
        calls += 1
        let latest = query.until / spacing * spacing
        let times = stride(from: latest, through: query.since, by: -Int(spacing)).prefix(CloudHistoryPageQuery.pageSize)
        return CloudHistoryPage(sensor: query.sensor, measurements: times.map {
            CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: nil)
        })
    }
}


extension CloudGraphIntegrationTests {
    func testMinuteLabelsRemainVisibleBetweenCalendarBoundaries() {
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 400, height: 260))
        let renderer = CustomXAxisRenderer(from: 0, viewPortHandler: chart.viewPortHandler,
                                          axis: chart.xAxis, transformer: chart.getTransformer(forAxis: .left))
        for step in 0..<120 {
            let start = 1743292800.0 + Double(step)
            renderer.computeAxisValues(min: start, max: start + 45)
            XCTAssertFalse(chart.xAxis.entries.isEmpty)
        }
    }

    func testHourlyLabelsStayVisibleAndKeepSpacingThroughoutPans() {
        for name in ["UTC", "Europe/Helsinki", "Asia/Dhaka", "Asia/Kathmandu", "America/New_York"] {
            let chart = CardsGraphInternalView(frame: CGRect(x: 0,y: 0,width: 400,height: 260))
            chart.viewPortHandler.setChartDimens(width: 400,height: 260)
            chart.xAxis.labelCount = 4
            let renderer = CustomXAxisRenderer(from: 0,viewPortHandler: chart.viewPortHandler,axis: chart.xAxis,transformer: chart.getTransformer(forAxis: .left))
            renderer.calendar.timeZone = TimeZone(identifier: name)!
            var spacing: Double?
            for step in 0..<100 {
                let start = 1743292800.0 + Double(step)*30
                renderer.computeAxisValues(min: start,max: start+9000)
                let ticks = chart.xAxis.entries
                XCTAssertGreaterThanOrEqual(ticks.count,2,"No visible labels in \(name)")
                if ticks.count >= 2 {
                    let interval = ticks[1]-ticks[0]
                    if let spacing { XCTAssertEqual(interval,spacing,accuracy: 0.001) }
                    spacing = interval
                }
            }
        }
    }
}


extension CloudGraphIntegrationTests {
    func testHistoryYAxisRetainsStatisticsAndAnimatesSettledChangesWithoutMovingTime() async throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let controller = CardsGraphViewController(output: GraphTestOutput(), settings: settings)
        controller.measurementService = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let variant = MeasurementDisplayVariant(type: .temperature)
        controller.createChartViews(from: [variant])
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let end = Date().timeIntervalSince1970
        let timeline = (end - 1096 * 86400)...end
        func render(_ limits: ClosedRange<Double>?, preserving: Bool = true) {
            let model = RuuviGraphViewDataModel(upperAlertValue: nil, variant: variant,
                chartData: LineChartData(dataSet: LineChartDataSet(entries: [
                    ChartDataEntry(x: end - 3600, y: 19), ChartDataEntry(x: end, y: 21)
                ])), lowerAlertValue: nil)
            model.timelineRange = timeline
            model.summaryStatistics = { _ in (limits?.lowerBound, limits?.upperBound, nil) }
            controller.setChartViewData(from: [model], settings: settings, preservingViewport: preserving)
            controller.view.layoutIfNeeded()
        }
        render(-20...100, preserving: false)
        let charts: [CardsGraphInternalView] = Self.descendants(controller.view)
        let chart = try XCTUnwrap(charts.first)
        chart.zoom(scaleX: 100, scaleY: 1, x: 100, y: 100)
        let matrix = chart.viewPortHandler.touchMatrix
        render(nil)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, -21, accuracy: 0.001)
        XCTAssertEqual(chart.leftAxis.axisMaximum, 101, accuracy: 0.001)
        XCTAssertEqual(chart.viewPortHandler.touchMatrix, matrix)

        let pan = CoalescedGraphPan()
        pan.testTouches = 1
        pan.testState = .began
        chart.perform(NSSelectorFromString("graphGestureChanged:"), with: pan)
        render(19...21)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, -21, accuracy: 0.001)
        pan.testState = .ended
        chart.perform(NSSelectorFromString("graphGestureChanged:"), with: pan)
        XCTAssertEqual(chart.leftAxis.axisMinimum, -21, accuracy: 0.001)
        var intermediate = false
        for _ in 0..<35 {
            try await Task.sleep(nanoseconds: 20_000_000)
            let minimum = chart.leftAxis.axisMinimum
            if minimum > -20 && minimum < 17 { intermediate = true }
            XCTAssertEqual(chart.viewPortHandler.touchMatrix, matrix)
        }
        XCTAssertTrue(intermediate, "The Y range must transition instead of snapping")
        XCTAssertEqual(chart.leftAxis.axisMinimum, 18, accuracy: 0.001)
        XCTAssertEqual(chart.leftAxis.axisMaximum, 22, accuracy: 0.001)
        render(19.1...21.1)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, 18, accuracy: 0.001)

        // A new gesture interrupts an adjustment at its current position.
        render(-50...120)
        try await Task.sleep(nanoseconds: 190_000_000)
        pan.testState = .began
        chart.perform(NSSelectorFromString("graphGestureChanged:"), with: pan)
        let heldMinimum = chart.leftAxis.axisMinimum
        let heldMaximum = chart.leftAxis.axisMaximum
        chart.zoom(scaleX: 1, scaleY: 2, x: 100, y: 100)
        pan.testState = .ended
        chart.perform(NSSelectorFromString("graphGestureChanged:"), with: pan)
        render(-100...200)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, heldMinimum, accuracy: 0.001)
        XCTAssertEqual(chart.leftAxis.axisMaximum, heldMaximum, accuracy: 0.001)
        XCTAssertEqual(chart.viewPortHandler.scaleY, 2, accuracy: 0.001)

        // A new selection discards old work and fits immediately.
        render(19...21, preserving: false)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, 18, accuracy: 0.001)
        XCTAssertEqual(chart.leftAxis.axisMaximum, 22, accuracy: 0.001)
        XCTAssertEqual(chart.viewPortHandler.scaleY, 1, accuracy: 0.001)
        render(-100...200)
        render(39...41, preserving: false)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(chart.leftAxis.axisMinimum, 38, accuracy: 0.001)
        XCTAssertEqual(chart.leftAxis.axisMaximum, 42, accuracy: 0.001)
    }
}


extension CloudGraphIntegrationTests {
    func testLiveSnapshotsPreserveDurationMenuUntilItsContentsChange() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let previousHours = settings.chartDurationHours
        let previousShowAll = settings.chartShowAll
        defer {
            settings.chartDurationHours = previousHours
            settings.chartShowAll = previousShowAll
        }
        settings.chartDurationHours = 240
        settings.chartShowAll = false
        let output = GraphTestOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.loadViewIfNeeded()
        controller.setHistoryDurationPresets(enabled: true)
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let buttons: [UIButton] = Self.descendants(controller.view)
        let button = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "history-duration" })
        let original = try XCTUnwrap(button.menu)
        for _ in 0..<10 {
            controller.setCloudHistoryLimit(hours: 1096 * 24)
            controller.setActiveSnapshot(nil)
            controller.setHistoryDurationPresets(enabled: true)
            controller.historyLengthInHours = 240
            controller.showChartAll = false
            XCTAssertTrue(button.menu === original, "Unchanged snapshots must retain the open menu and its scroll position")
        }
        controller.setCloudHistoryLimit(hours: 730 * 24)
        let reduced = try XCTUnwrap(button.menu)
        XCTAssertFalse(reduced === original, "A subscription change must refresh the available durations")
        XCTAssertEqual(reduced.children.count, original.children.count - 1)
        controller.setHistoryDurationPresets(enabled: false)
        let daily = try XCTUnwrap(button.menu)
        XCTAssertGreaterThan(daily.children.count, reduced.children.count)
        controller.setHistoryDurationPresets(enabled: true)
        controller.setCloudHistoryLimit(hours: nil)
        let local = try XCTUnwrap(button.menu)
        XCTAssertLessThan(local.children.count, reduced.children.count)
        XCTAssertEqual(controller.historyLengthInHours, 240)
        controller.setCloudHistoryLimit(hours: nil)
        XCTAssertTrue(button.menu === local)
        controller.showChartAll = true
        let all = try XCTUnwrap(button.menu)
        XCTAssertFalse(all === local)
        XCTAssertEqual((all.children.first as? UIAction)?.state, .on)
    }

    func testHistoryErrorsIncludeOnlySafeNumericDiagnosticsInDevelopment() {
        let http = CloudGraphError.http(status: 400, retryAfter: nil)
        let formatted = CloudHistoryPresentationError(http).localizedDescription
        #if DEBUG || ALPHA
        XCTAssertEqual(formatted, http.localizedDescription + " (HTTP 400)")
        #else
        XCTAssertEqual(formatted, http.localizedDescription)
        #endif
        let network = URLError(.notConnectedToInternet)
        let networkMessage = CloudHistoryPresentationError(network).localizedDescription
        #if DEBUG || ALPHA
        XCTAssertEqual(networkMessage, network.localizedDescription + " (NSURLErrorDomain -1009)")
        #else
        XCTAssertEqual(networkMessage, network.localizedDescription)
        #endif
        let invalid = CloudGraphError.invalid("private response content")
        XCTAssertEqual(CloudHistoryPresentationError(invalid).localizedDescription, invalid.localizedDescription)
        XCTAssertFalse(CloudHistoryPresentationError(invalid).localizedDescription.contains("private response content"))
    }
}
