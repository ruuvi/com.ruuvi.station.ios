import Foundation
import DGCharts
import RuuviCloud
import RuuviOntology

class RuuviGraphViewDataModel: NSObject {
    let variant: MeasurementDisplayVariant
    var chartType: MeasurementType { variant.type }
    var upperAlertValue: Double?
    var chartData: LineChartData?
    var lowerAlertValue: Double?
    var historySensor: String?
    var historyStatistics: ((ClosedRange<Double>) -> CloudHistoryStatisticsDisplay)?
    var timelineRange: ClosedRange<Double>?
    var summaryStatistics: ((ClosedRange<Double>) -> (min: Double?, max: Double?, average: Double?))?

    init(
        upperAlertValue: Double?,
        variant: MeasurementDisplayVariant,
        chartData: LineChartData?,
        lowerAlertValue: Double?
    ) {
        self.upperAlertValue = upperAlertValue
        self.variant = variant
        self.chartData = chartData
        self.lowerAlertValue = lowerAlertValue
    }
}
