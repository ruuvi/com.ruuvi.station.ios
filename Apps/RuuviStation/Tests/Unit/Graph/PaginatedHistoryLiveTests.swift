@testable import station
@testable import RuuviCloud
@testable import RuuviLocal
import RuuviOntology
import RuuviService
import RuuviUser
import Swinject
import DGCharts
import UIKit
import XCTest

/// Explicit synthetic Test opt-in; no tokens, sensor IDs, timestamps or values are logged.
@MainActor
final class PaginatedHistoryLiveTests: XCTestCase {
    private func configuration() throws -> PagedLiveConfig {
        guard let path = ProcessInfo.processInfo.environment["RUUVI_PAGED_HISTORY_LIVE_CONFIG"] else {
            throw XCTSkip("Synthetic Test configuration not supplied")
        }
        let config = try JSONDecoder().decode(PagedLiveConfig.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard config.synthetic, config.base == "https://testnet.ruuvi.com" else {
            throw CloudGraphError.invalid("Synthetic Test configuration required.")
        }
        return config
    }

    func testLiveInclusiveFinalPageAndExpiredRetentionAreValidCoverage() async throws {
        let config = try configuration()
        let source = PagedLiveSource(config: config, token: try authorization(config))
        let query = try CloudHistoryPageQuery(sensor: config.sensor, since: config.seedEnd, until: config.seedEnd, mode: .sparse)
        var loader = CloudHistoryPageLoader(load: source.load)
        let last = try await loader.next(query)
        XCTAssertEqual(last.measurements.count, 1, "An inclusive one-second interval must return its eligible measurement")
        XCTAssertEqual(last.measurements.first?.timestamp, config.seedEnd)
        let old = Int64(Date().timeIntervalSince1970) - 1098 * 86400
        let expired = try await loader.next(.init(sensor: config.sensor, since: old, until: old + 60, mode: .sparse))
        XCTAssertTrue(expired.measurements.isEmpty, "A valid interval outside retention is empty, not a failed database read")
    }

    func testLiveThreeYearGetProgressCacheAndLocalZoom() async throws {
        let config = try configuration()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CloudHistoryPageCache(directory: root)
        let now = Date(); let until = Int64(now.timeIntervalSince1970)
        let since = max(config.seedStart, until - 1096 * 86400 + 3600)
        let query = try CloudGraphQuery(sensors: [config.sensor], since: since, until: until,
                                        metrics: [.temperature, .humidity, .pressure])
        let source = PagedLiveSource(config: config, token: try authorization(config))
        let settings = RuuviLocalSettingsUserDefaults()
        let measurements = RuuviServiceMeasurementImpl(settings: settings, emptyValueString: "—", percentString: "%")
        let alerts = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceAlert.self))
        let decoder = RawHistoryGraphDecoder(resolver: MeasurementVariantResolver(settings: settings,
            measurementService: measurements, alertService: alerts), sensorSettings: nil, metrics: query.metrics)
        let output = PagedLiveOutput()
        let controller = CardsGraphViewController(output: output, settings: settings)
        controller.measurementService = measurements
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.setCloudHistoryLimit(hours: 1096 * 24)
        let variants: [MeasurementDisplayVariant] = [.init(type: .temperature), .init(type: .humidity), .init(type: .pressure)]
        controller.createChartViews(from: variants)
        var viewport = CloudGraphViewport(overview: CloudHistorySummary(query: query).series)
        _ = draw(viewport, controller: controller, settings: settings, variants: variants, preserving: false)
        let began = ProcessInfo.processInfo.systemUptime
        var first: Double?
        var final: CloudHistoryProgress?
        var drawTimes: [Double] = []
        let decodeClock = PagedDecodeClock()
        let decode: CloudHistoryStream.Decode = { row, sensor in
            let began = ProcessInfo.processInfo.systemUptime
            let values = decoder.values(row, sensor: sensor)
            decodeClock.add(ProcessInfo.processInfo.systemUptime - began)
            return values
        }
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "synthetic-live", options: .init(cache: cache, now: now, decoderKey: "synthetic-v1"),
            load: source.load, decode: decode) {
            viewport.replaceOverview(update.series)
            if first == nil && !update.series.samples(.temperature).isEmpty { first = (ProcessInfo.processInfo.systemUptime - began) * 1000 }
            drawTimes.append(draw(viewport, controller: controller, settings: settings, variants: variants, preserving: true))
            final = update
            XCTAssertLessThanOrEqual(update.series.samples(.temperature).count, 400)
        }
        let elapsed = (ProcessInfo.processInfo.systemUptime - began) * 1000
        let complete = try XCTUnwrap(final)
        XCTAssertTrue(complete.complete)
        let split = until - 86400
        var expected = expectedReadings(config, since: since, until: until, split: split)
        let actual = await source.timestamps
        XCTAssertTrue(actual == expected, "Synthetic coverage mismatch: missing \(expected.subtracting(actual).count), unexpected \(actual.subtracting(expected).count)")
        XCTAssertEqual(complete.readings, expected.count)
        let network = await source.networkMs
        let failures = await source.failures
        print("PAGED_HISTORY_BENCH cold first_ms=\(first ?? -1) total_ms=\(elapsed) http_ms=\(network)"
            + " retries=\(failures) decode_ms=\(decodeClock.milliseconds) pages=\(complete.networkPages) readings=\(complete.readings)"
            + " draws=\(drawTimes.count) max_draw_ms=\(drawTimes.max() ?? 0)")
        let cachedBegan = ProcessInfo.processInfo.systemUptime
        let cachedNow = Date()
        // Real downloads can exceed a minute. Cache validity must use current time,
        // and the rolling dense/sparse boundary can require a small refresh.
        for try await update in CloudHistoryStream.snapshots(
            query: query, scope: "synthetic-live",
            options: .init(cache: cache, now: cachedNow, decoderKey: "synthetic-v1"),
            load: source.load, decode: decode) {
            viewport.replaceOverview(update.series)
            _ = draw(viewport, controller: controller, settings: settings, variants: variants, preserving: true)
            final = update
        }
        print("PAGED_HISTORY_BENCH cached total_ms=\((ProcessInfo.processInfo.systemUptime - cachedBegan) * 1000)"
            + " pages=\(final?.cachedPages ?? 0) refreshed_pages=\(final?.networkPages ?? 0) readings=\(final?.readings ?? 0)")
        let cachedSplit = Int64(cachedNow.timeIntervalSince1970) - 86400
        expected = expectedReadings(config, since: since, until: until, split: cachedSplit)
        XCTAssertTrue(final?.complete == true)
        XCTAssertEqual(final?.readings, expected.count)
        XCTAssertLessThanOrEqual(final?.networkPages ?? Int.max, 4, "Only recent/boundary coverage may refresh")
        let old = config.seedEnd - 730 * 86400
        for (name, lower, upper) in [("two-days", old - 86400, old + 86400), ("hour", old, old + 3600),
                                     ("pan-hour", old + 3600, old + 7200)] {
            let began = ProcessInfo.processInfo.systemUptime
            let detail = try CloudGraphQuery(sensors: query.sensors, since: lower, until: upper, metrics: query.metrics)
            let request = try XCTUnwrap(viewport.move(to: Double(lower)...Double(upper), force: true))
            var last: CloudHistoryProgress?
            for try await update in CloudHistoryStream.snapshots(
                query: detail, scope: "synthetic-live",
                options: .init(cache: cache, now: Date(), decoderKey: "synthetic-v1"),
                load: { _ in
                    XCTFail("Cached zoom unexpectedly used the network"); throw CancellationError()
                }, decode: decode) {
                last = update
            }
            let update = try XCTUnwrap(last)
            XCTAssertTrue(viewport.accept(update.series, for: request))
            let readMs = (ProcessInfo.processInfo.systemUptime - began) * 1000
            let drawMs = draw(viewport, controller: controller, settings: settings, variants: variants, preserving: true)
            XCTAssertEqual(update.readings, name == "two-days" ? 193 : 5)
            print("PAGED_HISTORY_BENCH detail phase=\(name) read_ms=\(readMs) draw_ms=\(drawMs) readings=\(update.readings)")
        }
        try await verifyExport(query: query, cache: cache, now: cachedNow, source: source, expected: expected.count)
    }

    private func authorization(_ config: PagedLiveConfig) throws -> String {
        if let supplied = config.token { return supplied }
        guard UserDefaults(suiteName: AppGroupConstants.appGroupSuiteIdentifier)?
            .bool(forKey: AppGroupConstants.useDevServerKey) == true else {
            throw CloudGraphError.invalid("The signed-in simulator must explicitly use the Test server.")
        }
        return try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviUser.self)?.apiKey,
                            "Sign into the Test account on this simulator first")
    }

    private func verifyExport(query: CloudGraphQuery, cache: CloudHistoryPageCache, now: Date,
                              source: PagedLiveSource, expected: Int) async throws {
        let exportService = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceExport.self) as? RuuviServiceHistoryExport)
        let exportStarted = ProcessInfo.processInfo.systemUptime
        let url = try await exportService.historyLog(name: "Synthetic-live-history", version: 5, settings: nil, xlsx: false) { consume in
            try await CloudHistoryPageReader.read(query: query, scope: "synthetic-live", cache: cache, now: now,
                load: source.load) { page, _ in
                    try consume(page.measurements.map { try CloudHistoryRecordExporter.record($0, sensor: page.sensor) })
                }
        }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var lines = 0
        while let data = try file.read(upToCount: 64 * 1024), !data.isEmpty {
            lines += data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        }
        XCTAssertEqual(lines, expected + 1, "Live export must include every raw reading, not just display samples")
        print("PAGED_HISTORY_BENCH export readings=\(lines - 1) seconds=\(ProcessInfo.processInfo.systemUptime - exportStarted)")
    }

    private func expectedReadings(_ config: PagedLiveConfig, since: Int64, until: Int64, split: Int64) -> Set<Int64> {
        var expected = Set<Int64>()
        for timestamp in stride(from: config.seedStart, through: config.seedEnd, by: 900)
        where timestamp >= since && timestamp <= min(until, split) { expected.insert(timestamp) }
        for timestamp in stride(from: config.denseEnd - 86400, through: config.denseEnd, by: 60)
        where timestamp >= max(since, split + 1) && timestamp <= until { expected.insert(timestamp) }
        return expected
    }

    private func draw(_ viewport: CloudGraphViewport, controller: CardsGraphViewController,
                      settings: RuuviLocalSettings, variants: [MeasurementDisplayVariant], preserving: Bool) -> Double {
        let began = ProcessInfo.processInfo.systemUptime
        let models = variants.compactMap { CloudGraphAdapter.model(viewport: viewport, variant: $0, settings: settings, includeEmpty: true) }
        controller.setChartViewData(from: models, settings: settings, preservingViewport: preserving)
        controller.setHasChartData(true); controller.view.layoutIfNeeded()
        let charts: [CardsGraphInternalView] = descendants(controller.view)
        XCTAssertEqual(charts.count, 3)
        for chart in charts { _ = UIGraphicsImageRenderer(size: chart.bounds.size).image { _ in chart.draw(chart.bounds) } }
        return (ProcessInfo.processInfo.systemUptime - began) * 1000
    }
    private func descendants<T: UIView>(_ root: UIView) -> [T] {
        root.subviews.flatMap { ($0 as? T).map { [$0] } ?? descendants($0) }
    }
}

