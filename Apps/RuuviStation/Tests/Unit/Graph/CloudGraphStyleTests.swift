@testable import station
@testable import RuuviLocal
import DGCharts
@testable import RuuviCloud
import RuuviOntology
import UIKit
import XCTest

@MainActor
final class CloudGraphStyleTests: XCTestCase {
    func testSummaryEntriesKeepBucketGapsInsteadOfUsingTheRawHourRule() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        for (resolution, times, expected): (Int64, [Int64], [Int]) in [(60, [0, 120], [0, 1]), (86400, [0, 86400], [0, 0])] {
            let points = times.map { CloudGraphPoint(timestamp: $0, metrics: ["temperature": .init(mean: 20, min: 20, max: 20, count: 1, last: nil)]) }
            let series = CloudGraphSeries(sensor: "AA:BB:CC:DD:EE:FF", name: "Synthetic", since: 0, until: 172800,
                resolutionSeconds: resolution, offsetTemperature: 0, offsetHumidity: 0, offsetPressure: 0, points: points)
            let data = try XCTUnwrap(CloudGraphAdapter.model(viewport: .init(overview: series),
                variant: .init(type: .temperature), settings: settings)?.chartData)
            let entries = try XCTUnwrap(data.dataSets.first as? LineChartDataSet).entries
            XCTAssertEqual(entries.compactMap { ($0.data as? HistoryChartSegment)?.id }, expected)
        }
    }

    func testSingletonCachedIslandIsVisibleWithAlertShadingAndDotsOff() throws {
        let settings = RuuviLocalSettingsUserDefaults(); let dots = settings.chartDrawDotsOn
        defer { settings.chartDrawDotsOn = dots }; settings.chartDrawDotsOn = false
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 0, until: 28800, metrics: [.temperature])
        var sampler = CloudHistorySampler(query: query)
        sampler.addPage([(7200, [.temperature: 20]), (20000, [.temperature: 20]), (20060, [.temperature: 21])])
        var overview = sampler.series; overview.loadedRanges = [7000...7400, 19000...21000]
        let data = try XCTUnwrap(CloudGraphAdapter.model(viewport: .init(overview: overview), variant: .init(type: .temperature),
            settings: settings, lowerAlertValue: 19, upperAlertValue: 22, showAlertRangeInGraph: true)?.chartData)
        XCTAssertEqual(data.dataSets.map(\.entryCount), [1, 2])
        XCTAssertFalse(try XCTUnwrap(data.dataSets.first as? LineChartDataSet).drawCirclesEnabled)
        let withoutIsland = LineChartData(dataSets: Array(data.dataSets.dropFirst()))
        XCTAssertNotEqual(render(data, zoomed: false).pngData(), render(withoutIsland, zoomed: false).pngData())
    }

    func testActualReadingPlotsMatchProductionGapStyle() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let savedDots = settings.chartDrawDotsOn
        let savedUnit = settings.temperatureUnit
        defer { settings.chartDrawDotsOn = savedDots; settings.temperatureUnit = savedUnit }
        settings.temperatureUnit = .celsius
        let cases: [[(Int64, Double)]] = [
            [(7200, 20)],
            [(3600, 20), (3660, 22), (3720, 18), (3780, 21)],
            [(3600, 20), (10800, 22), (18000, 18), (25200, 21)],
            [(3600, 20), (3660, 22), (14400, 18), (21600, 21), (21660, 19)],
        ]
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 0, until: 28800, metrics: [.temperature])
        for (caseIndex, readings) in cases.enumerated() {
            var sampler = CloudHistorySampler(query: query)
            sampler.addPage(readings.map { ($0.0, [.temperature: $0.1]) })
            for dots in [false, true] {
                settings.chartDrawDotsOn = dots
                for alerts in [false, true] {
                    let actual = try XCTUnwrap(CloudGraphAdapter.model(viewport: .init(overview: sampler.series),
                        variant: .init(type: .temperature), settings: settings,
                        lowerAlertValue: 19, upperAlertValue: 21, showAlertRangeInGraph: alerts)?.chartData)
                    let reference = RuuviGraphDataSetFactory.newDataSet(upperAlertValue: 21,
                        entries: readings.map { ChartDataEntry(x: Double($0.0), y: $0.1) },
                        lowerAlertValue: 19, showAlertRangeInGraph: alerts)
                    RuuviGraphDataSetFactory.configureCircles(for: reference, drawDots: dots)
                    for zoomed in [false, true] {
                        XCTAssertEqual(render(actual, zoomed: zoomed).pngData(), render(LineChartData(dataSet: reference), zoomed: zoomed).pngData(),
                            "Actual-reading style: case \(caseIndex), dots \(dots), alerts \(alerts), zoom \(zoomed)")
                    }
                }
            }
        }
    }
    func testCloudAndExistingRendererProduceIdenticalPlots() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let savedDots = settings.chartDrawDotsOn
        let savedTemperatureUnit = settings.temperatureUnit
        settings.temperatureUnit = .celsius
        defer {
            settings.chartDrawDotsOn = savedDots
            settings.temperatureUnit = savedTemperatureUnit
        }
        let cases: [[(Int, Double)]] = [
            [(7200, 20)],
            [(3600, 20), (3660, 22), (3720, 18), (3780, 21)],
            [(3600, 20), (10800, 22), (18000, 18), (25200, 21)],
            [(3600, 20), (3660, 22), (14400, 18), (21600, 21), (21660, 19)],
        ]
        for (caseIndex, samples) in cases.enumerated() {
            for dots in [false, true] {
                settings.chartDrawDotsOn = dots
                for alerts in [false, true] {
                    let model = try XCTUnwrap(CloudGraphAdapter.model(
                        viewport: CloudGraphViewport(overview: series(samples)),
                        variant: MeasurementDisplayVariant(type: .temperature), settings: settings,
                        lowerAlertValue: 19, upperAlertValue: 21, showAlertRangeInGraph: alerts
                    ))
                    let actual = try XCTUnwrap(model.chartData)
                    let referenceSet = RuuviGraphDataSetFactory.newDataSet(
                        upperAlertValue: 21, entries: samples.map { ChartDataEntry(x: Double($0.0), y: $0.1) },
                        lowerAlertValue: 19, showAlertRangeInGraph: alerts
                    )
                    // The original main presenter applies this rule to the whole chart.
                    referenceSet.circleRadius = samples.count == 1 ? 6 : 0.8
                    referenceSet.drawCirclesEnabled = samples.count == 1 || dots
                    let reference = LineChartData(dataSet: referenceSet)
                    XCTAssertEqual(actual.dataSetCount, 1)
                    let actualSet = try XCTUnwrap(actual.dataSets.first as? LineChartDataSet)
                    XCTAssertEqual(actualSet.hasAlertRange, alerts)
                    XCTAssertEqual(actualSet.fillColor, referenceSet.fillColor)
                    XCTAssertEqual(actualSet.fillAlpha, referenceSet.fillAlpha)
                    XCTAssertEqual(actualSet.highlightLineDashLengths, referenceSet.highlightLineDashLengths)
                    for zoomed in [false, true] {
                        let expectedImage = render(reference, zoomed: zoomed)
                        let actualImage = render(actual, zoomed: zoomed)
                        XCTAssertEqual(actualImage.pngData(), expectedImage.pngData(),
                                       "Plot mismatch: case \(caseIndex), dots \(dots), alerts \(alerts), zoom \(zoomed)")
                        if caseIndex == 2 && !dots && !alerts && !zoomed {
                            for (name, image) in [("existing sparse style", expectedImage), ("cloud sparse style", actualImage)] {
                                let attachment = XCTAttachment(image: image)
                                attachment.name = name
                                attachment.lifetime = .keepAlways
                                add(attachment)
                            }
                        }
                    }
                }
            }
        }
    }

    private func render(_ data: LineChartData, zoomed: Bool) -> UIImage {
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        chart.backgroundColor = UIColor(red: 0, green: 0.12, blue: 0.11, alpha: 1)
        chart.data = data
        chart.xAxis.axisMinimum = 0
        chart.xAxis.axisMaximum = 28800
        chart.leftAxis.axisMinimum = 0
        chart.leftAxis.axisMaximum = 30
        chart.notifyDataSetChanged()
        chart.layoutIfNeeded()
        if zoomed { chart.zoom(scaleX: 2, scaleY: 1, x: 210, y: 130) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: chart.bounds.size, format: format).image { _ in
            chart.draw(chart.bounds)
        }
    }

    private func series(_ samples: [(Int, Double)]) throws -> CloudGraphSeries {
        let points: [[String: Any]] = samples.map { time, value in
            ["timestamp": time, "metrics": ["temperature": [
                "mean": value, "min": value, "max": value, "count": 1,
            ],],]
        }
        return try JSONDecoder().decode(CloudGraphSeries.self, from: JSONSerialization.data(withJSONObject: [
            "sensor": "AA:BB:CC:DD:EE:FF", "name": "Synthetic", "since": 0, "until": 28800,
            "resolutionSeconds": 60, "offsetTemperature": 0, "offsetHumidity": 0, "offsetPressure": 0,
            "points": points,
        ]))
    }
}

