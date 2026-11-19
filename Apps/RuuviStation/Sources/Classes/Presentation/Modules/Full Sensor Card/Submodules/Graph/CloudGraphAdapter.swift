import DGCharts
import Foundation
import RuuviLocal
import RuuviCloud
import RuuviOntology

/// Converts server summaries directly to chart models, without creating BLE records.
enum CloudGraphAdapter {
    static let metrics: [MeasurementType: CloudGraphMetricName] = [
        .temperature: .temperature, .pressure: .pressure, .voltage: .battery, .rssi: .rssi,
        .movementCounter: .movementCounter, .measurementSequenceNumber: .measurementSequenceNumber,
        .accelerationX: .accelerationX, .accelerationY: .accelerationY, .accelerationZ: .accelerationZ,
        .pm10: .pm10, .pm25: .pm25, .pm40: .pm40, .pm100: .pm100,
        .co2: .co2, .voc: .voc, .nox: .nox, .luminosity: .luminosity, .txPower: .txPower,
        .aqi: .aqi, .soundAverage: .dbAverage, .soundPeak: .dbPeak, .soundInstant: .dbInstant,
    ]

    static func metric(for variant: MeasurementDisplayVariant, settings: RuuviLocalSettings) -> CloudGraphMetricName? {
        if variant.type == .humidity {
            switch variant.resolvedHumidityUnit(default: settings.humidityUnit) {
            case .percent: return .humidity
            case .gm3: return .absoluteHumidity
            case .dew: return .dewPoint
            }
        }
        return metrics[variant.type]
    }

    /// An empty result is known only after the selected window has loaded.
    /// Keep a zoomed chart interactive even when its detail window has no readings.
    static func isEmptyHistoryWindow(_ viewport: CloudGraphViewport, metrics: [CloudGraphMetricName]) -> Bool {
        !viewport.historyLoading && !viewport.historyFailed && !viewport.isZoomed
            && viewport.isLoaded(viewport.timeline.range)
            && metrics.allSatisfy { !viewport.hasMetric($0) }
    }

    static func model(
        viewport: CloudGraphViewport,
        variant: MeasurementDisplayVariant,
        settings: RuuviLocalSettings,
        lowerAlertValue: Double? = nil,
        upperAlertValue: Double? = nil,
        showAlertRangeInGraph: Bool = false,
        includeEmpty: Bool = false
    ) -> RuuviGraphViewDataModel? {
        guard let metric = metric(for: variant, settings: settings) else { return nil }
        guard includeEmpty || viewport.hasMetric(metric) else { return nil }
        let temperatureUnit = variant.resolvedTemperatureUnit(default: settings.temperatureUnit.unitTemperature)
        let pressureUnit = variant.resolvedPressureUnit(default: settings.pressureUnit)
        func convert(_ value: Double) -> Double {
            switch metric {
            case .temperature, .dewPoint:
                return Measurement(value: value, unit: UnitTemperature.celsius).converted(to: temperatureUnit).value
            case .pressure:
                return Measurement(value: value, unit: UnitPressure.newtonsPerMetersSquared).converted(to: pressureUnit).value
            case .battery, .accelerationX, .accelerationY, .accelerationZ: return value / 1000
            default: return value
            }
        }
        // Use the same dataset and fork renderer as local history. In particular,
        // a lone segment is not a whole one-reading chart. The shared one-hour gap
        // rule draws small gap dots, stems and dashed hints without filling gaps.
        let segments = viewport.segments(metric)
        let raw = viewport.overview.history != nil
        let entries = segments.enumerated().flatMap { index, segment in
            segment.map { ChartDataEntry(x: Double($0.timestamp), y: convert($0.value),
                                         data: raw ? HistoryChartSegment(id: index) : nil) }
        }.sorted { $0.x < $1.x }
        // Separate datasets prevent a line or fill across periods not downloaded yet.
        let sourceGroups: [[ChartDataEntry]] = [entries]
        var groups: [[ChartDataEntry]] = []
        for source in sourceGroups {
            if let ranges = viewport.loadedRanges {
                for range in ranges {
                    let group = source.filter { Double(range.lowerBound) <= $0.x && $0.x <= Double(range.upperBound) }
                    if !group.isEmpty { groups.append(group) }
                }
            } else { groups.append(source) }
        }
        groups.sort { ($0.first?.x ?? 0) < ($1.first?.x ?? 0) }
        let dataSets: [LineChartDataSet] = (groups.isEmpty ? [[]] : groups).map { group in
            let dataSet = RuuviGraphDataSetFactory.newDataSet(
                upperAlertValue: upperAlertValue, entries: group,
                lowerAlertValue: lowerAlertValue, showAlertRangeInGraph: showAlertRangeInGraph
            )
            RuuviGraphDataSetFactory.configureCircles(for: dataSet, drawDots: settings.chartDrawDotsOn)
            // A one-point cached island is not an entire one-reading chart.
            if entries.count > 1 {
                dataSet.drawCirclesEnabled = settings.chartDrawDotsOn
                dataSet.circleRadius = 0.8
            }
            return dataSet
        }
        let chartData = LineChartData(dataSets: dataSets)
        let model = RuuviGraphViewDataModel(
            upperAlertValue: upperAlertValue, variant: variant,
            chartData: chartData, lowerAlertValue: lowerAlertValue
        )
        model.timelineRange = viewport.timeline.range
        if viewport.overview.history != nil {
            model.historySensor = viewport.overview.sensor
            model.historyStatistics = { range in
                let preview = viewport.statisticsPreview(metric, in: range)
                let values = preview.values.map { CloudGraphStatistics(min: convert($0.min), max: convert($0.max), mean: $0.mean.map(convert)) }
                return CloudHistoryStatisticsDisplay(values: values, phase: preview.phase)
            }
        }
        model.summaryStatistics = { range in
            guard let stats = viewport.statistics(metric, in: range) else { return (nil, nil, nil) }
            return (convert(stats.min), convert(stats.max), stats.mean.map(convert))
        }
        return model
    }
}
