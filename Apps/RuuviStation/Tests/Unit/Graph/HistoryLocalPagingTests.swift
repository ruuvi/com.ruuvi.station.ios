@testable import RuuviContext
import Foundation
import GRDB
import SQLite3
import RuuviOntology
import RuuviCloud
import RuuviPersistence
import XCTest

final class HistoryLocalPagingTests: XCTestCase {
    func testOptionalIndexFailurePreservesSchemaAndRetries() throws {
        let fixture = try LocalHistoryDatabase()
        var required = GRDB.DatabaseMigrator()
        required.registerMigration("fixture schema") { db in
            try db.execute(sql: "CREATE TABLE preserved (value INTEGER)")
            try db.execute(sql: "INSERT INTO preserved VALUES (42)")
        }
        let installed = try SQLiteGRDBDatabase.migrateRequiredSchemaAndHistoryIndexes(
            fixture.dbPool, required: required
        ) { db in
            try SQLiteGRDBDatabase.installHistoryReadIndexes(in: db)
            throw DatabaseError(resultCode: .SQLITE_FULL)
        }
        XCTAssertFalse(installed)
        try fixture.dbPool.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT value FROM preserved"), 42)
            XCTAssertFalse(try db.indexes(on: "ruuvi_tag_sensor_records").contains { $0.name == "history_mac_date" })
            XCTAssertFalse(try required.appliedIdentifiers(db).contains("Add bounded history read indexes"))
        }
        XCTAssertTrue(try SQLiteGRDBDatabase.migrateRequiredSchemaAndHistoryIndexes(fixture.dbPool, required: required))
        XCTAssertTrue(
            try SQLiteGRDBDatabase.migrateRequiredSchemaAndHistoryIndexes(fixture.dbPool, required: required),
            "Relaunch after a successful optional migration must still work")
        var incompatible = required
        incompatible.registerMigration("required failure") { _ in throw DatabaseError(resultCode: .SQLITE_ERROR) }
        XCTAssertThrowsError(
            try SQLiteGRDBDatabase.migrateRequiredSchemaAndHistoryIndexes(fixture.dbPool, required: incompatible))
    }

    func testCancellationStopsPruningBetweenBoundedTransactions() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        try await fixture.dbPool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO ruuvi_tag_sensors (id,mac,name,version,isConnectable)
                    VALUES ('fixture','AA:BB:CC:DD:EE:FF','Synthetic',5,0)
                    """
            )
            for index in 0..<6003 {
                try db.execute(
                    sql: """
                        INSERT INTO ruuvi_tag_sensor_records
                        (id,ruuviTagId,mac,date,source,version,temperatureOffset,humidityOffset,pressureOffset)
                        VALUES (?,?,?, ?,?,5,0,0,0)
                        """,
                    arguments: [
                        "row-\(index)", "fixture", "AA:BB:CC:DD:EE:FF", cutoff.addingTimeInterval(-1),
                        RuuviTagSensorRecordSource.advertisement.rawValue,
                    ])
            }
        }
        var checks = 0  // Invoked serially on the persistence writer.
        do {
            try await persistence.pruneHistory("AA:BB:CC:DD:EE:FF", before: cutoff) {
                checks += 1
                return checks > 2
            }
            XCTFail("Expected cancellation before the second batch")
        } catch is CancellationError {
            // The committed first batch remains valid; the second must not start.
        }
        let remaining = try await fixture.dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM ruuvi_tag_sensor_records")
        }
        XCTAssertEqual(remaining, 1003)
    }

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
    init(work: HistoryQueryWork? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dbPath = directory.appendingPathComponent("history.sqlite").path
        var configuration = Configuration()
        if let work {
            configuration.prepareDatabase { db in
                sqlite3_progress_handler(db.sqliteConnection, 1000, { context in
                    guard let context else { return 0 }
                    Unmanaged<HistoryQueryWork>.fromOpaque(context).takeUnretainedValue().increment()
                    return 0
                }, Unmanaged.passUnretained(work).toOpaque())
            }
        }
        dbPool = try DatabasePool(path: dbPath, configuration: configuration)
        try dbPool.write { db in
            try RuuviTagSQLite.createTable(in: db)
            try RuuviTagDataSQLite.createTable(in: db)
        }
    }
    func setHistoryDays(_ days: Int?, sensor: String) throws {
        try dbPool.write { db in
            try db.execute(sql: "UPDATE ruuvi_tag_sensors SET maxHistoryDays=? WHERE mac=?", arguments: [days, sensor])
        }
    }
    func migrateIfNeeded() {}
    deinit {
        try? dbPool.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

extension HistoryLocalPagingTests {
    // One scenario checks refusal, preservation, then successful pruning of the same archive.
    // swiftlint:disable:next function_body_length
    func testArchivePruningRechecksThePlanAtCommitAndRetainsPreparedFilesOnRefusal() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let root = fixture.directory.appendingPathComponent("archive")
        let cache = CloudHistoryPageCache(directory: root)
        let sensor = "AA:BB:CC:DD:EE:FF"
        let now = Date()
        let old = Int64(now.addingTimeInterval(-400 * 86400).timeIntervalSince1970)
        let end = Int64(now.timeIntervalSince1970)
        let cutoff = now.addingTimeInterval(-10 * 86400)
        try await fixture.dbPool.write { db in
            try db.execute(sql: """
                INSERT INTO ruuvi_tag_sensors (id,mac,name,version,isConnectable,isCloudSensor,maxHistoryDays)
                VALUES (?,?,?,5,0,1,10)
                """, arguments: [sensor, sensor, "Synthetic"])
        }
        let page = CloudHistoryPage(sensor: sensor, measurements: [end, old].map {
            .init(timestamp: $0, data: "00", rssi: nil)
        })
        try await cache.save(page, query: .init(sensor: sensor, since: old, until: end, mode: .sparse),
                             covered: old...end, scope: "fixture", decoderKey: "v1",
                             values: [["temperature": 20], ["temperature": 10]])
        let before = try await cache.candidates(scope: "fixture", sensor: sensor)
        for days in [1096 as Int?, nil] {
            try fixture.setHistoryDays(10, sensor: sensor)
            var checks = 0
            try await cache.prune(sensor: sensor, before: Int64(cutoff.timeIntervalSince1970)) { mutation in
                checks += 1
                if checks == 2 {
                    // The plan changes after page preparation but before the
                    // actor can publish its destructive index replacement.
                    try fixture.setHistoryDays(days, sensor: sensor)
                }
                return try persistence.authorizeHistoryPruning(sensor, before: cutoff, mutation: mutation)
            }
            XCTAssertEqual(checks, 2)
            let reopened = CloudHistoryPageCache(directory: root)
            let entries = try await reopened.candidates(scope: "fixture", sensor: sensor)
            XCTAssertEqual(entries.map(\.range), before.map(\.range))
            let retained = try await reopened.read(try XCTUnwrap(entries.first), sensor: sensor)
            XCTAssertEqual(retained?.page.measurements.map(\.timestamp), [end, old])
            XCTAssertEqual(retained?.values, [["temperature": 20], ["temperature": 10]])
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
                .allObjects.compactMap { $0 as? URL }
            let pages = files.filter { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            XCTAssertEqual(pages.count, 1,
                           "A rejected prune must remove only its unpublished replacement files")
        }
        try fixture.setHistoryDays(10, sensor: sensor)
        try await cache.prune(sensor: sensor, before: Int64(cutoff.timeIntervalSince1970)) { mutation in
            try persistence.authorizeHistoryPruning(sensor, before: cutoff, mutation: mutation)
        }
        let entries = try await cache.candidates(scope: "fixture", sensor: sensor)
        let pruned = try await cache.read(try XCTUnwrap(entries.first), sensor: sensor)
        XCTAssertEqual(pruned?.page.measurements.map(\.timestamp), [end])
    }
}

extension HistoryLocalPagingTests {
    func testArchiveCommitIsSerializedWithConcurrentPlanWrites() async throws {
        let fixture = try LocalHistoryDatabase()
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let sensor = "AA:BB:CC:DD:EE:FF"
        try await fixture.dbPool.write { db in
            try db.execute(sql: """
                INSERT INTO ruuvi_tag_sensors (id,mac,name,version,isConnectable,isCloudSensor,maxHistoryDays)
                VALUES (?,?,?,5,0,1,10)
                """, arguments: [sensor, sensor, "Synthetic"])
        }
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let writer = DispatchQueue(label: "history-prune-test-plan-update")
        let accepted = try persistence.authorizeHistoryPruning(sensor, before: Date().addingTimeInterval(-11 * 86400)) {
            writer.async {
                started.signal()
                defer { finished.signal() }
                do { try fixture.setHistoryDays(1096, sensor: sensor) } catch {
                    XCTFail("Synthetic plan update failed: \(error)")
                }
            }
            XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(finished.wait(timeout: .now() + 0.05), .timedOut,
                           "Plan changes must wait until the authorized archive mutation has finished")
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        let days = try await fixture.dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT maxHistoryDays FROM ruuvi_tag_sensors WHERE mac=?", arguments: [sensor])
        }
        XCTAssertEqual(days, 1096)
    }
}

extension HistoryLocalPagingTests {
    func testPagingBothIdentitiesDoesNotRescanAllOlderDuplicateRows() async throws {
        let work = HistoryQueryWork()
        let fixture = try LocalHistoryDatabase(work: work)
        let persistence = RuuviPersistenceSQLite(context: fixture)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let count = 30_000
        try await fixture.dbPool.write { db in
            try db.execute(sql: """
                INSERT INTO ruuvi_tag_sensors (id,mac,luid,name,version,isConnectable) VALUES (?,?,?,?,?,?)
                """,
                           arguments: ["fixture", "AA:BB:CC:DD:EE:FF", "fixture-luid", "Synthetic", 5, false])
            try db.execute(sql: """
                WITH RECURSIVE sequence(value) AS (VALUES(0) UNION ALL SELECT value+1 FROM sequence WHERE value < ?)
                INSERT INTO ruuvi_tag_sensor_records
                (id,ruuviTagId,mac,luid,date,source,version,measurementSequenceNumber,
                 temperatureOffset,humidityOffset,pressureOffset)
                SELECT 'row-'||value,'fixture','AA:BB:CC:DD:EE:FF','fixture-luid',
                       strftime('%Y-%m-%d %H:%M:%f', ? + value, 'unixepoch'),?,5,value,0,0,0 FROM sequence
                """, arguments: [count - 1, start.timeIntervalSince1970,
                                 RuuviTagSensorRecordSource.advertisement.rawValue,
                ])
            try SQLiteGRDBDatabase.installHistoryReadIndexes(in: db)
        }
        var cursor: HistoryRecordCursor?
        for index in 0..<4 {
            work.reset()
            let page = try await persistence.historyPage("fixture-luid", from: start,
                to: start.addingTimeInterval(Double(count)), before: cursor, limit: 64)
            let upper = count - 64 * index
            XCTAssertEqual(page.records.compactMap(\.measurementSequenceNumber),
                           Array(((upper - 64)..<upper).reversed()))
            XCTAssertLessThan(work.ticks, 40,
                              "A 64-row page must not scan 30,000 LUID duplicates (1 tick = 1,000 SQLite steps)")
            print("Synthetic dual-identity history page: \(work.ticks * 1000) SQLite steps or fewer than 1000 extra")
            cursor = try XCTUnwrap(page.next)
        }
    }
}

private final class HistoryQueryWork: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var ticks: Int { lock.lock(); defer { lock.unlock() }; return value }
    func reset() { lock.lock(); value = 0; lock.unlock() }
    func increment() { lock.lock(); value += 1; lock.unlock() }
}