extension CloudGraphStyleTests {
    func testMinuteZoomWithOneReadingKeepsTheSameLineAndFillAsLocalHistory() throws {
        let settings = RuuviLocalSettingsUserDefaults()
        let savedUnit = settings.temperatureUnit
        let savedDots = settings.chartDrawDotsOn
        defer { settings.temperatureUnit = savedUnit; settings.chartDrawDotsOn = savedDots }
        settings.temperatureUnit = .celsius
        settings.chartDrawDotsOn = false
        let readings: [(Int64, Double)] = [(100, 20), (160, 21), (220, 22), (280, 23), (340, 24)]
        func series(_ range: ClosedRange<Int64>, _ values: [(Int64, Double)]) throws -> CloudGraphSeries {
            var sampler = CloudHistorySampler(query: try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"],
                since: range.lowerBound, until: range.upperBound, metrics: [.temperature]))
            sampler.addPage(values.map { ($0.0, [.temperature: $0.1]) })
            var result = sampler.series; result.loadedRanges = [range]
            return result
        }
        var viewport = CloudGraphViewport(overview: try series(0...864_000, readings))
        let request = try XCTUnwrap(viewport.move(to: 200...260))
        XCTAssertTrue(viewport.accept(try series(200...260, [(220, 22)]), for: request))
        for alerts in [false, true] {
            let model = try XCTUnwrap(CloudGraphAdapter.model(viewport: viewport, variant: .init(type: .temperature),
                settings: settings, lowerAlertValue: 19, upperAlertValue: 22, showAlertRangeInGraph: alerts))
            let reference = RuuviGraphDataSetFactory.newDataSet(upperAlertValue: 22,
                entries: readings.map { ChartDataEntry(x: Double($0.0), y: $0.1) },
                lowerAlertValue: 19, showAlertRangeInGraph: alerts)
            RuuviGraphDataSetFactory.configureCircles(for: reference, drawDots: false)
            let actual = renderMinute(try XCTUnwrap(model.chartData))
            let expected = renderMinute(LineChartData(dataSet: reference))
            XCTAssertEqual(actual.pngData(), expected.pngData(), "Detail seams must not remove the fill at maximum X zoom")
        }
    }

    private func renderMinute(_ data: LineChartData) -> UIImage {
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        chart.backgroundColor = UIColor(red: 0, green: 0.12, blue: 0.11, alpha: 1)
        chart.data = data
        chart.xAxis.axisMinimum = 0; chart.xAxis.axisMaximum = 864_000
        chart.leftAxis.axisMinimum = 0; chart.leftAxis.axisMaximum = 30
        chart.viewPortHandler.setMaximumScaleX(14_400)
        chart.notifyDataSetChanged(); chart.layoutIfNeeded()
        let scale: CGFloat = 14_400
        let translation = -200.0 / 864_000 * chart.viewPortHandler.contentWidth * scale
        chart.viewPortHandler.refresh(newMatrix: .init(a: scale, b: 0, c: 0, d: 1, tx: translation, ty: 0),
                                      chart: chart, invalidate: false)
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        return UIGraphicsImageRenderer(size: chart.bounds.size, format: format).image { _ in chart.draw(chart.bounds) }
    }
}

