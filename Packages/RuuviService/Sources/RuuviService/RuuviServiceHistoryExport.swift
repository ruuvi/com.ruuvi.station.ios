import Foundation
import RuuviOntology

/// Every supplied page contains underlying readings, never display samples.
public protocol RuuviServiceHistoryExport {
    func historyLog(name: String, version: Int, settings: SensorSettings?, xlsx: Bool,
                    source: @escaping (@escaping ([RuuviTagSensorRecord]) throws -> Void) async throws -> Void) async throws -> URL
}
