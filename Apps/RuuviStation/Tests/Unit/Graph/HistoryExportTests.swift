@testable import station
import Darwin
import Foundation
import Humidity
import RuuviOntology
import RuuviService
import Swinject
import XCTest
import Future
import RuuviPresenters
import RuuviReactor
import RuuviLocal
import BTKit
import UIKit

@MainActor
final class HistoryExportTests: XCTestCase {
    func testLegacyCSVAndXLSXCompletionsAreDiscardedAfterLeavingOrSwitchingSensors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let unrelated = root.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)
        for xlsx in [false, true] {
            let service = DeferredGraphExport()
            let presenter = makeLegacyPresenter(exporter: service)
            func configure(_ address: String) {
                let sensor = RuuviTagSensorStruct(version: 5, firmwareVersion: nil, luid: nil,
                    macId: MACIdentifierStruct(value: address), serviceUUID: nil, isConnectable: false,
                    name: "Synthetic export", isClaimed: false, isOwner: true, owner: nil, ownersPlan: nil,
                    isCloudSensor: false, canShare: false, sharedTo: [], maxHistoryDays: nil).any
                let snapshot = RuuviTagCardSnapshot(id: sensor.id,
                    identifierData: .init(luid: nil, mac: sensor.macId, serviceUUID: nil), lastUpdated: nil)
                presenter.configure(with: snapshot, sensor: sensor, settings: nil)
            }
            configure("FA:00:00:00:00:01")
            if xlsx { presenter.viewDidTapOnExportXLSX() } else { presenter.viewDidTapOnExportCSV() }
            XCTAssertEqual(service.pending.count, 1)
            configure("FA:00:00:00:00:02")
            configure("FA:00:00:00:00:01") // Identity alone must not resurrect an obsolete export.
            if xlsx { presenter.viewDidTapOnExportXLSX() } else { presenter.viewDidTapOnExportCSV() }
            XCTAssertEqual(service.pending.count, 1, "A non-cancellable legacy writer must finish before another starts")
            let stale = root.appendingPathComponent(xlsx ? "stale.xlsx" : "stale.csv")
            try Data("synthetic".utf8).write(to: stale)
            service.pending[0].succeed(value: stale)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path), "Legacy exports do not own their parent directory")
            if xlsx { presenter.viewDidTapOnExportXLSX() } else { presenter.viewDidTapOnExportCSV() }
            XCTAssertEqual(service.pending.count, 2)
            presenter.stop()
            try Data("synthetic".utf8).write(to: stale)
            service.pending[1].succeed(value: stale)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        }
    }

    private func makeLegacyPresenter(exporter: RuuviServiceExport) -> CardsGraphPresenter {
        let r = AppAssembly.shared.assembler.resolver
        return CardsGraphPresenter(errorPresenter: r.resolve(ErrorPresenter.self)!,
            settings: r.resolve(RuuviLocalSettings.self)!, foreground: r.resolve(BTForeground.self)!,
            ruuviReactor: r.resolve(RuuviReactor.self)!, activityPresenter: r.resolve(ActivityPresenter.self)!,
            alertPresenter: r.resolve(AlertPresenter.self)!, measurementService: r.resolve(RuuviServiceMeasurement.self)!,
            exportService: exporter, alertService: r.resolve(RuuviServiceAlert.self)!,
            background: r.resolve(BTBackground.self)!, flags: r.resolve(RuuviLocalFlags.self)!)
    }

    func testCompletedExportIsRemovedIfSharingIsCancelledOrUnauthorized() async throws {
        let exporter = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceExport.self) as? RuuviServiceHistoryExport)
        for error: Error in [CancellationError(), CocoaError(.fileReadNoPermission)] {
            let url = try await exporter.historyLog(name: "Synthetic late cancellation", version: 5, settings: nil, xlsx: false,
                                                   source: Self.source(count: 10))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertThrowsError(try CloudHistoryRecordExporter.validateForSharing(url) { throw error })
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }

    func testCSVExportsUnderlyingReadingsBeyondThePlotBudget() async throws {
        let exporter = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceExport.self) as? RuuviServiceHistoryExport)
        let count = 10_001
        let url = try await exporter.historyLog(name: "Synthetic history", version: 5, settings: nil, xlsx: false,
                                               source: Self.source(count: count))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(try Self.lineCount(url), count + 1)
    }

    func testCancelledExportDoesNotPublishAPartialFile() async throws {
        let exporter = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceExport.self) as? RuuviServiceHistoryExport)
        for xlsx in [false, true] {
            let name = "Synthetic-cancellation-" + UUID().uuidString
            do {
                _ = try await exporter.historyLog(name: name, version: 5, settings: nil, xlsx: xlsx) { consume in
                    try consume([Self.record(at: 0)])
                    throw CancellationError()
                }
                XCTFail("A cancelled export must not return a shareable file")
            } catch is CancellationError { }
            let directories = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                          includingPropertiesForKeys: nil)
            for directory in directories {
                let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                XCTAssertFalse(files.contains { $0.lastPathComponent.hasPrefix(name + "_") && $0.pathExtension == (xlsx ? "xlsx" : "csv") },
                               "Cancelled exports must remove their partial file")
            }
        }
    }

    func testFullThreeYearCSVAndXLSXExport() async throws {
        guard ProcessInfo.processInfo.environment["RUUVI_FULL_HISTORY_EXPORT_TEST"] == "1" else {
            throw XCTSkip("Opt-in full three-year export benchmark")
        }
        let exporter = try XCTUnwrap(AppAssembly.shared.assembler.resolver.resolve(RuuviServiceExport.self) as? RuuviServiceHistoryExport)
        let count = 1096 * 1440 + 1
        var artifacts: [String: Any] = ["readings": count, "synthetic": true]
        for xlsx in [false, true] {
            let started = ProcessInfo.processInfo.systemUptime
            let baseline = Self.residentBytes()
            let memory = Task { @MainActor in
                var peak = baseline
                while !Task.isCancelled {
                    peak = max(peak, Self.residentBytes())
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return peak
            }
            defer { memory.cancel() }
            let url = try await exporter.historyLog(name: "Synthetic-three-year-history", version: 5, settings: nil,
                                                   xlsx: xlsx, source: Self.source(count: count))
            memory.cancel()
            let peak = await memory.value
            let format = xlsx ? "xlsx" : "csv"
            if !xlsx { XCTAssertEqual(try Self.lineCount(url), count + 1) }
            artifacts[format] = url.path
            artifacts[format + "Seconds"] = ProcessInfo.processInfo.systemUptime - started
            artifacts[format + "PeakGrowthBytes"] = peak - min(peak, baseline)
            XCTAssertLessThan(peak - min(peak, baseline), 128 * 1024 * 1024)
            print("HISTORY_EXPORT_BENCH format=\(format) readings=\(count) seconds=\(ProcessInfo.processInfo.systemUptime - started)")
        }
        // Synthetic-only artifacts are retained for streaming ZIP/XML validation
        // outside the simulator. No signed-in sensor or account is accessed.
        let manifest = FileManager.default.temporaryDirectory.appendingPathComponent("ruuvi-history-export-benchmark.json")
        try JSONSerialization.data(withJSONObject: artifacts).write(to: manifest, options: .atomic)
    }

    nonisolated private static func source(count: Int) -> (@escaping ([RuuviTagSensorRecord]) throws -> Void) async throws -> Void {
        { consume in
            let baseline = residentBytes()
            var maximum = baseline
            for start in stride(from: 0, to: count, by: 1500) {
                try Task.checkCancellation()
                XCTAssertFalse(Thread.isMainThread, "CSV/XLSX page generation must not block the UI thread")
                let records: [RuuviTagSensorRecord] = (start..<min(start + 1500, count)).map { record(at: $0) }
                // The writer owns its temporary-object lifetimes. The caller
                // deliberately provides no autorelease pool to hide growth.
                try consume(records)
                maximum = max(maximum, residentBytes())
                if start.isMultiple(of: 150_000) { await Task.yield() }
            }
            print("HISTORY_EXPORT_MEMORY readings=\(count) growth_bytes=\(maximum - min(baseline, maximum))")
            XCTAssertLessThan(maximum - min(baseline, maximum), 128 * 1024 * 1024,
                              "Export memory must not scale with the number of rows")
        }
    }

    nonisolated private static func lineCount(_ url: URL) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var count = 0
        while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
            count += data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        }
        return count
    }

    nonisolated private static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    nonisolated private static func record(at index: Int) -> RuuviTagSensorRecordStruct {
        let temperature = Temperature(value: 20 + Double(index % 101) / 10, unit: .celsius)
        return RuuviTagSensorRecordStruct(luid: nil, date: Date(timeIntervalSince1970: 1_800_000_000 - Double(index) * 60),
            source: .ruuviNetwork, macId: "AA:BB:CC:DD:EE:FF".mac, rssi: -60, version: 5,
            temperature: temperature, humidity: Humidity(relative: 0.5, temperature: temperature),
            pressure: Pressure(value: 1013, unit: .hectopascals), acceleration: nil, voltage: nil, movementCounter: nil,
            measurementSequenceNumber: nil, txPower: nil, pm1: nil, pm25: nil, pm4: nil, pm10: nil,
            co2: nil, voc: nil, nox: nil, luminance: nil, dbaInstant: nil, dbaAvg: nil, dbaPeak: nil,
            temperatureOffset: 0, humidityOffset: 0, pressureOffset: 0)
    }
}


private final class DeferredGraphExport: RuuviServiceExport {
    var pending: [Promise<URL, RuuviServiceError>] = []
    func csvLog(for uuid: String, version: Int, settings: SensorSettings?) -> Future<URL, RuuviServiceError> {
        let promise = Promise<URL, RuuviServiceError>()
        pending.append(promise)
        return promise.future
    }
    func xlsxLog(for uuid: String, version: Int, settings: SensorSettings?) -> Future<URL, RuuviServiceError> {
        csvLog(for: uuid, version: version, settings: settings)
    }
}
