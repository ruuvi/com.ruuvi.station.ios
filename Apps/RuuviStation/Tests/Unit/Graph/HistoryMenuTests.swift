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
final class HistoryMenuTests: XCTestCase {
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

    private static func descendants<T: UIView>(_ root: UIView) -> [T] {
        root.subviews.flatMap { view in (view as? T).map { [$0] } ?? descendants(view) }
    }
}
