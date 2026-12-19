// swiftlint:disable file_length
import BTKit
import Foundation
import Future
import GRDB
import RuuviContext
import RuuviOntology

// swiftlint:disable type_body_length
public class RuuviPersistenceSQLite: RuuviPersistence, DatabaseService,
    HistoryPruningAuthorization, HistoryRecordPruner {
    public typealias Entity = RuuviTagSQLite
    typealias Record = RuuviTagDataSQLite
    typealias RecordLatest = RuuviTagLatestDataSQLite
    typealias Settings = SensorSettingsSQLite
    typealias QueuedRequest = RuuviCloudQueuedRequestSQLite
    typealias SensorSubscription = RuuviCloudSensorSubscriptionSQLite
    typealias UserSetting = RuuviUserSettingSQLite

    public var database: GRDBDatabase {
        context.database
    }

    private let context: SQLiteContext
    private let readQueue: DispatchQueue =
        .init(
            label: "RuuviTagPersistenceSQLite.readQueue",
            qos: .default
        )
    private let writeQueue: DispatchQueue

    public init(context: SQLiteContext) {
        self.context = context
        self.writeQueue = DispatchQueue(
            label: "RuuviTagPersistenceSQLite.writeQueue",
            qos: .default
        )
    }

    init(context: SQLiteContext, writeQueue: DispatchQueue) {
        self.context = context
        self.writeQueue = writeQueue
    }

    public func create(_ ruuviTag: RuuviTagSensor) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(ruuviTag.macId != nil)
        do {
            try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                let entity = Entity(
                    id: normalizedTag.id,
                    macId: normalizedTag.macId,
                    luid: normalizedTag.luid,
                    serviceUUID: normalizedTag.serviceUUID,
                    name: normalizedTag.name,
                    version: normalizedTag.version,
                    firmwareVersion: normalizedTag.firmwareVersion,
                    isConnectable: normalizedTag.isConnectable,
                    isClaimed: normalizedTag.isClaimed,
                    isOwner: normalizedTag.isOwner,
                    owner: normalizedTag.owner,
                    ownersPlan: normalizedTag.ownersPlan,
                    isCloudSensor: normalizedTag.isCloudSensor,
                    canShare: normalizedTag.canShare,
                    sharedTo: normalizedTag.sharedTo,
                    sharedToPending: normalizedTag.sharedToPending,
                    maxHistoryDays: normalizedTag.maxHistoryDays,
                    lastUpdated: normalizedTag.lastUpdated
                )
                try entity.insert(db)
            }
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func create(_ record: RuuviTagSensorRecord) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(record.macId != nil)
        do {
            try database.dbPool.write { db in
                let normalizedRecord = try normalizedRecord(record, db: db)
                assert(normalizedRecord.macId != nil)
                try normalizedRecord.sqlite.insert(db)
            }
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func createLast(_ record: RuuviTagSensorRecord) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(record.macId != nil)
        do {
            try database.dbPool.write { db in
                let normalizedRecord = try normalizedRecord(record, db: db)
                assert(normalizedRecord.macId != nil)
                try normalizedRecord.latest.insert(db)
                publishCloudMeasurementCommit(normalizedRecord, in: db)
            }
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func updateLast(_ record: RuuviTagSensorRecord) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(record.macId != nil)
        do {
            try database.dbPool.write { db in
                let normalizedRecord = try normalizedRecord(record, db: db)
                assert(normalizedRecord.macId != nil)
                try normalizedRecord.latest.update(db)
                publishCloudMeasurementCommit(normalizedRecord, in: db)
            }
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    private func publishCloudMeasurementCommit(_ record: RuuviTagSensorRecord, in db: Database) {
        guard record.source == .ruuviNetwork else { return }
        let id = record.uuid
        // Commit hooks run on GRDB's serialized writer queue and never run for rolled-back writes.
        db.afterNextTransaction(onCommit: { db in
            guard let stored = try? RecordLatest.fetchOne(db, key: id),
                  stored.source == .ruuviNetwork, let mac = stored.macId?.mac else { return }
            RuuviCloudMeasurementCommit(mac: mac, date: stored.date).publish()
        })
    }

    public func create(_ records: [RuuviTagSensorRecord]) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            try database.dbPool.write { db in
                for record in records {
                    assert(record.macId != nil)
                    let normalizedRecord = try normalizedRecord(record, db: db)
                    assert(normalizedRecord.macId != nil)
                    try normalizedRecord.sqlite.insert(db)
                }
            }
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func readAll() -> Future<[AnyRuuviTagSensor], RuuviPersistenceError> {
        let promise = Promise<[AnyRuuviTagSensor], RuuviPersistenceError>()
        var sqliteEntities = [RuuviTagSensor]()
        readQueue.async { [weak self] in
            do {
                try self?.database.dbPool.read { db in
                    let request = Entity.order(Entity.versionColumn)
                    sqliteEntities = try request.fetchAll(db)
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readOne(_ ruuviTagId: String) -> Future<AnyRuuviTagSensor, RuuviPersistenceError> {
        let promise = Promise<AnyRuuviTagSensor, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var entity: Entity?
            do {
                try self?.database.dbPool.read { db in
                    let request = Entity.filter(Entity.luidColumn == ruuviTagId || Entity.macColumn == ruuviTagId)
                    entity = try request.fetchOne(db)
                }
                if let entity {
                    promise.succeed(value: entity.any)
                } else {
                    promise.fail(error: .failedToFindRuuviTag)
                }
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func historyPage(_ id: String, from: Date, to: Date, before: HistoryRecordCursor?, limit: Int) async throws -> HistoryRecordPage {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async { [self] in
                do {
                    let page = try database.dbPool.read { db -> HistoryRecordPage in
                        try Self.readHistoryPage(db, id: id, window: (from, to), before: before, limit: limit)
                    }
                    continuation.resume(returning: page)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func readHistoryPage(
        _ db: Database, id: String, window: (from: Date, to: Date),
        before: HistoryRecordCursor?, limit: Int
    ) throws -> HistoryRecordPage {
        let from = window.from
        let to = window.to
        // Only identifiers are needed. Older sensor rows can have
        // nullable UI metadata, which must not crash history export.
        let sensor = try Row.fetchOne(
            db,
            sql: "SELECT mac, luid FROM ruuvi_tag_sensors WHERE mac = ? OR luid = ? LIMIT 1",
            arguments: [id, id])
        guard let sensor else { throw RuuviPersistenceError.failedToFindRuuviTag }
        let mac: String = sensor["mac"] ?? id
        let luid: String = sensor["luid"] ?? id
        let upper = min(to, before?.date ?? to)
        let rowID = before?.rowID ?? Int64.max
        // Bound each indexed identity lookup before deduplicating. Filtering
        // MAC duplicates in the LUID scan would revisit all older rows per page.
        let sql = """
            WITH mac_page AS (
                SELECT rowid AS history_row_id, * FROM ruuvi_tag_sensor_records
                WHERE mac = ? AND date >= ? AND date <= ? AND (date < ? OR rowid < ?)
                ORDER BY date DESC, history_row_id DESC LIMIT ?
            ), luid_page AS (
                SELECT rowid AS history_row_id, * FROM ruuvi_tag_sensor_records
                WHERE luid = ? AND date >= ? AND date <= ? AND (date < ? OR rowid < ?)
                ORDER BY date DESC, history_row_id DESC LIMIT ?
            )
            SELECT * FROM mac_page UNION SELECT * FROM luid_page
            ORDER BY date DESC, history_row_id DESC LIMIT ?
            """
        let bound = min(1500, max(1, limit))
        let rows = try Row.fetchAll(
            db, sql: sql,
            arguments: [
                mac, from, upper, upper, rowID, bound,
                luid, from, upper, upper, rowID, bound, bound,
            ])
        let records = try rows.map { try Record(row: $0).any }
        let next =
            rows.count == bound
            ? rows.last.map {
                HistoryRecordCursor(date: $0["date"], rowID: $0["history_row_id"])
            } : nil
        return HistoryRecordPage(records: records, next: next)
    }

    public func readAll(_ ruuviTagId: String) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = Record.order(Record.dateColumn)
                        .filter(Record.luidColumn == ruuviTagId || Record.macColumn == ruuviTagId)
                    sqliteEntities = try request.fetchAll(db)
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readAll(
        _ ruuviTagId: String,
        after date: Date
    ) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        let lastThree = ruuviTagId.lastThreeBytes
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = """
                    SELECT *
                    FROM ruuvi_tag_sensor_records rtsr
                    WHERE (rtsr.luid = ? OR rtsr.mac LIKE ?)
                    AND rtsr.date > ?
                    ORDER BY date
                    """
                    sqliteEntities = try Record.fetchAll(
                        db,
                        sql: request,
                        arguments: [ruuviTagId, "%\(lastThree)", date]
                    )
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func read(
        _ ruuviTagId: String,
        after date: Date,
        with interval: TimeInterval
    ) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        let lastThree = ruuviTagId.lastThreeBytes
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = """
                    SELECT *
                    FROM ruuvi_tag_sensor_records rtsr
                    WHERE (rtsr.luid = ? OR rtsr.mac LIKE ?) AND rtsr.date > ?
                    GROUP BY STRFTIME('%s', STRFTIME('%Y-%m-%d %H:%M:%S', rtsr.date)) / ?
                    ORDER BY date
                    """
                    sqliteEntities = try Record.fetchAll(
                        db,
                        sql: request,
                        arguments: [ruuviTagId, "%\(lastThree)", date, Int(interval)]
                    )
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readDownsampled(
        _ ruuviTagId: String,
        after date: Date,
        with intervalMinutes: Int,
        pick points: Double
    ) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let highDensityDate = Calendar.current.date(
            byAdding: .minute,
            value: -intervalMinutes,
            to: Date()
        ) ?? Date()
        let pruningInterval =
            (highDensityDate.timeIntervalSince1970 - date.timeIntervalSince1970) / points

        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        let lastThree = ruuviTagId.lastThreeBytes

        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = """
                    SELECT *
                    FROM ruuvi_tag_sensor_records rtsr
                    WHERE (rtsr.luid = ? OR rtsr.mac LIKE ?) AND rtsr.date > ? AND rtsr.date < ?
                    GROUP BY STRFTIME('%s', STRFTIME('%Y-%m-%d %H:%M:%S', rtsr.date)) / ?
                    UNION ALL
                    SELECT *
                    FROM ruuvi_tag_sensor_records rtsr
                    WHERE (rtsr.luid = ? OR rtsr.mac LIKE ?) AND rtsr.date > ?
                    ORDER BY date
                    """
                    sqliteEntities = try Record.fetchAll(
                        db,
                        sql: request,
                        arguments: [
                            ruuviTagId, "%\(lastThree)", date, highDensityDate, Int(pruningInterval),
                            ruuviTagId, "%\(lastThree)", highDensityDate,
                        ]
                    )
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readAll(
        _ ruuviTagId: String,
        with interval: TimeInterval
    ) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        let lastThree = ruuviTagId.lastThreeBytes
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = """
                    SELECT *
                    FROM ruuvi_tag_sensor_records rtsr
                    WHERE rtsr.luid = ? OR rtsr.mac LIKE ?
                    GROUP BY STRFTIME('%s', STRFTIME('%Y-%m-%d %H:%M:%S', rtsr.date)) / ?
                    ORDER BY date
                    """
                    sqliteEntities = try Record.fetchAll(
                        db,
                        sql: request,
                        arguments: [ruuviTagId, "%\(lastThree)", Int(interval)]
                    )
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readLast(
        _ ruuviTagId: String,
        from: TimeInterval
    ) -> Future<[RuuviTagSensorRecord], RuuviPersistenceError> {
        let promise = Promise<[RuuviTagSensorRecord], RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviTagSensorRecord]()
            do {
                try self?.database.dbPool.read { db in
                    let request = Record.order(Record.dateColumn)
                        .filter((Record.luidColumn == ruuviTagId || Record.macColumn == ruuviTagId)
                            && Record.dateColumn > Date(timeIntervalSince1970: from))
                    sqliteEntities = try request.fetchAll(db)
                }
                promise.succeed(value: sqliteEntities.map(\.any))
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readLast(_ ruuviTag: RuuviTagSensor) -> Future<RuuviTagSensorRecord?, RuuviPersistenceError> {
        let promise = Promise<RuuviTagSensorRecord?, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            do {
                var sqliteRecord: Record?
                try self?.database.dbPool.read { db in
                    let request = Record.order(
                        Record.dateColumn.desc
                    ).filter(
                            (
                                ruuviTag.luid?.value != nil && Record.luidColumn == ruuviTag.luid?.value
                            )
                            || (
                                ruuviTag.macId?.value != nil && Record.macColumn
                                    .like(
                                    "%\(ruuviTag.macId!.value.lastThreeBytes)"
                                )
                            )
                        )
                    sqliteRecord = try request.fetchOne(db)
                }
                promise.succeed(value: sqliteRecord)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readLatest(_ ruuviTag: RuuviTagSensor) -> Future<RuuviTagSensorRecord?, RuuviPersistenceError> {
        let promise = Promise<RuuviTagSensorRecord?, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            do {
                var sqliteRecord: RecordLatest?
                try self?.database.dbPool.read { db in
                    let request = RecordLatest.order(RecordLatest.dateColumn.desc)
                        .filter(
                            (
                                ruuviTag.luid?.value != nil && RecordLatest.luidColumn == ruuviTag.luid?.value
                            )
                            || (
                                ruuviTag.macId?.value != nil && RecordLatest.macColumn.like(
                                    "%\(ruuviTag.macId!.value.lastThreeBytes)"
                                )
                            )
                        )
                    sqliteRecord = try request.fetchOne(db)
                }
                promise.succeed(value: sqliteRecord)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func deleteLatest(_ ruuviTagId: String) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            var deletedCount = 0
            let request = RecordLatest
                .filter(RecordLatest.luidColumn == ruuviTagId || RecordLatest.macColumn == ruuviTagId)
            try database.dbPool.write { db in
                deletedCount = try request.deleteAll(db)
            }
            promise.succeed(value: deletedCount > 0)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func update(_ ruuviTag: RuuviTagSensor) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(ruuviTag.macId != nil)

        do {
            try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                let entity = Entity(
                    id: normalizedTag.id,
                    macId: normalizedTag.macId,
                    luid: normalizedTag.luid,
                    serviceUUID: normalizedTag.serviceUUID,
                    name: normalizedTag.name,
                    version: normalizedTag.version,
                    firmwareVersion: normalizedTag.firmwareVersion,
                    isConnectable: normalizedTag.isConnectable,
                    isClaimed: normalizedTag.isClaimed,
                    isOwner: normalizedTag.isOwner,
                    owner: normalizedTag.owner,
                    ownersPlan: normalizedTag.ownersPlan,
                    isCloudSensor: normalizedTag.isCloudSensor,
                    canShare: normalizedTag.canShare,
                    sharedTo: normalizedTag.sharedTo,
                    sharedToPending: normalizedTag.sharedToPending,
                    maxHistoryDays: normalizedTag.maxHistoryDays,
                    lastUpdated: normalizedTag.lastUpdated
                )
                try entity.update(db)
            }
            promise.succeed(value: true)
        } catch let persistenceError as RuuviPersistenceError {
            promise.fail(error: persistenceError)
        } catch let recordError as RecordError {
            if case .recordNotFound = recordError {
                promise.fail(error: .failedToFindRuuviTag)
            } else {
                promise.fail(error: .grdb(recordError))
            }
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func delete(_ ruuviTag: RuuviTagSensor) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(ruuviTag.macId != nil)
        // Sensor removal must follow any retry writes already enqueued for that sensor.
        writeQueue.async {
            do {
                let success = try self.database.dbPool.write { db in
                    let normalizedTag = try self.normalizedSensor(ruuviTag, db: db)
                    let entity = Entity(
                        id: normalizedTag.id,
                        macId: normalizedTag.macId,
                        luid: normalizedTag.luid,
                        serviceUUID: normalizedTag.serviceUUID,
                        name: normalizedTag.name,
                        version: normalizedTag.version,
                        firmwareVersion: normalizedTag.firmwareVersion,
                        isConnectable: normalizedTag.isConnectable,
                        isClaimed: normalizedTag.isClaimed,
                        isOwner: normalizedTag.isOwner,
                        owner: normalizedTag.owner,
                        ownersPlan: normalizedTag.ownersPlan,
                        isCloudSensor: normalizedTag.isCloudSensor,
                        canShare: normalizedTag.canShare,
                        sharedTo: normalizedTag.sharedTo,
                        sharedToPending: normalizedTag.sharedToPending,
                        maxHistoryDays: normalizedTag.maxHistoryDays
                    )
                    if let macId = normalizedTag.macId {
                        _ = try self.deleteImageRetries(for: macId, through: nil, in: db)
                    }
                    return try entity.delete(db)
                }
                promise.succeed(value: success)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func deleteAllRecords(_ ruuviTagId: String) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            var deletedCount = 0
            let request = Record.filter(
                Record.luidColumn == ruuviTagId || Record.macColumn.like("%\(ruuviTagId.lastThreeBytes)")
            )
            try database.dbPool.write { db in
                deletedCount = try request.deleteAll(db)
            }
            promise.succeed(value: deletedCount > 0)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func authorizeHistoryPruning(_ id: String, before cutoff: Date,
                                        mutation: () throws -> Void) throws -> Bool {
        // A read snapshot alone would not stop a concurrent plan upgrade in WAL
        // mode. The writer transaction orders archive commits with sensor updates.
        try database.dbPool.write { db in
            guard let sensor = try Row.fetchOne(db,
                sql: "SELECT isCloudSensor, maxHistoryDays FROM ruuvi_tag_sensors WHERE mac = ? OR luid = ? LIMIT 1",
                arguments: [id, id]) else { return false }
            let isCloud: Bool = sensor["isCloudSensor"] ?? false
            let days: Int? = sensor["maxHistoryDays"]
            guard let allowed = SensorHistoryRetention.cutoff(isCloud: isCloud, maxHistoryDays: days),
                  cutoff <= allowed else { return false }
            try mutation()
            return true
        }
    }

    public func deleteAllRecords(_ ruuviTagId: String, before date: Date) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        writeQueue.async { [self] in
            do {
                let total = try pruneRecords(ruuviTagId, before: date, cancelled: { false })
                promise.succeed(value: total > 0)
            } catch { promise.fail(error: .grdb(error)) }
        }
        return promise.future
    }

    public func pruneHistory(_ id: String, before: Date, cancelled: @escaping () -> Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async { [self] in
                do {
                    _ = try pruneRecords(id, before: before, cancelled: cancelled)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func pruneRecords(_ ruuviTagId: String, before date: Date, cancelled: () -> Bool) throws -> Int {
        var total = 0
        while true {
            guard !cancelled() else { throw CancellationError() }
            // Match the full sensor identity. A MAC suffix must never delete another sensor's data.
            let deleted = try database.dbPool.write { db -> Int in
                guard !cancelled() else { throw CancellationError() }
                guard
                    let sensor = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT mac, luid, isCloudSensor, maxHistoryDays FROM ruuvi_tag_sensors
                            WHERE mac = ? OR luid = ? LIMIT 1
                            """,
                        arguments: [ruuviTagId, ruuviTagId])
                else { return 0 }
                let mac: String? = sensor["mac"]
                let luid: String? = sensor["luid"]
                let isCloud: Bool = sensor["isCloudSensor"] ?? false
                let days: Int? = sensor["maxHistoryDays"]
                // An upgrade while the operation was queued must protect the newly allowed rows.
                guard let allowed = SensorHistoryRetention.cutoff(isCloud: isCloud, maxHistoryDays: days) else {
                    return 0
                }
                let cutoff = min(date, allowed)
                try db.execute(
                    sql: """
                        DELETE FROM ruuvi_tag_sensor_records WHERE rowid IN (
                            SELECT rowid FROM ruuvi_tag_sensor_records
                            WHERE (mac = ? OR luid = ?) AND date < ? LIMIT 5000
                        )
                        """, arguments: [mac, luid, cutoff])
                return db.changesCount
            }
            total += deleted
            if deleted < 5000 { break }
        }
        return total
    }

    public func getStoredTagsCount() -> Future<Int, RuuviPersistenceError> {
        let promise = Promise<Int, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            do {
                var count = 0
                try self?.database.dbPool.read { db in
                    count = try Entity.fetchCount(db)
                }
                promise.succeed(value: count)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func getStoredMeasurementsCount() -> Future<Int, RuuviPersistenceError> {
        let promise = Promise<Int, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            do {
                var count = 0
                try self?.database.dbPool.read { db in
                    count = try Record.fetchCount(db)
                }
                promise.succeed(value: count)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readSensorSettings(_ ruuviTag: RuuviTagSensor) -> Future<SensorSettings?, RuuviPersistenceError> {
        let promise = Promise<SensorSettings?, RuuviPersistenceError>()
        do {
            var sqliteSensorSettings: Settings?
            try database.dbPool.read { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                let request = Settings.filter(
                    (
                        normalizedTag.luid?.value != nil && Settings.luidColumn == normalizedTag.luid?.value
                    )
                    || (
                        normalizedTag.macId?.value != nil && Settings.macIdColumn.like(
                            "%\(normalizedTag.macId!.value.lastThreeBytes)"
                        )
                    )
                )
                sqliteSensorSettings = try request.fetchOne(db)
            }
            promise.succeed(value: sqliteSensorSettings)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func save(
        sensorSettings: SensorSettings
    ) -> Future<SensorSettings, RuuviPersistenceError> {
        let promise = Promise<SensorSettings, RuuviPersistenceError>()
        do {
            try database.dbPool.write { db in
                try sensorSettings.sqlite.save(db)
            }
            promise.succeed(value: sensorSettings)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    // MARK: - User settings

    public func readUserSettings() -> Future<[RuuviUserSetting], RuuviPersistenceError> {
        let promise = Promise<[RuuviUserSetting], RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var sqliteSettings = [UserSetting]()
            do {
                try self?.database.dbPool.read { db in
                    let request = UserSetting.order(UserSetting.keyColumn)
                    sqliteSettings = try request.fetchAll(db)
                }
                promise.succeed(value: sqliteSettings)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func readUserSetting(
        for key: String
    ) -> Future<RuuviUserSetting?, RuuviPersistenceError> {
        let promise = Promise<RuuviUserSetting?, RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var sqliteSetting: UserSetting?
            do {
                try self?.database.dbPool.read { db in
                    let request = UserSetting.filter(UserSetting.keyColumn == key)
                    sqliteSetting = try request.fetchOne(db)
                }
                promise.succeed(value: sqliteSetting)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func save(
        userSetting: RuuviUserSetting
    ) -> Future<RuuviUserSetting, RuuviPersistenceError> {
        let promise = Promise<RuuviUserSetting, RuuviPersistenceError>()
        let database = database
        writeQueue.async {
            do {
                try database.dbPool.write { db in
                    try userSetting.sqlite.save(db)
                }
                promise.succeed(value: userSetting)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func save(
        userSettings: [RuuviUserSetting]
    ) -> Future<[RuuviUserSetting], RuuviPersistenceError> {
        let promise = Promise<[RuuviUserSetting], RuuviPersistenceError>()
        let database = database
        writeQueue.async {
            do {
                try database.dbPool.write { db in
                    for setting in userSettings {
                        try setting.sqlite.save(db)
                    }
                }
                promise.succeed(value: userSettings)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    public func deleteUserSettings() -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        let database = database
        writeQueue.async {
            do {
                var deletedCount = 0
                try database.dbPool.write { db in
                    deletedCount = try UserSetting.deleteAll(db)
                }
                promise.succeed(value: deletedCount > 0)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    // swiftlint:disable:next function_body_length
    public func updateOffsetCorrection(
        type: OffsetCorrectionType,
        with value: Double?,
        of ruuviTag: RuuviTagSensor,
        lastOriginalRecord record: RuuviTagSensorRecord?
    ) -> Future<SensorSettings, RuuviPersistenceError> {
        let promise = Promise<SensorSettings, RuuviPersistenceError>()
        assert(ruuviTag.macId != nil)
        do {
            let settings: Settings = try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                var isAddNewRecord = true
                var sqliteSensorSettings = Settings(
                    luid: normalizedTag.luid,
                    macId: normalizedTag.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil
                )
                let request = Settings.filter(
                    (
                        normalizedTag.luid?.value != nil && Settings.luidColumn == normalizedTag.luid?.value
                    )
                    || (
                        normalizedTag.macId?.value != nil && Settings.macIdColumn.like(
                            "%\(normalizedTag.macId!.value.lastThreeBytes)"
                        )
                    )
                )
                if let existingSettings = try request.fetchOne(db) {
                    sqliteSensorSettings = existingSettings
                    isAddNewRecord = false
                }

                switch type {
                case .humidity:
                    sqliteSensorSettings.humidityOffset = value
                case .pressure:
                    sqliteSensorSettings.pressureOffset = value
                default:
                    sqliteSensorSettings.temperatureOffset = value
                }

                if isAddNewRecord {
                    try sqliteSensorSettings.insert(db)
                } else {
                    try sqliteSensorSettings.update(db)
                }

                if let sqliteSensorRecord = record {
                    let normalizedRecord = try normalizedRecord(sqliteSensorRecord, db: db)
                    try normalizedRecord.sqlite.insert(db)
                }

                return sqliteSensorSettings
            }

            promise.succeed(value: settings)
        } catch let e {
            promise.fail(error: .grdb(e))
        }

        return promise.future
    }

    // swiftlint:disable:next function_body_length
    public func updateDisplaySettings(
        for ruuviTag: RuuviTagSensor,
        displayOrder: [String]?,
        defaultDisplayOrder: Bool?,
        displayOrderLastUpdated: Date?,
        defaultDisplayOrderLastUpdated: Date?
    ) -> Future<SensorSettings, RuuviPersistenceError> {
        let promise = Promise<SensorSettings, RuuviPersistenceError>()
        do {
            let settings: Settings = try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                var seed = Settings(
                    luid: normalizedTag.luid,
                    macId: normalizedTag.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil
                )
                seed.displayOrder = displayOrder
                seed.defaultDisplayOrder = defaultDisplayOrder
                seed.displayOrderLastUpdated = displayOrderLastUpdated
                seed.defaultDisplayOrderLastUpdated = defaultDisplayOrderLastUpdated

                try db.execute(sql: """
                INSERT INTO \(Settings.databaseTableName)
                    (\(Settings.idColumn.name), \(Settings.luidColumn.name), \(Settings.macIdColumn.name),
                     \(Settings.displayOrderColumn.name), \(Settings.defaultDisplayOrderColumn.name),
                     \(Settings.displayOrderLastUpdatedColumn.name),
                     \(Settings.defaultDisplayOrderLastUpdatedColumn.name))
                VALUES (:id, :luid, :macId, :displayOrder, :defaultDisplayOrder,
                        :displayOrderLastUpdated, :defaultDisplayOrderLastUpdated)
                ON CONFLICT(\(Settings.idColumn.name)) DO UPDATE SET
                    \(Settings.displayOrderColumn.name) = excluded.\(Settings.displayOrderColumn.name),
                    \(Settings.defaultDisplayOrderColumn.name) = excluded.\(Settings.defaultDisplayOrderColumn.name),
                    \(Settings.displayOrderLastUpdatedColumn.name)
                        = excluded.\(Settings.displayOrderLastUpdatedColumn.name),
                    \(Settings.defaultDisplayOrderLastUpdatedColumn.name)
                        = excluded.\(Settings.defaultDisplayOrderLastUpdatedColumn.name),
                    \(Settings.luidColumn.name) = COALESCE(excluded.\(Settings.luidColumn.name),
                        \(Settings.databaseTableName).\(Settings.luidColumn.name)),
                    \(Settings.macIdColumn.name) = COALESCE(excluded.\(Settings.macIdColumn.name),
                        \(Settings.databaseTableName).\(Settings.macIdColumn.name))
                """, arguments: [
                    "id": seed.id,
                    "luid": normalizedTag.luid?.value,
                    "macId": normalizedTag.macId?.value,
                    "displayOrder": SensorSettingsSQLite.encodeDisplayOrder(displayOrder),
                    "defaultDisplayOrder": defaultDisplayOrder,
                    "displayOrderLastUpdated": displayOrderLastUpdated,
                    "defaultDisplayOrderLastUpdated": defaultDisplayOrderLastUpdated,
                ])

                let request = Settings.filter(Settings.idColumn == seed.id)
                if let updated = try request.fetchOne(db) {
                    return updated
                } else {
                    return seed
                }
            }
            promise.succeed(value: settings)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func updateDescription(
        for ruuviTag: RuuviTagSensor,
        description: String?,
        descriptionLastUpdated: Date?
    ) -> Future<SensorSettings, RuuviPersistenceError> {
        let promise = Promise<SensorSettings, RuuviPersistenceError>()
        do {
            let settings: Settings = try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                var seed = Settings(
                    luid: normalizedTag.luid,
                    macId: normalizedTag.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil
                )
                seed.description = description
                seed.descriptionLastUpdated = descriptionLastUpdated

                try db.execute(sql: """
                INSERT INTO \(Settings.databaseTableName)
                    (\(Settings.idColumn.name), \(Settings.luidColumn.name), \(Settings.macIdColumn.name),
                     \(Settings.descriptionColumn.name), \(Settings.descriptionLastUpdatedColumn.name))
                VALUES (:id, :luid, :macId, :description, :descriptionLastUpdated)
                ON CONFLICT(\(Settings.idColumn.name)) DO UPDATE SET
                    \(Settings.descriptionColumn.name) = excluded.\(Settings.descriptionColumn.name),
                    \(Settings.descriptionLastUpdatedColumn.name)
                        = excluded.\(Settings.descriptionLastUpdatedColumn.name),
                    \(Settings.luidColumn.name) = COALESCE(excluded.\(Settings.luidColumn.name),
                        \(Settings.databaseTableName).\(Settings.luidColumn.name)),
                    \(Settings.macIdColumn.name) = COALESCE(excluded.\(Settings.macIdColumn.name),
                        \(Settings.databaseTableName).\(Settings.macIdColumn.name))
                """, arguments: [
                    "id": seed.id,
                    "luid": normalizedTag.luid?.value,
                    "macId": normalizedTag.macId?.value,
                    "description": description,
                    "descriptionLastUpdated": descriptionLastUpdated,
                ])

                let request = Settings.filter(Settings.idColumn == seed.id)
                if let updated = try request.fetchOne(db) {
                    return updated
                } else {
                    return seed
                }
            }
            promise.succeed(value: settings)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func deleteOffsetCorrection(ruuviTag: RuuviTagSensor) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(ruuviTag.macId != nil)
        do {
            var success = false
            try database.dbPool.write { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                let request = Settings.filter(
                    (
                        normalizedTag.luid?.value != nil && Settings.luidColumn == normalizedTag.luid?.value
                    )
                    || (
                        normalizedTag.macId?.value != nil && Settings.macIdColumn.like(
                            "%\(normalizedTag.macId!.value.lastThreeBytes)"
                        )
                    )
                )
                let sensorSettings: Settings? = try request.fetchOne(db)
                if let notNullSensorSettings = sensorSettings {
                    success = try notNullSensorSettings.delete(db)
                }
            }
            promise.succeed(value: success)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func deleteSensorSettings(
        _ ruuviTag: RuuviTagSensor
    ) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            let deletedCount = try database.dbPool.write { db -> Int in
                let settingsId = SensorSettingsStruct(
                    luid: ruuviTag.luid,
                    macId: ruuviTag.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil,
                ).id

                var filter = Settings.idColumn == settingsId

                if let luidValue = ruuviTag.luid?.value {
                    filter = filter || Settings.luidColumn == luidValue
                }

                if let macValue = ruuviTag.macId?.value {
                    filter = filter || Settings.macIdColumn == macValue
                    filter = filter || Settings.macIdColumn.like("%\(macValue.lastThreeBytes)")
                }

                let request = Settings.filter(filter)
                return try request.deleteAll(db)
            }
            promise.succeed(value: deletedCount > 0)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func cleanupDBSpace() -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            try database.dbPool.vacuum()
            promise.succeed(value: true)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    // MARK: - Queued cloud requests

    @discardableResult
    public func readQueuedRequests()
    -> Future<[RuuviCloudQueuedRequest], RuuviPersistenceError> {
        let promise = Promise<[RuuviCloudQueuedRequest], RuuviPersistenceError>()
        readQueue.async { [weak self] in
            var sqliteEntities = [RuuviCloudQueuedRequest]()
            do {
                try self?.database.dbPool.read { db in
                    let request = QueuedRequest.order(QueuedRequest.requestDateColumn)
                    sqliteEntities = try request.fetchAll(db)
                }
                promise.succeed(value: sqliteEntities.map { $0 })
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    @discardableResult
    public func readQueuedRequests(
        for key: String
    ) -> Future<[RuuviCloudQueuedRequest], RuuviPersistenceError> {
        let promise = Promise<[RuuviCloudQueuedRequest], RuuviPersistenceError>()
        readQueuedRequests().on(success: { reqs in
            let requests = reqs.filter { req in
                req.uniqueKey != nil && req.uniqueKey == key
            }
            promise.succeed(value: requests)
        }, failure: { error in
            promise.fail(error: .grdb(error))
        })
        return promise.future
    }

    @discardableResult
    public func readQueuedRequests(
        for type: RuuviCloudQueuedRequestType
    ) -> Future<[RuuviCloudQueuedRequest], RuuviPersistenceError> {
        let promise = Promise<[RuuviCloudQueuedRequest], RuuviPersistenceError>()
        readQueuedRequests().on(success: { reqs in
            let requests = reqs.filter { req in
                req.type != nil && req.type == type
            }
            promise.succeed(value: requests)
        }, failure: { error in
            promise.fail(error: .grdb(error))
        })
        return promise.future
    }

    @discardableResult
    public func createQueuedRequest(
        _ request: RuuviCloudQueuedRequest
    ) -> Future<Bool, RuuviPersistenceError> {
        let result = Promise<Bool, RuuviPersistenceError>()
        writeQueue.async {
            do {
                try self.database.dbPool.write { db in
                    let existing = try self.existingQueuedRequest(matching: request, in: db)
                    if let existing {
                        // A delayed failure from an older selection must not replace the newer retry.
                        if request.type == .uploadImage,
                           let savedDate = existing.requestDate,
                           savedDate > (request.requestDate ?? .distantPast) { return }
                        let entity = QueuedRequest(
                            id: existing.id, type: request.type, status: request.status,
                            uniqueKey: request.uniqueKey, requestDate: request.requestDate,
                            successDate: request.successDate, attempts: (existing.attempts ?? 0) + 1,
                            requestBodyData: request.requestBodyData, additionalData: request.additionalData
                        )
                        try entity.update(db)
                    } else {
                        try request.sqlite.insert(db)
                    }
                }
                result.succeed(value: true)
            } catch {
                result.fail(error: .grdb(error))
            }
        }
        return result.future
    }

    private func existingQueuedRequest(matching request: RuuviCloudQueuedRequest, in db: Database) throws
    -> QueuedRequest? {
        try QueuedRequest.fetchAll(db).first {
            $0.uniqueKey != nil && $0.uniqueKey == request.uniqueKey && $0.type == request.type
        }
    }

    @discardableResult
    public func deleteQueuedRequest(
        _ request: RuuviCloudQueuedRequest
    ) -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        assert(request.id != nil)
        let entity = QueuedRequest(
            id: request.id,
            type: request.type,
            status: request.status,
            uniqueKey: request.uniqueKey,
            requestDate: request.requestDate,
            successDate: request.successDate,
            attempts: request.attempts,
            requestBodyData: request.requestBodyData,
            additionalData: request.additionalData
        )
        // Preserve invocation order with queued upserts and image acknowledgements.
        writeQueue.async {
            do {
                var success = false
                try self.database.dbPool.write { db in
                    if request.type == .uploadImage,
                       let current = try QueuedRequest.fetchOne(db, key: request.id),
                       current.requestDate != request.requestDate
                        || current.requestBodyData != request.requestBodyData
                        || current.additionalData != request.additionalData {
                        return
                    }
                    success = try entity.delete(db)
                }
                promise.succeed(value: success)
            } catch {
                promise.fail(error: .grdb(error))
            }
        }
        return promise.future
    }

    /// Acknowledge only this version and older retries, atomically with respect to queue upserts.
    public func deleteQueuedImageUploads(
        for macId: MACIdentifier, through date: Date?
    ) -> Future<Bool, RuuviPersistenceError> {
        let result = Promise<Bool, RuuviPersistenceError>()
        writeQueue.async {
            do {
                let removed = try self.database.dbPool.write { db in
                    try self.deleteImageRetries(for: macId, through: date, in: db)
                }
                result.succeed(value: removed)
            } catch {
                result.fail(error: .grdb(error))
            }
        }
        return result.future
    }

    private func deleteImageRetries(for macId: MACIdentifier, through date: Date?, in db: Database) throws -> Bool {
        let rows = try Row.fetchAll(db, QueuedRequest
            .select(QueuedRequest.idColumn, QueuedRequest.uniqueKeyColumn, QueuedRequest.requestDateColumn)
            .filter(QueuedRequest.typeColumn == RuuviCloudQueuedRequestType.uploadImage.rawValue))
        var removed = false
        for row in rows {
            guard let key: String = row[QueuedRequest.uniqueKeyColumn], key.hasSuffix("-uploadImage"),
                  String(key.dropLast("-uploadImage".count)).isLast3BytesEqual(to: macId.value) else { continue }
            let queuedDate: Date? = row[QueuedRequest.requestDateColumn]
            if let date, let queuedDate, queuedDate.timeIntervalSince(date) > 0.001 { continue }
            let id: Int64 = row[QueuedRequest.idColumn]
            removed = try QueuedRequest.deleteOne(db, key: id) || removed
        }
        return removed
    }

    @discardableResult
    public func deleteQueuedRequests() -> Future<Bool, RuuviPersistenceError> {
        let promise = Promise<Bool, RuuviPersistenceError>()
        do {
            var deletedCount = 0
            try database.dbPool.write { db in
                deletedCount = try QueuedRequest.deleteAll(db)
            }
            promise.succeed(value: deletedCount > 0)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    // MARK: - Subscription
    public func save(
        subscription: CloudSensorSubscription
    ) -> Future<CloudSensorSubscription, RuuviPersistenceError> {
        let promise = Promise<CloudSensorSubscription, RuuviPersistenceError>()
        do {
            try database.dbPool.write { db in
                try subscription.sqlite.save(db)
            }
            promise.succeed(value: subscription)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }

    public func readSensorSubscriptionSettings(
        _ ruuviTag: RuuviTagSensor
    ) -> Future<CloudSensorSubscription?, RuuviPersistenceError> {
        let promise = Promise<CloudSensorSubscription?, RuuviPersistenceError>()
        do {
            var sqliteSensorSettings: CloudSensorSubscription?
            try database.dbPool.read { db in
                let normalizedTag = try normalizedSensor(ruuviTag, db: db)
                let request = SensorSubscription.filter(
                    normalizedTag.macId?.value != nil
                    && SensorSubscription.macIdColumn == normalizedTag.macId?.value
                )
                sqliteSensorSettings = try request.fetchOne(db)
            }
            promise.succeed(value: sqliteSensorSettings)
        } catch {
            promise.fail(error: .grdb(error))
        }
        return promise.future
    }
}

// MARK: - Private

extension RuuviPersistenceSQLite {
    private func normalizedSensor(
        _ sensor: RuuviTagSensor,
        db: Database
    ) throws -> RuuviTagSensor {
        guard
            let normalizedMac = try normalizedMacId(
                macId: sensor.macId,
                luid: sensor.luid,
                db: db
            ),
            let currentMac = sensor.macId
        else {
            return sensor
        }

        if currentMac.value == normalizedMac.value {
            return sensor
        }

        if currentMac.value.isLast3BytesEqual(to: normalizedMac.value) {
            return sensor.with(macId: normalizedMac)
        }

        return sensor
    }

    private func normalizedRecord(
        _ record: RuuviTagSensorRecord,
        db: Database
    ) throws -> RuuviTagSensorRecord {
        guard
            let normalizedMac = try normalizedMacId(
                macId: record.macId,
                luid: record.luid,
                db: db
            ),
            let currentMac = record.macId
        else {
            return record
        }

        if currentMac.value == normalizedMac.value {
            return record
        }

        if currentMac.value.isLast3BytesEqual(to: normalizedMac.value) {
            return record.with(macId: normalizedMac)
        }

        return record
    }

    private func normalizedMacId(
        macId: MACIdentifier?,
        luid: LocalIdentifier?,
        db: Database
    ) throws -> MACIdentifier? {
        guard let macId else {
            return nil
        }

        if let luid,
           let existing = try Entity
            .filter(Entity.luidColumn == luid.value)
            .fetchOne(db)?.macId {
            return existing
        }

        if let existingExact = try Entity
            .filter(Entity.macColumn == macId.value)
            .fetchOne(db)?.macId {
            return existingExact
        }

        let candidates = try fetchCandidateMacsMatchingSuffix(of: macId, db: db)
        if candidates.count == 1 {
            return candidates[0]
        }

        return macId
    }

    private func fetchCandidateMacsMatchingSuffix(
        of macId: MACIdentifier,
        db: Database
    ) throws -> [MACIdentifier] {
        var matches = [MACIdentifier]()
        let suffix = macId.value.lastThreeBytes

        if !suffix.isEmpty {
            let likeMatches = try Entity
                .filter(Entity.macColumn.like("%\(suffix)"))
                .fetchAll(db)
                .compactMap(\.macId)
                .filter { $0.value.isLast3BytesEqual(to: macId.value) }
            matches.append(contentsOf: likeMatches)
        }

        if matches.isEmpty {
            let allMatches = try Entity
                .fetchAll(db)
                .compactMap(\.macId)
                .filter { $0.value.isLast3BytesEqual(to: macId.value) }
            matches.append(contentsOf: allMatches)
        }

        return matches
    }
}

private extension String {
    /// Returns the last 3 bytes of a MAC address (e.g., "DD:EE:FF" from "AA:BB:CC:DD:EE:FF")
    var lastThreeBytes: String {
        let components = self.components(separatedBy: ":")
        guard components.count >= 3 else { return self }
        return components.suffix(3).joined(separator: ":")
    }
}

private extension Optional where Wrapped == String {
    var lastThreeBytes: String? {
        self?.lastThreeBytes
    }
}

// swiftlint:enable file_length type_body_length