private struct PagedLiveConfig: Decodable {
    let base: String; let token: String?; let sensor: String; let synthetic: Bool
    let seedStart: Int64; let seedEnd: Int64; let denseEnd: Int64
}
private actor PagedLiveSource {
    let config: PagedLiveConfig
    let api: RuuviCloudApiURLSession
    let token: String
    var timestamps = Set<Int64>()
    var networkMs = 0.0
    var failures = 0
    private var pages = 0
    init(config: PagedLiveConfig, token: String) {
        self.config = config; self.token = token; api = RuuviCloudApiURLSession(baseUrl: URL(string: config.base)!)
    }
    func load(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        let began = ProcessInfo.processInfo.systemUptime
        defer { networkMs += (ProcessInfo.processInfo.systemUptime - began) * 1000 }
        do {
            let page = try await api.loadHistoryPage(query, authorization: token)
            pages += 1
            for row in page.measurements { timestamps.insert(row.timestamp) }
            if pages.isMultiple(of: 10) { print("PAGED_HISTORY_PROGRESS pages=\(pages) failures=\(failures)") }
            return page
        } catch {
            failures += 1
            if case let CloudGraphError.http(status, _) = error {
                print("PAGED_HISTORY_RETRY status=\(status) failures=\(failures)")
            }
            throw error
        }
    }
}
private final class PagedDecodeClock {
    private let lock = NSLock()
    private var seconds = 0.0
    func add(_ value: Double) { lock.lock(); defer { lock.unlock() }; seconds += value }
    var milliseconds: Double { lock.lock(); defer { lock.unlock() }; return seconds * 1000 }
}
private final class PagedLiveOutput: CardsGraphViewOutput {
    func viewDidLoad() {}
    func viewWillAppear() {}
    func viewDidTransition() {}
    func viewDidStartScrolling() {}
    func viewDidEndScrolling() {}
    func viewDidTriggerSync(for snapshot: RuuviTagCardSnapshot?) {}
    func viewDidStartSync(for snapshot: RuuviTagCardSnapshot?) {}
    func viewDidTriggerDoNotShowSyncDialog() {}
    func viewDidAskGraphLongPressTutorialDialog() {}
    func viewDidTriggerDoNotShowGraphLongPressTutorialDialog() {}
    func viewDidTriggerStopSync(for snapshot: RuuviTagCardSnapshot?) {}
    func viewDidTriggerClear(for snapshot: RuuviTagCardSnapshot?) {}
    func viewDidConfirmToClear(for snapshot: RuuviTagCardSnapshot?) {}
    func viewDidConfirmAbortSync(source: GraphHistoryAbortSyncSource) {}
    func viewDidTapOnExportCSV() {}
    func viewDidTapOnExportXLSX() {}
    func viewDidSelectChartHistoryLength(hours: Int) {}
    func viewDidSelectAllChartHistory() {}
    func viewDidSelectLongerHistory() {}
    func viewDidSelectTriggerChartStat(show: Bool) {}
    func viewDidSelectChartsPerScreen(_ count: Int) {}
}
