@testable import RuuviContext
import Foundation
import GRDB
import RuuviOntology
import RuuviPersistence
import XCTest

final class HistoryLocalPagingTests: XCTestCase {
    func testExistingLocalRowsSurviveIndexMigrationAndPageWithoutDuplicates() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let count = 3007
        try await fixture.dbPool.write { db in
            try db.execute(sql: "INSERT INTO ruuvi_tag_sensors (id,mac,luid,name,version,isConnectable) VALUES (?,?,?,?,?,?)",
                           arguments: ["fixture", "AA:BB:CC:DD:EE:FF", "fixture-luid", "Synthetic", 5, false])
            for index in 0..<count {
                try db.execute(sql: """
                    INSERT INTO ruuvi_tag_sensor_records
                    (id,ruuviTagId,mac,luid,date,source,version,measurementSequenceNumber,temperatureOffset,humidityOffset,pressureOffset)
                    VALUES (?,?,?,?,?,?,?,?,0,0,0)
                    """, arguments: ["row-\(index)", "fixture", index % 3 == 0 ? nil : "AA:BB:CC:DD:EE:FF",
                        index % 3 == 1 ? nil : "fixture-luid", start.addingTimeInterval(Double(index / 4)),
                        RuuviTagSensorRecordSource.advertisement.rawValue, 5, index])
            }
            try SQLiteGRDBDatabase.installHistoryReadIndexes(in: db)
            try SQLiteGRDBDatabase.installHistoryReadIndexes(in: db)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM ruuvi_tag_sensor_records"), count)
            let indexes = try db.indexes(on: "ruuvi_tag_sensor_records").map(\.name)
            XCTAssertTrue(indexes.contains("history_mac_date"))
            XCTAssertTrue(indexes.contains("history_luid_date"))
        }
        var cursor: HistoryRecordCursor?
        var actual: [Int] = []
        repeat {
            let page = try await persistence.historyPage("AA:BB:CC:DD:EE:FF", from: start,
                to: start.addingTimeInterval(1000), before: cursor, limit: 10_000)
            XCTAssertLessThanOrEqual(page.records.count, 1500)
            actual += page.records.compactMap(\.measurementSequenceNumber)
            cursor = page.next
        } while cursor != nil
        XCTAssertEqual(actual, Array((0..<count).reversed()), "Equal timestamps and overlapping MAC/LUID identities must not skip or duplicate rows")
        let empty = try await persistence.historyPage("fixture-luid", from: start.addingTimeInterval(2000),
                                                     to: start.addingTimeInterval(3000), before: nil, limit: 1500)
        XCTAssertTrue(empty.records.isEmpty)
        XCTAssertNil(empty.next)
    }
    func testPruningUsesBothFullIdentitiesKeepsBoundaryAndCannotMatchAnotherMACSuffix() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        try await fixture.dbPool.write { db in
            try db.execute(sql: "INSERT INTO ruuvi_tag_sensors (id,mac,luid,name,version,isConnectable) VALUES (?,?,?,?,?,?)",
                           arguments: ["fixture", "AA:BB:CC:DD:EE:FF", "fixture-luid", "Synthetic", 5, false])
            for index in 0..<6003 {
                try db.execute(sql: """
                    INSERT INTO ruuvi_tag_sensor_records
                    (id,ruuviTagId,mac,luid,date,source,version,temperatureOffset,humidityOffset,pressureOffset)
                    VALUES (?,?,?,?,?,?,5,0,0,0)
                    """, arguments: ["old-\(index)", "fixture", index.isMultiple(of: 2) ? "AA:BB:CC:DD:EE:FF" : nil,
                        index.isMultiple(of: 2) ? nil : "fixture-luid", cutoff.addingTimeInterval(-1),
                        RuuviTagSensorRecordSource.advertisement.rawValue])
            }
            for (id, mac, date) in [("boundary", "AA:BB:CC:DD:EE:FF", cutoff),
                                     ("new", "AA:BB:CC:DD:EE:FF", cutoff.addingTimeInterval(1)),
                                     ("other", "11:22:33:DD:EE:FF", cutoff.addingTimeInterval(-1))] {
                try db.execute(sql: """
                    INSERT INTO ruuvi_tag_sensor_records
                    (id,ruuviTagId,mac,date,source,version,temperatureOffset,humidityOffset,pressureOffset)
                    VALUES (?,?,?,?,?,5,0,0,0)
                    """, arguments: [id, "fixture", mac, date, RuuviTagSensorRecordSource.advertisement.rawValue])
            }
        }
        let deleted: Bool = try await withCheckedThrowingContinuation { continuation in
            persistence.deleteAllRecords("fixture-luid", before: cutoff).on(
                success: { continuation.resume(returning: $0) }, failure: { continuation.resume(throwing: $0) })
        }
        XCTAssertTrue(deleted)
        let remaining = try await fixture.dbPool.read { try String.fetchAll($0, sql: "SELECT id FROM ruuvi_tag_sensor_records ORDER BY id") }
        XCTAssertEqual(remaining, ["boundary", "new", "other"])
    }

    func testPruningResolvesCurrentCloudPlanAndSkipsUnknownAllowance() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let now = Date()
        try await fixture.dbPool.write { db in
            for (mac, days) in [("AA:BB:CC:DD:EE:FF", 1096 as Int?), ("11:22:33:DD:EE:FF", nil)] {
                try db.execute(sql: "INSERT INTO ruuvi_tag_sensors (id,mac,name,version,isConnectable,isCloudSensor,maxHistoryDays) VALUES (?,?,?,5,0,1,?)",
                               arguments: [mac, mac, "Synthetic", days])
                try db.execute(sql: """
                    INSERT INTO ruuvi_tag_sensor_records
                    (id,ruuviTagId,mac,date,source,version,temperatureOffset,humidityOffset,pressureOffset)
                    VALUES (?,?,?,?,?,5,0,0,0)
                    """, arguments: [mac, mac, mac, now.addingTimeInterval(-400 * 86400), RuuviTagSensorRecordSource.advertisement.rawValue])
            }
        }
        for mac in ["AA:BB:CC:DD:EE:FF", "11:22:33:DD:EE:FF"] {
            let deleted: Bool = try await withCheckedThrowingContinuation { continuation in
                persistence.deleteAllRecords(mac, before: now.addingTimeInterval(-10 * 86400)).on(
                    success: { continuation.resume(returning: $0) }, failure: { continuation.resume(throwing: $0) })
            }
            XCTAssertFalse(deleted, "An old queued cutoff cannot override a larger or unknown current allowance")
        }
        try await fixture.dbPool.write { try $0.execute(sql: "UPDATE ruuvi_tag_sensors SET maxHistoryDays=92 WHERE mac='AA:BB:CC:DD:EE:FF'") }
        let deleted: Bool = try await withCheckedThrowingContinuation { continuation in
            persistence.deleteAllRecords("AA:BB:CC:DD:EE:FF", before: now.addingTimeInterval(-92 * 86400)).on(
                success: { continuation.resume(returning: $0) }, failure: { continuation.resume(throwing: $0) })
        }
        XCTAssertTrue(deleted)
        let count = try await fixture.dbPool.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ruuvi_tag_sensor_records") }
        XCTAssertEqual(count, 1)
    }

}

private final class LocalHistoryDatabase: SQLiteContext, GRDBDatabase {
    let dbPool: DatabasePool
    let dbPath: String
    let directory: URL
    var database: GRDBDatabase { self }
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dbPath = directory.appendingPathComponent("history.sqlite").path
        dbPool = try DatabasePool(path: dbPath)
        try dbPool.write { db in
            try RuuviTagSQLite.createTable(in: db)
            try RuuviTagDataSQLite.createTable(in: db)
        }
    }
    func migrateIfNeeded() {}
    deinit {
        try? dbPool.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
