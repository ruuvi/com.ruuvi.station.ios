#if SWIFT_PACKAGE
import RuuviService
#endif
import Foundation
import Future
import RuuviCloud
import RuuviLocal
import RuuviOntology
import RuuviPool
import RuuviRepository
import RuuviStorage
import UIKit
// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
public final class RuuviServiceCloudSyncImpl: RuuviServiceCloudSync {
    private let ruuviStorage: RuuviStorage
    private let ruuviCloud: RuuviCloud
    private let ruuviPool: RuuviPool
    private var ruuviLocalSettings: RuuviLocalSettings
    private var ruuviLocalSyncState: RuuviLocalSyncState
    private let ruuviLocalImages: RuuviLocalImages
    private let ruuviRepository: RuuviRepository
    private let ruuviLocalIDs: RuuviLocalIDs
    private let alertService: RuuviServiceAlert
    private let cloudSyncedUserSettingsStore: CloudSyncedUserSettingsStore

    private let imageSync: SensorImageSync

    // Private property to keep track of ongoing history sync
    private var ongoingHistorySyncs: Set<AnyRuuviTagSensor> = []

    public init(
        ruuviStorage: RuuviStorage,
        ruuviCloud: RuuviCloud,
        ruuviPool: RuuviPool,
        ruuviLocalSettings: RuuviLocalSettings,
        ruuviLocalSyncState: RuuviLocalSyncState,
        ruuviLocalImages: RuuviLocalImages,
        ruuviRepository: RuuviRepository,
        ruuviLocalIDs: RuuviLocalIDs,
        ruuviAlertService: RuuviServiceAlert
    ) {
        imageSync = SensorImageSync(images: ruuviLocalImages, cloud: ruuviCloud)
        self.ruuviStorage = ruuviStorage
        self.ruuviCloud = ruuviCloud
        self.ruuviPool = ruuviPool
        self.ruuviLocalSettings = ruuviLocalSettings
        self.ruuviLocalSyncState = ruuviLocalSyncState
        self.ruuviLocalImages = ruuviLocalImages
        self.ruuviRepository = ruuviRepository
        self.ruuviLocalIDs = ruuviLocalIDs
        alertService = ruuviAlertService
        cloudSyncedUserSettingsStore = CloudSyncedUserSettingsStore(
            storage: ruuviStorage,
            localSettings: ruuviLocalSettings
        )
    }

