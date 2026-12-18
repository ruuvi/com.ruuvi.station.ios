import BTKit
import DGCharts
import Foundation
import RuuviLocal
import RuuviOntology

enum GraphGattSyncStatus {
    case queued
    case progress(BTServiceProgress)
}

protocol CardsGraphViewInput: ViewInput {
    var historyLengthInHours: Int { get set }
    var showChartStat: Bool { get set }
    var chartsPerScreen: Int { get set }
    var showChartAll: Bool { get set }
    var showAlertRangeInGraph: Bool { get set }
    var viewIsVisible: Bool { get }
    var graphIsVisibleForUser: Bool { get }
    func setExportInProgress(_ exporting: Bool)
    func setCloudHistoryProgress(_ fraction: Double?)
    func setCloudHistoryLimit(hours: Int?)
    func setHistoryDurationPresets(enabled: Bool)
    func setChartViewData(from chartViewData: [RuuviGraphViewDataModel], settings: RuuviLocalSettings,
                          preservingViewport: Bool)
    func resetScrollPosition()
    func showBluetoothDisabled(userDeclined: Bool)
    func setActiveSnapshot(_ snapshot: RuuviTagCardSnapshot?)
    func createChartViews(from: [MeasurementDisplayVariant])
    func scroll(to variant: MeasurementDisplayVariant)
    func clearChartHistory()
    func setChartViewData(
        from chartViewData: [RuuviGraphViewDataModel],
        settings: RuuviLocalSettings
    )

    func updateChartViewData(
        _ entries: [MeasurementDisplayVariant: [ChartDataEntry]],
        isFirstEntry: Bool,
        firstEntry: RuuviMeasurement?,
        settings: RuuviLocalSettings
    )

    func updateLatestMeasurement(
        _ entries: [MeasurementDisplayVariant: ChartDataEntry?],
        alertStates: [MeasurementDisplayVariant: Bool],
        settings: RuuviLocalSettings
    )
    func updateLatestAlertStates(_ alertStates: [MeasurementDisplayVariant: Bool])
    func setHasChartData(_ hasData: Bool)
    func setChartLoading(hideCharts: Bool)
    func showClearConfirmationDialog(for snapshot: RuuviTagCardSnapshot)
    func setSync(status: GraphGattSyncStatus?, for snapshot: RuuviTagCardSnapshot)
    func setSyncProgressViewHidden()
    func showSyncInProgressDialog()
    func showFailedToSyncIn()
    func showSwipeUpInstruction()
    func showSyncConfirmationDialog(for snapshot: RuuviTagCardSnapshot)
    func showSyncAbortAlert(source: GraphHistoryAbortSyncSource)
    func showSyncAbortAlertForSwipe(to index: Int)
    func showExportSheet(with path: URL)
    func showLongerHistoryDialog()
    func showGraphLongPressTutorialDialog()
}

extension CardsGraphViewInput {
    func setExportInProgress(_ exporting: Bool) {
        // Views without export UI ignore this optional state; the graph controller implements it.
    }
    func setCloudHistoryProgress(_ fraction: Double?) {
        // Views without cloud progress UI need no update; the graph controller implements it.
    }
    func setCloudHistoryLimit(hours: Int?) {
        // Views without a duration menu ignore this limit; the graph controller enforces it.
    }
    func setHistoryDurationPresets(enabled: Bool) {
        // Views without a duration menu need no preset update; the graph controller implements it.
    }
    func setChartViewData(from data: [RuuviGraphViewDataModel], settings: RuuviLocalSettings,
                          preservingViewport: Bool) {
        setChartViewData(from: data, settings: settings)
    }
}
