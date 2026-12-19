import BTKit
import Foundation
import RuuviCloud
import RuuviOntology

enum CloudHistoryRecordExporter {
    /// The writer has handed ownership to the caller. A last-moment cancellation or
    /// account change must still remove the completed file before it can be shared.
    static func validateForSharing(_ url: URL, validate: () throws -> Void) throws {
        do { try validate() }
        catch {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw error
        }
    }

    static func record(_ row: CloudHistoryPage.Reading, sensor: String) throws -> AnyRuuviTagSensorRecord {
        guard let tag = Ruuvi.decoder.decodeNetwork(uuid: sensor, rssi: row.rssi ?? 127,
            isConnectable: true, payload: row.data)?.ruuvi?.tag else {
            throw CloudGraphError.invalid("A history measurement could not be decoded for export.")
        }
        return RuuviTagSensorRecordStruct(luid: nil, date: Date(timeIntervalSince1970: Double(row.timestamp)),
            source: .ruuviNetwork, macId: sensor.mac, rssi: row.rssi, version: tag.version,
            temperature: tag.temperature, humidity: tag.humidity, pressure: tag.pressure,
            acceleration: tag.acceleration, voltage: tag.voltage, movementCounter: tag.movementCounter,
            measurementSequenceNumber: tag.measurementSequenceNumber, txPower: tag.txPower,
            pm1: tag.pm1, pm25: tag.pm25, pm4: tag.pm4, pm10: tag.pm10, co2: tag.co2, voc: tag.voc,
            nox: tag.nox, luminance: tag.luminance, dbaInstant: tag.dbaInstant, dbaAvg: tag.dbaAvg,
            dbaPeak: tag.dbaPeak, temperatureOffset: 0, humidityOffset: 0, pressureOffset: 0).any
    }

    static func read(query: CloudGraphQuery, scope: String, cloud: RuuviCloud,
                     localID: String, interactor: CardsGraphViewInteractorInput,
                     consume: @escaping ([RuuviTagSensorRecord]) throws -> Void) async throws {
        let load = CloudHistoryStream.scopedLoad(scope: scope, currentScope: { cloud.historyCacheScope },
                                                 load: { try await cloud.loadHistoryPage($0) })
        try await CloudHistoryPageReader.read(query: query, scope: scope, refresh: .init(recentHours: 1), load: load) { page, range in
            try Task.checkCancellation()
            guard cloud.historyCacheScope == scope else { throw CloudGraphError.unauthorized }
            let records = try page.measurements.map { try record($0, sensor: page.sensor) }
            try await CloudHistoryLocalMerger.mergeValues(cloud: records, range: range,
                timestamp: { Int64(floor($0.date.timeIntervalSince1970)) }, local: { range, cursor in
                    try await localPage(range, cursor: cursor, sensor: localID, interactor: interactor)
                }, consume: { rows in try consume(recordsForExport(rows)) })
        }
    }

    private static func recordsForExport(_ rows: [AnyRuuviTagSensorRecord]) -> [RuuviTagSensorRecord] {
        rows.map { $0 as RuuviTagSensorRecord }
    }

    private static func localPage(
        _ range: ClosedRange<Int64>, cursor: String?, sensor: String,
        interactor: CardsGraphViewInteractorInput
    ) async throws -> CloudHistoryLocalMerger.ValuePage<AnyRuuviTagSensorRecord> {
        let before = try cursor.map { value -> HistoryRecordCursor in
            guard let data = Data(base64Encoded: value) else {
                throw CloudGraphError.invalid("Invalid local history cursor.")
            }
            return try JSONDecoder().decode(HistoryRecordCursor.self, from: data)
        }
        let page = try await interactor.historyPage(
            sensor: sensor,
            from: Date(timeIntervalSince1970: Double(range.lowerBound)),
            to: Date(timeIntervalSince1970: Double(range.upperBound) + 0.999), before: before)
        return .init(
            values: page.records, next: try page.next.map { try JSONEncoder().encode($0).base64EncodedString() })
    }

}