    @discardableResult
    public func syncSettings() -> Future<RuuviCloudSettings, RuuviServiceError> {
        let promise = Promise<RuuviCloudSettings, RuuviServiceError>()
        let profileLanguageAtStart = ruuviLocalSettings.cloudProfileLanguageCode
        let localUserSettings = cloudSyncedUserSettingsStore.readWithFallback()
        let cloudSettings = ruuviCloud.getCloudSettings()
            .mapError { RuuviServiceError.ruuviCloud($0) }

        // Marketing consent is not required for authentication or cloud sync.
        ruuviCloud.getMarketingConsent()
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] marketingConsent in
                self?.ruuviLocalSettings.marketingPreference = marketingConsent.consent
            })

        Future.zip(localUserSettings, cloudSettings)
            .observe(on: .main)
            .on(success: { [weak self] result in
                let (localUserSettings, cloudSettings) = result
                guard let cloudSettings, let sSelf = self else { return }
                sSelf.syncUserSettings(
                    localUserSettings: localUserSettings,
                    cloudSettings: cloudSettings,
                    profileLanguageAtStart: profileLanguageAtStart
                )
                promise.succeed(value: cloudSettings)
            }, failure: { [weak self] error in
                switch error {
                case .ruuviCloud(.api(.api(.erUnauthorized))):
                    self?.postNotification()
                default:
                    promise.fail(error: error)
                }
            })
        return promise.future
    }

    @discardableResult
    public func syncImage(sensor: CloudSensor) -> Future<URL, RuuviServiceError> {
        ruuviStorage.readAll().mapError { RuuviServiceError.ruuviStorage($0) }.flatMap { locals in
            let local = locals.first { $0.id.isLast3BytesEqual(to: sensor.id) } ?? sensor.ruuviTagSensor.any
            return self.imageSync.download(local: local, remote: sensor)
        }
    }

    @discardableResult
    public func syncAll() -> Future<Set<AnyRuuviTagSensor>, RuuviServiceError> {
        let promise = Promise<Set<AnyRuuviTagSensor>, RuuviServiceError>()

        // IMPORTANT: Execute pending requests FIRST, then sync.
        // We must wait for queued requests to complete before fetching from cloud,
        // otherwise the cloud data will be stale (e.g., old sensor name) and
        // overwrite the local changes the user made while offline.
        // We continue with sync regardless of whether queued requests succeed or fail.
        executePendingRequests()
            .observe(on: .global(qos: .utility))
            .on(completion: { [weak self] in
                guard let self else { return }
                // Only start syncing AFTER queued requests attempt completes
                // (regardless of success/failure)
                let settings = self.syncSettings()
                let pendingOffsets = self.pendingOffsetUpdates()

                pendingOffsets
                    .observe(on: .global(qos: .utility))
                    .on(success: { pendingOffsets in
                        let sensors = self.syncSensors(
                            pendingOffsetUpdates: pendingOffsets
                        )
                        settings
                            .observe(on: .global(qos: .utility))
                            .on(success: { _ in
                                sensors
                                    .observe(on: .global(qos: .utility))
                                    .on(success: { [weak self] updatedSensors in
                                        self?.ruuviLocalSyncState.setSyncDate(Date())
                                        promise.succeed(value: updatedSensors)
                                    }, failure: { error in
                                        promise.fail(error: error)
                                    })
                            }, failure: { error in
                                promise.fail(error: error)
                            })
                    }, failure: { error in
                        promise.fail(error: error)
                    })
            })
        return promise.future
    }

    @discardableResult
    public func refreshLatestRecord() -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        ruuviLocalSyncState.setSyncStatus(.syncing)
        pendingOffsetUpdates()
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] pendingOffsets in
                guard let self else { return }
                self.syncSensors(pendingOffsetUpdates: pendingOffsets)
                    .observe(on: .global(qos: .utility))
                    .on(success: { [weak self] _ in
                        self?.ruuviLocalSyncState.setSyncStatus(.complete)
                        self?.ruuviLocalSyncState.setSyncDate(Date())
                        promise.succeed(value: true)
                    }, failure: { [weak self] error in
                        self?.ruuviLocalSyncState.setSyncStatus(.onError)
                        promise.fail(error: error)
                    }, completion: { [weak self] in
                        self?.ruuviLocalSyncState.setSyncStatus(.none)
                    })
            }, failure: { [weak self] error in
                self?.ruuviLocalSyncState.setSyncStatus(.onError)
                promise.fail(error: error)
                self?.ruuviLocalSyncState.setSyncStatus(.none)
            })
        return promise.future
    }

    @discardableResult
    public func syncAllRecords() -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        ruuviLocalSettings.isSyncing = true
        ruuviLocalSyncState.setSyncStatus(.syncing)
        let syncAll = syncAll()
        syncAll
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] _ in
                self?.ruuviLocalSyncState.setSyncStatus(.complete)
                promise.succeed(value: true)
            }, failure: { [weak self] error in
                self?.ruuviLocalSyncState.setSyncStatus(.onError)
                promise.fail(error: error)
            }, completion: { [weak self] in
                self?.ruuviLocalSyncState.setSyncStatus(.none)
                self?.ruuviLocalSettings.isSyncing = false
            })
        return promise.future
    }

    public func executePendingRequests() -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        ruuviStorage.readQueuedRequests()
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] requests in
                guard requests.count > 0
                else {
                    return promise.succeed(value: true)
                }

                guard let self else { return promise.succeed(value: true) }
                self.executePendingRequests(requests, completion: promise)
            }, failure: { _ in
                // Pending-request storage should not prevent fresh cloud data from syncing.
                promise.succeed(value: true)
            })
        return promise.future
    }

    private func executePendingRequests(
        _ requests: [RuuviCloudQueuedRequest], completion: Promise<Bool, RuuviServiceError>
    ) {
        let queuedRequests = requests.filter { $0.type != .uploadImage }.map(executeAndRemoveQueuedRequest)
        let queuedImages = requests.filter { $0.type == .uploadImage }
        Future.zip(queuedRequests).on(completion: {
            self.syncQueuedImages(queuedImages).on(completion: { completion.succeed(value: true) })
        })
    }

    private func pendingOffsetUpdates()
    -> Future<Set<QueuedOffsetUpdate>?, RuuviServiceError> {
        let promise = Promise<Set<QueuedOffsetUpdate>?, RuuviServiceError>()
        ruuviStorage.readQueuedRequests(for: .sensor)
            .observe(on: .global(qos: .utility))
            .on(success: { requests in
                let decoder = JSONDecoder()
                let updates = requests.reduce(into: Set<QueuedOffsetUpdate>()) { result, request in
                    guard let data = request.requestBodyData,
                          let update = try? decoder.decode(
                            QueuedSensorUpdateRequest.self,
                            from: data
                          ) else { return }

                    if update.offsetTemperature != nil {
                        result.insert(QueuedOffsetUpdate(sensorID: update.sensor, type: .temperature))
                    }
                    if update.offsetHumidity != nil {
                        result.insert(QueuedOffsetUpdate(sensorID: update.sensor, type: .humidity))
                    }
                    if update.offsetPressure != nil {
                        result.insert(QueuedOffsetUpdate(sensorID: update.sensor, type: .pressure))
                    }
                }
                promise.succeed(value: updates)
            }, failure: { _ in
                // Unknown queue state is not safe for offset reconciliation, but it should not
                // prevent unrelated sensor data from syncing.
                promise.succeed(value: nil)
            })
        return promise.future
    }

    // swiftlint:disable:next function_body_length
    private func offsetSyncs(
        cloudSensors: [CloudSensor],
        localSensors: [AnyRuuviTagSensor],
        updatedSensors: Set<AnyRuuviTagSensor>,
        pendingOffsetUpdates: Set<QueuedOffsetUpdate>?
    ) -> [Future<SensorSettings, RuuviPoolError>] {
        guard let pendingOffsetUpdates else { return [] }
        return cloudSensors.compactMap { [weak self] cloudSensor in
            guard let self else { return nil }
            let matchedSensor = updatedSensors.first(where: {
                cloudSensor.id.isLast3BytesEqual(to: $0.id)
            }) ?? localSensors.first(where: {
                cloudSensor.id.isLast3BytesEqual(to: $0.id)
            })

            guard let sensor = matchedSensor else {
                return nil
            }

            let promise = Promise<SensorSettings, RuuviPoolError>()

            let fallbackSettings: (SensorSettings?) -> SensorSettings = { localSettings in
                localSettings ?? SensorSettingsStruct(
                    luid: sensor.luid,
                    macId: sensor.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil
                )
            }

            func handle(localSettings: SensorSettings?) {
                var updates = [Future<SensorSettings, RuuviPoolError>]()

                func reconcile(
                    type: OffsetCorrectionType,
                    queuedType: QueuedOffsetType,
                    localValue: Double?,
                    cloudValue: Double?
                ) {
                    let hasPendingUpdate = pendingOffsetUpdates.contains { update in
                        update.type == queuedType
                            && cloudSensor.id.isLast3BytesEqual(to: update.sensorID)
                    }
                    guard SyncCollisionResolver.resolveOffset(
                        localValue: localValue,
                        cloudValue: cloudValue,
                        hasPendingLocalUpdate: hasPendingUpdate
                    ) == .updateLocal else { return }

                    updates.append(
                        self.ruuviPool.updateOffsetCorrection(
                            type: type,
                            with: cloudValue,
                            of: sensor
                        )
                    )
                }

                reconcile(
                    type: .temperature,
                    queuedType: .temperature,
                    localValue: localSettings?.temperatureOffset,
                    cloudValue: cloudSensor.offsetTemperature
                )
                reconcile(
                    type: .humidity,
                    queuedType: .humidity,
                    localValue: localSettings?.humidityOffset,
                    cloudValue: cloudSensor.offsetHumidity.map { $0 / 100 }
                )
                reconcile(
                    type: .pressure,
                    queuedType: .pressure,
                    localValue: localSettings?.pressureOffset,
                    cloudValue: cloudSensor.offsetPressure.map { $0 / 100 }
                )

                Future.zip(updates)
                    .on(success: { settings in
                        promise.succeed(value: settings.last ?? fallbackSettings(localSettings))
                    }, failure: { error in
                        promise.fail(error: error)
                    })
            }

            ruuviStorage.readSensorSettings(sensor)
                .observe(on: .global(qos: .utility))
                .on(success: { settings in
                    handle(localSettings: settings)
                }, failure: { _ in
                    // Preserve possible local intent when settings cannot be read, while allowing
                    // reconciliation for other sensors to continue.
                    promise.succeed(value: fallbackSettings(nil))
                })

            return promise.future
        }
    }

    // swiftlint:disable:next function_body_length
    private func displaySettingsSyncs(
        denseSensors: [RuuviCloudSensorDense]
    ) -> [Future<SensorSettings, RuuviPoolError>] {
        denseSensors.compactMap { [weak self] denseSensor in
            guard let self else { return nil }
            guard let sensorSettings = denseSensor.settings else {
                return nil
            }

            let sensor = denseSensor.sensor.ruuviTagSensor
            let promise = Promise<SensorSettings, RuuviPoolError>()

            let fallbackSettings: (SensorSettings?) -> SensorSettings = { localSettings in
                localSettings ?? SensorSettingsStruct(
                    luid: sensor.luid,
                    macId: sensor.macId,
                    temperatureOffset: nil,
                    humidityOffset: nil,
                    pressureOffset: nil
                )
            }

            // swiftlint:disable:next function_body_length
            func handle(localSettings: SensorSettings?) {
                let displayOrderAction = SyncCollisionResolver.resolve(
                    localTimestamp: localSettings?.displayOrderLastUpdated,
                    cloudTimestamp: sensorSettings.displayOrderLastUpdated,
                    preferCloudWhenBothTimestampsMissing: true
                )

                let defaultOrderAction = SyncCollisionResolver.resolve(
                    localTimestamp: localSettings?.defaultDisplayOrderLastUpdated,
                    cloudTimestamp: sensorSettings.defaultDisplayOrderLastUpdated,
                    preferCloudWhenBothTimestampsMissing: true
                )

                let descriptionAction = SyncCollisionResolver.resolve(
                    localTimestamp: localSettings?.descriptionLastUpdated,
                    cloudTimestamp: sensorSettings.descriptionLastUpdated,
                    preferCloudWhenBothTimestampsMissing: true
                )

                let queueDisplayOrder = displayOrderAction == .keepLocalAndQueue
                    ? localSettings?.displayOrder
                    : nil
                let queueDefaultDisplayOrder = defaultOrderAction == .keepLocalAndQueue
                    ? localSettings?.defaultDisplayOrder
                    : nil
                let shouldQueueDescription = descriptionAction == .keepLocalAndQueue
                let queueDescription = shouldQueueDescription
                    ? localSettings?.description
                    : nil

                if queueDisplayOrder != nil || queueDefaultDisplayOrder != nil || shouldQueueDescription {
                    self.queueDisplaySettingsToCloud(
                        sensor: sensor,
                        displayOrder: queueDisplayOrder,
                        defaultDisplayOrder: queueDefaultDisplayOrder,
                        description: queueDescription,
                        includesDescription: shouldQueueDescription
                    )
                }

                guard displayOrderAction == .updateLocal
                    || defaultOrderAction == .updateLocal
                    || descriptionAction == .updateLocal else {
                    promise.succeed(value: fallbackSettings(localSettings))
                    return
                }

                let resolvedDisplayOrder = displayOrderAction == .updateLocal
                    ? sensorSettings.displayOrderCodes
                    : localSettings?.displayOrder
                let resolvedDisplayOrderLastUpdated = displayOrderAction == .updateLocal
                    ? sensorSettings.displayOrderLastUpdated
                    : localSettings?.displayOrderLastUpdated

                let resolvedDefaultDisplayOrder = defaultOrderAction == .updateLocal
                    ? sensorSettings.defaultDisplayOrder
                    : localSettings?.defaultDisplayOrder
                let resolvedDefaultDisplayOrderLastUpdated = defaultOrderAction == .updateLocal
                    ? sensorSettings.defaultDisplayOrderLastUpdated
                    : localSettings?.defaultDisplayOrderLastUpdated
                let resolvedDescription = descriptionAction == .updateLocal
                    ? sensorSettings.description
                    : localSettings?.description
                let resolvedDescriptionLastUpdated = descriptionAction == .updateLocal
                    ? sensorSettings.descriptionLastUpdated
                    : localSettings?.descriptionLastUpdated

                var updates = [Future<SensorSettings, RuuviPoolError>]()

                if displayOrderAction == .updateLocal || defaultOrderAction == .updateLocal {
                    updates.append(
                        self.ruuviPool.updateDisplaySettings(
                            for: sensor,
                            displayOrder: resolvedDisplayOrder,
                            defaultDisplayOrder: resolvedDefaultDisplayOrder,
                            displayOrderLastUpdated: resolvedDisplayOrderLastUpdated,
                            defaultDisplayOrderLastUpdated: resolvedDefaultDisplayOrderLastUpdated
                        )
                    )
                }

                if descriptionAction == .updateLocal {
                    updates.append(
                        self.ruuviPool.updateDescription(
                            for: sensor,
                            description: resolvedDescription,
                            descriptionLastUpdated: resolvedDescriptionLastUpdated
                        )
                    )
                }

                Future.zip(updates)
                    .on(success: { settings in
                        if let last = settings.last {
                            promise.succeed(value: last)
                        } else {
                            promise.succeed(value: fallbackSettings(localSettings))
                        }
                    }, failure: { error in
                        promise.fail(error: error)
                    })
            }

            ruuviStorage.readSensorSettings(sensor)
                .observe(on: .global(qos: .utility))
                .on(success: { settings in
                    handle(localSettings: settings)
                }, failure: { _ in
                    handle(localSettings: nil)
                })

            return promise.future
        }
    }

    private func subscriptionSyncs(
        cloudSensors: [RuuviCloudSensorDense]
    ) -> [Future<CloudSensorSubscription, RuuviPoolError>] {
        let pool = ruuviPool
        let subscriptions = cloudSensors.compactMap { cloudSensor in
            cloudSensor.subscription?.with(macId: cloudSensor.sensor.id.mac.mac)
        }
        let syncs = subscriptions.map { subscription in
            pool.save(subscription: subscription)
        }

        return syncs
    }

    @discardableResult
    public func sync(sensor: RuuviTagSensor) -> Future<[AnyRuuviTagSensorRecord], RuuviServiceError> {
        let promise = Promise<[AnyRuuviTagSensorRecord], RuuviServiceError>()

        // Check if a history sync is already in progress for this sensor
        // and return early if so.
        if ongoingHistorySyncs.contains(sensor.any) {
            promise.succeed(value: [])
            return promise.future
        }

        guard let maxHistoryDays = sensor.maxHistoryDays, maxHistoryDays > 0 else {
            promise.succeed(value: [])
            return promise.future
        }

        let networkPruningOffset = -TimeInterval(ruuviLocalSettings.networkPruningIntervalHours * 60 * 60)
        let networkPuningDate = Date(timeIntervalSinceNow: networkPruningOffset)
        let lastSynDate = ruuviLocalSyncState.getSyncDate(for: sensor.macId)

        var syncFullHistory = false
        if let syncFull = ruuviLocalSyncState.downloadFullHistory(for: sensor.macId),
           syncFull {
            syncFullHistory = true
        }

        ruuviLocalSyncState
            .setSyncStatusHistory(.syncing, for: sensor.macId)
        ongoingHistorySyncs.insert(sensor.any)
        let since: Date = syncFullHistory ? networkPuningDate : (lastSynDate ?? networkPuningDate)
        syncRecordsOperation(for: sensor, since: since)
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] result in
                self?.ruuviLocalSyncState.setSyncStatusHistory(.complete, for: sensor.macId)
                self?.ruuviLocalSyncState.setDownloadFullHistory(for: sensor.macId, downloadFull: false)
                if let latestRecordDate = result.map(\.date).max() {
                    self?.ruuviLocalSyncState.setSyncDate(
                        latestRecordDate,
                        for: sensor.macId
                    )
                }
                promise.succeed(value: result)
            }, failure: { [weak self] error in
                self?.ruuviLocalSyncState
                    .setSyncStatusHistory(.onError, for: sensor.macId)
                promise.fail(error: error)
            }, completion: { [weak self] in
                self?.ruuviLocalSyncState
                    .setSyncStatusHistory(.none, for: sensor.macId)
                self?.ongoingHistorySyncs.remove(sensor.any)
            })
        return promise.future
    }

    @discardableResult
    public func syncAllHistory() -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()

        ruuviStorage.readAll()
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] localSensors in
                guard let sSelf = self else { return }

                // Read the latest record for each sensor asynchronously, filter sensors with history.
                let sensorHistoryFutures = localSensors.compactMap {
                    sensor -> Future<(AnyRuuviTagSensor, RuuviTagSensorRecord?), RuuviServiceError>? in

                    // Sensor should be a cloud sensor with allow max history days greater than 0.
                    // Also, the sensor should already have a measurement on the latest measurement
                    // table from database.
                    guard sensor.isCloud,
                          let maxHistoryDays = sensor.maxHistoryDays,
                          maxHistoryDays > 0 else {
                        return nil
                    }

                    // Read the latest record for the sensor
                    return sSelf.ruuviStorage.readLatest(sensor).map { record in
                        (sensor, record)
                    }.mapError({ error in
                        return .ruuviStorage(error)
                    })
                }

                Future.zip(sensorHistoryFutures)
                    .observe(on: .global(qos: .utility))
                    .on(success: { sensorRecords in
                        // Filter sensors that have no records, then sync
                        let sensorsToSync = sensorRecords
                            .filter { $0.1 != nil } // Only include sensors that have a valid record
                            .map { $0.0 } // Extract the sensors

                        let syncHistoryFutures = sensorsToSync.map { sSelf.sync(sensor: $0) }

                        // Zip all sync operations together and handle the final result
                        Future.zip(syncHistoryFutures)
                            .observe(on: .global(qos: .utility))
                            .on(success: { _ in
                                promise.succeed(value: true)
                            }, failure: { error in
                                promise.fail(error: error)
                            })
                    }, failure: { error in
                        promise.fail(error: error)
                    })
            })

        return promise.future
    }

    private lazy var syncRecordsQueue: OperationQueue = {
        var queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    private func syncRecordsOperation(
        for sensor: RuuviTagSensor,
        since: Date
    ) -> Future<[AnyRuuviTagSensorRecord], RuuviServiceError> {
        let promise = Promise<[AnyRuuviTagSensorRecord], RuuviServiceError>()
        let operation = RuuviServiceCloudSyncRecordsOperation(
            sensor: sensor,
            since: since,
            ruuviCloud: ruuviCloud,
            ruuviRepository: ruuviRepository,
            syncState: ruuviLocalSyncState,
            ruuviLocalIDs: ruuviLocalIDs
        )
        operation.completionBlock = { [unowned operation] in
            if let error = operation.error {
                promise.fail(error: error)
            } else {
                promise.succeed(value: operation.records)
            }
        }
        syncRecordsQueue.addOperation(operation)
        return promise.future
    }

    // Measurement progress must not finish merely because the parallel settings request failed.
    private func syncSensors(
        pendingOffsetUpdates: Set<QueuedOffsetUpdate>?
    ) -> Future<Set<AnyRuuviTagSensor>, RuuviServiceError> {
        CloudMeasurementSyncProgress.track {
            performSensorSync(pendingOffsetUpdates: pendingOffsetUpdates)
        }
    }

    // This method syncs the sensors, latest measurements and alerts.
    // swiftlint:disable:next function_body_length
    private func performSensorSync(
        pendingOffsetUpdates: Set<QueuedOffsetUpdate>?
    ) -> Future<Set<AnyRuuviTagSensor>, RuuviServiceError> {
        let promise = Promise<Set<AnyRuuviTagSensor>, RuuviServiceError>()

        // Set cloud sensors in syncing state
        // Skip the sensors if not claimed or cloud sensors
        ruuviStorage.readAll()
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] localSensors in
                guard let sSelf = self else { return }
                for sensor in localSensors {
                    if let macId = sensor.macId, sensor.isCloud {
                        sSelf.ruuviLocalSyncState.setSyncStatusLatestRecord(.syncing, for: macId)
                    }
                }
            })

        // Fetch data from the dense endpoint
        ruuviCloud.loadSensorsDense(
            for: nil,
            measurements: true,
            sharedToOthers: true,
            sharedToMe: true,
            alerts: true,
            settings: true
        )
        .observe(on: .global(qos: .utility))
        .on(success: { [weak self] denseSensors in
            guard let sSelf = self else { return }

            let alerts = denseSensors.compactMap { sensor in
                sensor.alerts
            }
            sSelf.alertService.sync(cloudAlerts: alerts)

            let cloudSensors = denseSensors.compactMap { sensor in
                sensor.sensor.any
            }
            let sensors = sSelf.syncSensors(
                cloudSensors: cloudSensors,
                denseSensor: denseSensors,
                pendingOffsetUpdates: pendingOffsetUpdates
            )
            sensors
                .observe(on: .global(qos: .utility))
                .on(success: { [weak self] updatedSensors in
                    guard let sSelf = self else { return }
                    let filteredDenseSensorsWithoutHistory = denseSensors.filter { sensor in
                        guard let maxHistoryDays = sensor.subscription?.maxHistoryDays
                        else {
                            return false
                        }
                        return maxHistoryDays <= 0
                    }

                    // Store the latest measurement record date for the sensors without history
                    // as the sync date. For the rest this value will be set after successful sync.
                    filteredDenseSensorsWithoutHistory.forEach { [weak self]
                        ruuviTag in
                        self?.ruuviLocalSyncState.setSyncDate(
                            ruuviTag.record?.date,
                            for: ruuviTag.sensor.ruuviTagSensor.macId
                        )
                    }

                    let syncLatestPoint = denseSensors.map {
                        sSelf.updateLatestRecord(
                            ruuviTag: $0.sensor.ruuviTagSensor,
                            cloudRecord: $0.record
                        )
                    }
                    // The latest cloud measurement dates above are current as of this sync.
                    sSelf.ruuviLocalSyncState.setCloudMeasurementSyncDate(Date())
                    let addLatestPointToHistory = denseSensors.map {
                        sSelf.addLatestRecordToHistory(
                            ruuviTag: $0.sensor.ruuviTagSensor,
                            cloudRecord: $0.record
                        )
                    }

                    // A failed write must not finish progress while sibling writes remain in flight.
                    CloudMeasurementSyncProgress.allSettled(syncLatestPoint + addLatestPointToHistory)
                        .observe(on: .global(qos: .utility))
                        .on(success: { _ in
                            promise.succeed(value: updatedSensors)
                        }, failure: { error in
                            promise.fail(error: error)
                        })
                }, failure: { error in
                    promise.fail(error: error)
                })
        }, failure: { [weak self] error in
            if case .api(.api(.erUnauthorized)) = error {
                self?.postNotification()
            }
            promise.fail(error: .ruuviCloud(error))
        })
        return promise.future
    }

    private func syncUserSettings(
        localUserSettings: [RuuviUserSetting],
        cloudSettings: RuuviCloudSettings,
        profileLanguageAtStart: String?
    ) {
        let localSettingsByKey = userSettingsByKey(localUserSettings)
        let cloudSettingsByKey = userSettingsByKey(cloudSettings.userSettings)
        var cloudSettingsToSave = [RuuviUserSetting]()

        // A stale language response must also skip the corresponding save or upload.
        func applyIfCurrent(_ setting: RuuviCloudApiSetting, _ value: RuuviUserSetting) -> Bool {
            if setting == .profileLanguageCode {
                return ruuviLocalSettings.setCloudProfileLanguageCode(
                    Language.normalizedProfileCode(value.value),
                    ifCurrent: profileLanguageAtStart
                )
            }
            setting.apply(userSetting: value, to: ruuviLocalSettings)
            return true
        }

        RuuviCloudApiSetting.cloudSyncedUserSettings.forEach { setting in
            let localSetting = localSettingsByKey[setting.key]
            let cloudSetting = cloudSettingsByKey[setting.key]
            let syncAction = setting == .profileLanguageCode
                ? profileLanguageSyncAction(localSetting: localSetting, cloudSetting: cloudSetting)
                : syncAction(localSetting: localSetting, cloudSetting: cloudSetting)

            switch syncAction {
            case .keepLocalAndQueue:
                guard let localSetting else {
                    return
                }
                // Earlier keys in this sync pass can mutate shared UserDefaults.
                // Re-apply the local winner so timestamp conflict resolution is
                // reflected in the active settings, not only in SQL.
                if setting.isAppliedFromCloud && !applyIfCurrent(setting, localSetting) { return }
                if shouldUploadLocalSetting(localSetting, over: cloudSetting) {
                    setting.upload(
                        userSetting: localSetting,
                        using: ruuviCloud
                    )
                }
            case .updateLocal:
                if let cloudSetting, applyIfCurrent(setting, cloudSetting) {
                    cloudSettingsToSave.append(cloudSetting)
                }
            case .noAction:
                guard cloudSetting == nil,
                      let fallback = setting.missingCloudUserSetting(
                          from: ruuviLocalSettings,
                          lastUpdated: UserSettingTimestamp.current()
                      ), applyIfCurrent(setting, fallback) else { return }
                setting.upload(userSetting: fallback, using: ruuviCloud)
            }
        }

        guard !cloudSettingsToSave.isEmpty else {
            return
        }
        cloudSyncedUserSettingsStore.saveSyncedSettings(cloudSettingsToSave)
            .observe(on: .global(qos: .utility))
            .on()
    }

    private func profileLanguageSyncAction(
        localSetting: RuuviUserSetting?,
        cloudSetting: RuuviUserSetting?
    ) -> SyncAction {
        guard let cloudSetting else { return localSetting == nil ? .noAction : .keepLocalAndQueue }
        if let localTimestamp = localSetting?.lastUpdated,
           localTimestamp > (cloudSetting.lastUpdated ?? .distantPast) {
            return .keepLocalAndQueue
        }
        let profileCode = Language.normalizedProfileCode(cloudSetting.value)
        if localSetting?.lastUpdated == cloudSetting.lastUpdated,
           localSetting?.value == cloudSetting.value,
           ruuviLocalSettings.cloudProfileLanguageCode == profileCode {
            return .noAction
        }
        return .updateLocal
    }

    private func syncAction(
        localSetting: RuuviUserSetting?,
        cloudSetting: RuuviUserSetting?
    ) -> SyncAction {
        SyncCollisionResolver.resolve(
            localTimestamp: localSetting?.lastUpdated,
            cloudTimestamp: cloudSetting?.lastUpdated,
            preferCloudWhenBothTimestampsMissing: cloudSetting != nil
        )
    }

    private func userSettingsByKey(
        _ userSettings: [RuuviUserSetting]
    ) -> [String: RuuviUserSetting] {
        userSettings.reduce(into: [:]) { result, userSetting in
            result[userSetting.key] = userSetting
        }
    }

    private func shouldUploadLocalSetting(
        _ localSetting: RuuviUserSetting,
        over cloudSetting: RuuviUserSetting?
    ) -> Bool {
        guard let cloudSetting else {
            return true
        }
        return localSetting.value != cloudSetting.value
    }

    private func imageSyncs(cloudSensors: [AnyCloudSensor], localSensors: [AnyRuuviTagSensor])
    -> [Future<Bool, RuuviServiceError>] {
        cloudSensors.map { remote in
            let local = localSensors.first { $0.id.isLast3BytesEqual(to: remote.id) }
                ?? remote.ruuviTagSensor.any
            return imageSync.sync(local: local, remote: remote)
        }
    }

    // swiftlint:disable:next function_body_length
    private func syncSensors(
        cloudSensors: [AnyCloudSensor],
        denseSensor: [RuuviCloudSensorDense],
        pendingOffsetUpdates: Set<QueuedOffsetUpdate>?
    ) -> Future<Set<AnyRuuviTagSensor>, RuuviServiceError> {
        let promise = Promise<Set<AnyRuuviTagSensor>, RuuviServiceError>()
        var updatedSensors = Set<AnyRuuviTagSensor>()
        var metadataSyncs = [Future<Bool, RuuviCloudError>]()
        ruuviStorage.readAll()
            .observe(on: .global(qos: .utility))
            .on(success: {
                localSensors in
                let updateSensors: [Future<Bool, RuuviPoolError>] = localSensors
                    .compactMap { localSensor in
                        if let cloudSensor = cloudSensors.first(where: {
                            $0.id.isLast3BytesEqual(to: localSensor.id)
                        }) {
                            // Resolve sync collision based on timestamps
                            let resolvedAction = SyncCollisionResolver.resolve(
                                localTimestamp: localSensor.lastUpdated,
                                cloudTimestamp: cloudSensor.lastUpdated,
                                preferCloudWhenBothTimestampsMissing: true
                            )
                            let syncAction: SyncAction = {
                                if resolvedAction == .noAction,
                                   SyncCollisionResolver.shouldRefreshCloudAuthoritativeFields(
                                       localSensor: localSensor,
                                       cloudSensor: cloudSensor
                                   ) {
                                    return .updateLocal
                                }
                                return resolvedAction
                            }()
                            switch syncAction {
                            case .updateLocal:
                                updatedSensors.insert(localSensor)
                                // Update the local sensor data with cloud data
                                // if there's a match of sensor in local storage and cloud
                                // TODO: @priyonto - Need to improve this once backend flattens and improves the plans
                                self.handleDownloadFullHistoryAfterSubscriptionChange(
                                    localSensor: localSensor,
                                    cloudSensor: cloudSensor
                                )
                                return self.ruuviPool.update(localSensor.with(cloudSensor: cloudSensor))

                            case .keepLocalAndQueue:
                                if localSensor.macId != nil {
                                    metadataSyncs.append(
                                        self.queueSensorUpdateToCloud(localSensor)
                                    )
                                }

                                self.handleDownloadFullHistoryAfterSubscriptionChange(
                                    localSensor: localSensor,
                                    cloudSensor: cloudSensor
                                )

                                guard self.shouldRefreshCloudSubscriptionFieldsForLocalNewerSensor(
                                    localSensor: localSensor,
                                    cloudSensor: cloudSensor
                                ) else {
                                    return nil
                                }

                                let refreshedSensor = self.subscriptionRefreshedSensor(
                                    localSensor: localSensor,
                                    cloudSensor: cloudSensor
                                )
                                updatedSensors.insert(refreshedSensor.any)
                                return self.ruuviPool.update(refreshedSensor)

                            case .noAction:
                                // Timestamps are equal or within tolerance - no update needed
                                return nil
                            }
                        } else {
                            // If there is a local sensor which is claimed and deleted from the cloud,
                            // delete it from local storage
                            // Otherwise keep it stored
                            if localSensor.isCloud {
                                self.ruuviLocalSyncState.setDownloadFullHistory(
                                    for: localSensor.macId,
                                    downloadFull: nil
                                )
                                // A sensor added again later must not inherit this date.
                                self.ruuviLocalSyncState.setLatestCloudMeasurementDate(
                                    nil,
                                    for: localSensor.macId
                                )
                                return self.ruuviPool.delete(localSensor)
                            }

                            // The cloud sensor list only contains sensors accessible to the
                            // signed-in user. A locally discovered sensor owned by somebody else
                            // is therefore expected to be absent and must retain its owner.
                            guard localSensor.isOwner else {
                                return nil
                            }

                            guard localSensor.isClaimed ||
                                    localSensor.owner != nil ||
                                    localSensor.ownersPlan != nil else {
                                return nil
                            }

                            self.ruuviLocalSyncState.setLatestCloudMeasurementDate(
                                nil,
                                for: localSensor.macId
                            )
                            let unclaimed = localSensor.unclaimed()
                            updatedSensors.insert(unclaimed.any)
                            return self.ruuviPool.update(unclaimed)
                        }
                    }
                let createSensors: [Future<Bool, RuuviPoolError>] = cloudSensors
                    .filter { cloudSensor in
                        !localSensors.contains(where: {
                            $0.id.isLast3BytesEqual(to: cloudSensor.id)
                        })
                    }.map { newCloudSensor in
                        let newLocalSensor = newCloudSensor.ruuviTagSensor
                        updatedSensors.insert(newLocalSensor.any)
                        return self.ruuviPool.create(newLocalSensor)
                    }

                let syncImages = self.imageSyncs(cloudSensors: cloudSensors, localSensors: localSensors)

                Future.zip([Future.zip(createSensors), Future.zip(updateSensors)])
                    .observe(on: .global(qos: .utility))
                    .on(success: { _ in

                        Future.zip(syncImages).observe(on: .global(qos: .utility)).on()

                        let syncSubscriptions = self.subscriptionSyncs(
                            cloudSensors: denseSensor
                        )
                        let syncOffsets = self.offsetSyncs(
                            cloudSensors: cloudSensors,
                            localSensors: localSensors,
                            updatedSensors: updatedSensors,
                            pendingOffsetUpdates: pendingOffsetUpdates
                        )
                        let displaySettingsSyncs = self.displaySettingsSyncs(
                            denseSensors: denseSensor
                        )
                        let combinedSettingsSyncs = syncOffsets + displaySettingsSyncs

                        Future.zip(metadataSyncs)
                            .observe(on: .global(qos: .utility))
                            .on(success: { _ in
                                Future.zip(syncSubscriptions)
                                    .observe(on: .global(qos: .utility))
                                    .on(success: { _ in
                                        Future.zip(combinedSettingsSyncs)
                                            .observe(on: .global(qos: .utility))
                                            .on(success: { _ in
                                                promise.succeed(value: updatedSensors)
                                            }, failure: { error in
                                                promise.fail(error: .ruuviPool(error))
                                            })
                                    }, failure: { error in
                                        promise.fail(error: .ruuviPool(error))
                                    })
                            }, failure: { error in
                                promise.fail(error: .ruuviCloud(error))
                            })

                    }, failure: { error in
                        promise.fail(error: .ruuviPool(error))
                    })
            }, failure: { error in
                promise.fail(error: .ruuviStorage(error))
            })
        return promise.future
    }

    private func handleDownloadFullHistoryAfterSubscriptionChange(
        localSensor: RuuviTagSensor,
        cloudSensor: CloudSensor
    ) {
        guard hasSubscriptionChanged(
            localSensor: localSensor,
            cloudSensor: cloudSensor
        ) else { return }

        if shouldDownloadFullHistoryAfterSubscriptionChange(
            localSensor: localSensor,
            cloudSensor: cloudSensor
        ) {
            ruuviLocalSyncState.setDownloadFullHistory(
                for: localSensor.macId,
                downloadFull: true
            )
        } else if shouldClearDownloadFullHistoryAfterSubscriptionChange(
            cloudSensor: cloudSensor
        ) {
            ruuviLocalSyncState.setDownloadFullHistory(
                for: localSensor.macId,
                downloadFull: nil
            )
        }
    }

    private func hasSubscriptionChanged(
        localSensor: RuuviTagSensor,
        cloudSensor: CloudSensor
    ) -> Bool {
        localSensor.ownersPlan?.lowercased() != cloudSensor.ownersPlan?.lowercased()
            || localSensor.maxHistoryDays != cloudSensor.maxHistoryDays
    }

    private func shouldDownloadFullHistoryAfterSubscriptionChange(
        localSensor: RuuviTagSensor,
        cloudSensor: CloudSensor
    ) -> Bool {
        let localPlan = localSensor.ownersPlan?.lowercased()
        let cloudPlan = cloudSensor.ownersPlan?.lowercased()
        let localHistoryDays = localSensor.maxHistoryDays ?? 0
        let cloudHistoryDays = cloudSensor.maxHistoryDays ?? 0
        let planChangedFromFreeWithHistory = localPlan == "free"
            && cloudPlan != nil
            && cloudPlan != "free"
            && cloudHistoryDays > 0
        let historyExpanded = cloudHistoryDays > localHistoryDays

        return planChangedFromFreeWithHistory || historyExpanded
    }

    private func shouldClearDownloadFullHistoryAfterSubscriptionChange(
        cloudSensor: CloudSensor
    ) -> Bool {
        let cloudHistoryDays = cloudSensor.maxHistoryDays ?? 0

        return cloudHistoryDays <= 0
    }

    private func shouldRefreshCloudSubscriptionFieldsForLocalNewerSensor(
        localSensor: RuuviTagSensor,
        cloudSensor: CloudSensor
    ) -> Bool {
        localSensor.ownersPlan != cloudSensor.ownersPlan
            || localSensor.maxHistoryDays != cloudSensor.maxHistoryDays
    }

    private func subscriptionRefreshedSensor(
        localSensor: RuuviTagSensor,
        cloudSensor: CloudSensor
    ) -> RuuviTagSensor {
        RuuviTagSensorStruct(
            version: localSensor.version,
            firmwareVersion: localSensor.firmwareVersion,
            luid: localSensor.luid,
            macId: localSensor.macId,
            serviceUUID: localSensor.serviceUUID,
            isConnectable: localSensor.isConnectable,
            name: localSensor.name,
            isClaimed: localSensor.isClaimed,
            isOwner: localSensor.isOwner,
            owner: localSensor.owner,
            ownersPlan: cloudSensor.ownersPlan,
            isCloudSensor: localSensor.isCloudSensor,
            canShare: localSensor.canShare,
            sharedTo: localSensor.sharedTo,
            sharedToPending: localSensor.sharedToPending,
            maxHistoryDays: cloudSensor.maxHistoryDays,
            lastUpdated: localSensor.lastUpdated
        )
    }

    // This method updates the latest data table if a record already exists for the mac address.
    // Otherwise it creates a new record.
    // swiftlint:disable:next function_body_length
    private func updateLatestRecord(
        ruuviTag: RuuviTagSensor,
        cloudRecord: RuuviTagSensorRecord?
    )
    -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        guard let cloudRecord
        else {
            // If there's no cloud record return
            // It is possible that a sensor doesn't have a record if it's a few years old
            ruuviLocalSyncState.setSyncStatusLatestRecord(.complete, for: ruuviTag.id.mac)
            promise.succeed(value: false)
            return promise.future
        }

        // The cloud connection alert follows the cloud, even when a newer Bluetooth
        // measurement keeps this record out of the latest-record table.
        ruuviLocalSyncState.advanceLatestCloudMeasurementDate(to: cloudRecord.date, for: ruuviTag.id.mac)

        // The dense response may still contain stale editable metadata after a
        // local-wins collision. Re-read the resolved sensor before changing its
        // version so a version-only update cannot overwrite its name or timestamp.
        if cloudRecord.version > 0 {
            ruuviStorage.readOne(ruuviTag.id)
                .observe(on: .global(qos: .utility))
                .on(success: { [weak self] localSensor in
                    guard cloudRecord.version != localSensor.version else { return }
                    self?.ruuviPool.update(localSensor.with(version: cloudRecord.version))
                })
        }

        ruuviStorage.readLatest(ruuviTag)
            .observe(on: .global(qos: .utility))
            .on(
                success: { [weak self] record in
                    guard let sSelf = self else { return }
                    // If the latest table already have a data point for the mac update that record
                    if let record, record.macId != nil,
                       record.macId?.any == cloudRecord.macId?.any {
                        // Store cloud point only if the cloud data is newer than the local data
                        let isMeasurementNew = cloudRecord.date > record.date
                        if sSelf.ruuviLocalSettings.cloudModeEnabled || isMeasurementNew {
                            let recordWithId = cloudRecord.with(macId: record.macId!.any)
                            sSelf.ruuviPool.updateLast(recordWithId)
                                .observe(on: .global(qos: .utility))
                                .on(
                                    success: { _ in
                                        sSelf.ruuviLocalSyncState
                                            .setSyncStatusLatestRecord(
                                                .complete,
                                                for: ruuviTag.id.mac
                                            )
                                        promise.succeed(value: true)
                                    },
                                    failure: { error in
                                        sSelf.ruuviLocalSyncState
                                            .setSyncStatusLatestRecord(
                                                .onError,
                                                for: ruuviTag.id.mac
                                            )
                                    promise.fail(error: .ruuviPool(error))
                                })
                        } else {
                            sSelf.ruuviLocalSyncState.setSyncStatusLatestRecord(.complete, for: ruuviTag.id.mac)
                            promise.succeed(value: false)
                        }
                    } else {
                        // If no record found, create a new record
                        self?.ruuviPool.createLast(cloudRecord)
                            .observe(on: .global(qos: .utility))
                            .on(
                                success: { [weak self] _ in
                                    self?.ruuviLocalSyncState
                                        .setSyncStatusLatestRecord(
                                            .complete,
                                            for: ruuviTag.id.mac
                                        )
                                    promise.succeed(value: true)
                                },
                                failure: { [weak self] error in
                                    self?.ruuviLocalSyncState
                                        .setSyncStatusLatestRecord(
                                            .onError,
                                            for: ruuviTag.id.mac
                                        )
                                    promise.fail(error: .ruuviPool(error))
                                })
                    }
                },
                failure: { [weak self] error in
                self?.ruuviLocalSyncState.setSyncStatusLatestRecord(.onError, for: ruuviTag.id.mac)
                promise.fail(error: .ruuviStorage(error))
            })

        return promise.future
    }

    /// This method writes the latest data point to the history/records table
    private func addLatestRecordToHistory(
        ruuviTag: RuuviTagSensor,
        cloudRecord: RuuviTagSensorRecord?
    )
    -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        guard let cloudRecord
        else {
            // If there's no cloud record return
            // It is possible that a sensor doesn't have a record if it's a few years old
            promise.succeed(value: false)
            return promise.future
        }

        ruuviStorage.readLast(ruuviTag)
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] record in
                guard let sSelf = self else { return }
                let isMeasurementNew = record.map { cloudRecord.date > $0.date } ?? true
                if let localRecordMac = record?.macId?.any,
                    localRecordMac == cloudRecord.macId?.any {
                    let recordWithId = cloudRecord.with(macId: localRecordMac)
                    if sSelf.ruuviLocalSettings.cloudModeEnabled || isMeasurementNew {
                        sSelf.createAndCompletePromise(with: recordWithId, promise: promise)
                    } else {
                        promise.succeed(value: false)
                    }
                } else {
                    promise.succeed(value: false)
                }
            }, failure: { [weak self] _ in
                if let macId = ruuviTag.macId {
                    let recordWithId = cloudRecord.with(macId: macId.any)
                    self?.createAndCompletePromise(with: recordWithId, promise: promise)
                } else {
                    self?.createAndCompletePromise(with: cloudRecord, promise: promise)
                }
            })
        return promise.future
    }

    private func createAndCompletePromise(
        with cloudRecord: RuuviTagSensorRecord,
        promise: Promise<Bool, RuuviServiceError>
    ) {
        ruuviPool.create(cloudRecord)
            .observe(on: .global(qos: .utility))
            .on(success: { _ in
                promise.succeed(value: true)
            }, failure: { error in
                promise.fail(error: .ruuviPool(error))
            })
    }

    @discardableResult
    public func syncQueuedRequest(request: RuuviCloudQueuedRequest) -> Future<Bool, RuuviServiceError> {
        guard request.type == .uploadImage else { return executeAndRemoveQueuedRequest(request) }
        return imageRetrySnapshot().flatMap { locals, remotes in
            self.syncQueuedImage(request, locals: locals, remotes: remotes)
        }
    }

    private struct QueuedImageUpload: Decodable {
        enum Action: String, Decodable {
            case upload, reset
        }
        let sensor: String
        let action: Action
    }

    private func imageRetrySnapshot()
    -> Future<([AnyRuuviTagSensor], [AnyCloudSensor]), RuuviServiceError> {
        let locals = ruuviStorage.readAll().mapError { RuuviServiceError.ruuviStorage($0) }
        let remotes = ruuviCloud.loadSensorsDense(
            for: nil, measurements: false, sharedToOthers: false, sharedToMe: true, alerts: false, settings: false
        ).map { $0.map { $0.sensor.any } }.mapError { RuuviServiceError.ruuviCloud($0) }
        return Future.zip(locals, remotes)
    }

    private func syncQueuedImages(_ requests: [RuuviCloudQueuedRequest]) -> Future<Bool, RuuviServiceError> {
        let result = Promise<Bool, RuuviServiceError>()
        guard !requests.isEmpty else {
            result.succeed(value: true)
            return result.future
        }
        return imageRetrySnapshot().flatMap { locals, remotes in
            Future.zip(requests.map { self.syncQueuedImage($0, locals: locals, remotes: remotes) }).map { _ in true }
        }
    }

    private func syncQueuedImage(
        _ request: RuuviCloudQueuedRequest, locals: [AnyRuuviTagSensor], remotes: [AnyCloudSensor]
    ) -> Future<Bool, RuuviServiceError> {
        let result = Promise<Bool, RuuviServiceError>()
        guard let body = request.requestBodyData,
              let image = try? JSONDecoder().decode(QueuedImageUpload.self, from: body) else {
            result.fail(error: .ruuviCloud(.api(.badParameters)))
            return result.future
        }
        if image.action == .reset {
            return ruuviPool.deleteQueuedRequest(request).mapError { RuuviServiceError.ruuviPool($0) }
        }
        let local = locals.first(where: { $0.id.isLast3BytesEqual(to: image.sensor) })
        let remote = remotes.first(where: { $0.id.isLast3BytesEqual(to: image.sensor) })
        if local == nil, remote == nil {
            // Both successful snapshots confirm the sensor is gone. A failed fetch never reaches here.
            return ruuviPool.deleteQueuedRequest(request).mapError { RuuviServiceError.ruuviPool($0) }
        }
        guard let local, let remote else {
            result.succeed(value: false)
            return result.future
        }
        switch imageSync.retryAction(selectedAt: request.requestDate, local: local, remote: remote) {
        case .preserve:
            result.succeed(value: false)
            return result.future
        case .discard:
            return ruuviPool.deleteQueuedRequest(request).mapError { RuuviServiceError.ruuviPool($0) }
        case .upload:
            // Use the same version-checked upload/acknowledgement path as ordinary reconciliation.
            return imageSync.sync(local: local, remote: remote).flatMap { uploaded in
                guard uploaded else { return Future(value: false) }
                return self.ruuviPool.deleteQueuedRequest(request).mapError { RuuviServiceError.ruuviPool($0) }
            }
        }
    }

    private func executeAndRemoveQueuedRequest(_ request: RuuviCloudQueuedRequest)
    -> Future<Bool, RuuviServiceError> {
        let promise = Promise<Bool, RuuviServiceError>()
        ruuviCloud.executeQueuedRequest(from: request)
            .observe(on: .global(qos: .utility))
            .on(success: { [weak self] success in
                guard let self else { return }
                self.ruuviPool.deleteQueuedRequest(request)
                    .on(success: { _ in
                        promise.succeed(value: success)
                    }, failure: { error in
                        promise.fail(error: .ruuviPool(error))
                    })
            }, failure: { [weak self] error in
                switch error {
                case .api(.api(.erConflict)):
                    // We should delete the request from local db when there's
                    // already new data available on the cloud.
                    guard let self else { return }
                    self.ruuviPool.deleteQueuedRequest(request)
                        .on(success: { _ in
                            promise.fail(error: .ruuviCloud(error))
                        }, failure: { deleteError in
                            promise.fail(error: .ruuviPool(deleteError))
                        })
                default:
                    promise.fail(error: .ruuviCloud(error))
                }
            })
        return promise.future
    }

    private func postNotification() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .NetworkSyncDidFailForAuthorization,
                object: nil,
                userInfo: nil
            )
        }
    }

    /// Queue local sensor update to cloud when local data is newer.
    /// This pushes local sensor name to cloud, which will handle offline queuing.
    private func queueSensorUpdateToCloud(
        _ sensor: RuuviTagSensor
    ) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        ruuviCloud.update(name: sensor.name, for: sensor)
            .on(success: { _ in
                promise.succeed(value: true)
            }, failure: { _ in
                // Failed to push to cloud - RuuviCloudPure will handle queuing
                promise.succeed(value: true)
            })
        return promise.future
    }

    /// Queue local display settings update to cloud when local data is newer.
    private func queueDisplaySettingsToCloud(
        sensor: RuuviTagSensor,
        displayOrder: [String]?,
        defaultDisplayOrder: Bool?,
        description: String?,
        includesDescription: Bool
    ) {
        guard sensor.isCloud else { return }

        var types: [String] = []
        var values: [String] = []

        if let defaultOrder = defaultDisplayOrder {
            types.append(RuuviCloudApiSetting.sensorDefaultDisplayOrder.rawValue)
            values.append(defaultOrder ? "true" : "false")
        }

        if let displayOrder, !displayOrder.isEmpty,
           let data = try? JSONEncoder().encode(displayOrder),
           let encoded = String(data: data, encoding: .utf8) {
            types.append(RuuviCloudApiSetting.sensorDisplayOrder.rawValue)
            values.append(encoded)
        }

        if includesDescription {
            types.append(RuuviCloudApiSetting.sensorDescription.rawValue)
            values.append(description ?? "")
        }

        guard !types.isEmpty else { return }

        ruuviCloud.updateSensorSettings(
            for: sensor,
            types: types,
            values: values,
            timestamp: Int(Date().timeIntervalSince1970)
        ).on()
    }

}
