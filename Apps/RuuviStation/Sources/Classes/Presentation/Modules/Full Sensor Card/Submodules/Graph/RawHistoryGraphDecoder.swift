import BTKit
import Foundation
import RuuviCloud
import RuuviOntology

/// Uses the same calibrated value resolver as the existing local graphs.
struct RawHistoryGraphDecoder {
    let resolver: MeasurementVariantResolver
    let sensorSettings: SensorSettings?
    let metrics: [CloudGraphMetricName]

    func values(_ row: CloudHistoryPage.Reading, sensor: String) -> [CloudGraphMetricName: Double] {
        guard let tag = Ruuvi.decoder.decodeNetwork(uuid: sensor, rssi: row.rssi ?? 127,
            isConnectable: true, payload: row.data)?.ruuvi?.tag else { return [:] }
        let measurement = RuuviMeasurement(luid: nil, macId: sensor.mac,
            measurementSequenceNumber: tag.measurementSequenceNumber,
            date: Date(timeIntervalSince1970: Double(row.timestamp)), rssi: row.rssi,
            temperature: tag.temperature, humidity: tag.humidity, pressure: tag.pressure,
            co2: tag.co2, pm1: tag.pm1, pm25: tag.pm25, pm4: tag.pm4, pm10: tag.pm10,
            voc: tag.voc, nox: tag.nox, luminosity: tag.luminance,
            soundInstant: tag.dbaInstant, soundAvg: tag.dbaAvg, soundPeak: tag.dbaPeak,
            acceleration: tag.acceleration, voltage: tag.voltage,
            movementCounter: tag.movementCounter, txPower: tag.txPower)
        return values(measurement)
    }

    func values(_ measurement: RuuviMeasurement) -> [CloudGraphMetricName: Double] {
        var values: [CloudGraphMetricName: Double] = [:]
        for metric in metrics {
            if metric == .movementCounter { values[metric] = measurement.movementCounter.map(Double.init); continue }
            if metric == .txPower { values[metric] = measurement.txPower.map(Double.init); continue }
            guard let variant = Self.variant(metric), let value = resolver.value(for: measurement,
                variant: variant, sensorSettings: sensorSettings, configuration: .cardsGraph), value.isFinite else { continue }
            let milli = metric == .battery || [.accelerationX, .accelerationY, .accelerationZ].contains(metric)
            values[metric] = milli ? value * 1000 : value
        }
        return values
    }

    private static func variant(_ metric: CloudGraphMetricName) -> MeasurementDisplayVariant? {
        switch metric {
        case .temperature: return .init(type: .temperature, temperatureUnit: .celsius)
        case .humidity: return .init(type: .humidity, humidityUnit: .percent)
        case .absoluteHumidity: return .init(type: .humidity, humidityUnit: .gm3)
        case .dewPoint: return .init(type: .humidity, temperatureUnit: .celsius, humidityUnit: .dew)
        case .pressure: return .init(type: .pressure, pressureUnit: .newtonsPerMetersSquared)
        default:
            return CloudGraphAdapter.metrics.first(where: { $0.value == metric }).map { .init(type: $0.key) }
        }
    }
}