@MainActor
final class CloudGraphScrollGestureTests: XCTestCase {
    func testOneFingerVerticalSwipeScrollsParentAfterXOrYZoom() {
        let zoomLevels: [(CGFloat, CGFloat)] = [(4, 1), (4, 1.02), (4, 3), (1, 3)]
        for scales in zoomLevels {
            let (chart, parent) = fixture(scaleX: scales.0, scaleY: scales.1)
            let pan = DirectedGraphPan(touches: 1, translation: CGPoint(x: 12, y: -80), velocity: CGPoint(x: 0, y: -300))
            chart.addGestureRecognizer(pan)
            let matrix = chart.viewPortHandler.touchMatrix
            XCTAssertFalse(chart.gestureRecognizerShouldBegin(pan), "Vertical page scrolling at X=\(scales.0), Y=\(scales.1)")
            XCTAssertTrue(parent.isScrollEnabled)
            XCTAssertEqual(chart.viewPortHandler.touchMatrix, matrix)
        }
    }

    func testAccumulatedVerticalMovementWinsOverInitialVelocityNoise() {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 1)
        let pan = DirectedGraphPan(touches: 1, translation: CGPoint(x: 8, y: 60), velocity: CGPoint(x: 90, y: 20))
        chart.addGestureRecognizer(pan)
        XCTAssertFalse(chart.gestureRecognizerShouldBegin(pan))
        XCTAssertTrue(parent.isScrollEnabled)
    }

    func testIndirectVerticalScrollAlsoYieldsToParent() {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 4)
        let pan = DirectedGraphPan(touches: 0, translation: .zero, velocity: CGPoint(x: 0, y: 300))
        chart.addGestureRecognizer(pan)
        XCTAssertFalse(chart.gestureRecognizerShouldBegin(pan))
        XCTAssertTrue(parent.isScrollEnabled)
    }

    func testAncestorScrollRecognizerIsNeverRejectedByChart() {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 3)
        let pan = DirectedGraphPan(touches: 1, translation: CGPoint(x: 0, y: 80), velocity: CGPoint(x: 0, y: 300))
        parent.addGestureRecognizer(pan)
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
    }

    func testHorizontalSwipeStillPansTimeline() throws {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 3)
        let pan = try XCTUnwrap(chart.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
        pan.setTranslation(CGPoint(x: 80, y: 5), in: chart)
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
        XCTAssertTrue(parent.isScrollEnabled)
    }

    func testTwoFingerVerticalPanStaysWithZoomedChart() {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 3)
        let pan = DirectedGraphPan(touches: 2, translation: CGPoint(x: 0, y: 80), velocity: CGPoint(x: 0, y: 300))
        chart.addGestureRecognizer(pan)
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
        XCTAssertTrue(parent.isScrollEnabled)
    }

    func testStandaloneOrNonScrollingChartKeepsOneFingerYPanning() throws {
        let (chart, parent) = fixture(scaleX: 4, scaleY: 3)
        let pan = try XCTUnwrap(chart.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
        pan.setTranslation(CGPoint(x: 0, y: 80), in: chart)
        parent.contentSize.height = parent.bounds.height
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
        parent.contentSize.height = 1800
        parent.isScrollEnabled = false
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
        chart.removeFromSuperview()
        XCTAssertTrue(chart.gestureRecognizerShouldBegin(pan))
    }

    private func fixture(scaleX: CGFloat, scaleY: CGFloat) -> (CardsGraphInternalView, UIScrollView) {
        let parent = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        parent.contentSize = CGSize(width: 400, height: 1800)
        let chart = CardsGraphInternalView(frame: CGRect(x: 0, y: 0, width: 400, height: 250))
        parent.addSubview(chart)
        chart.data = LineChartData(dataSet: LineChartDataSet(entries: [ChartDataEntry(x: 0, y: 10), ChartDataEntry(x: 100, y: 20)]))
        chart.xAxis.axisMinimum = 0
        chart.xAxis.axisMaximum = 100
        chart.leftAxis.axisMinimum = 0
        chart.leftAxis.axisMaximum = 30
        chart.notifyDataSetChanged()
        chart.layoutIfNeeded()
        chart.zoom(scaleX: scaleX, scaleY: scaleY, x: 200, y: 125)
        return (chart, parent)
    }
}

private final class DirectedGraphPan: UIPanGestureRecognizer {
    private let touches: Int
    private let movement: CGPoint
    private let speed: CGPoint
    init(touches: Int, translation: CGPoint, velocity: CGPoint) {
        self.touches = touches
        movement = translation
        speed = velocity
        super.init(target: nil, action: nil)
    }
    override var numberOfTouches: Int { touches }
    override func translation(in _: UIView?) -> CGPoint { movement }
    override func velocity(in _: UIView?) -> CGPoint { speed }
}
