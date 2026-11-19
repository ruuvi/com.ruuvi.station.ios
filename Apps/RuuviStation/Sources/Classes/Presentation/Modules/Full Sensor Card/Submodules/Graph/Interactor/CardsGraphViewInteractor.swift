// swiftlint:disable file_length
import BTKit
import Foundation
import Future
import RuuviLocal
import RuuviOntology
import RuuviPool
import RuuviReactor
import RuuviService
import RuuviStorage

class CardsGraphViewInteractor {
    weak var presenter: CardsGraphViewInteractorOutput!
    var gattService: GATTService!
    var ruuviPool: RuuviPool!
    var ruuviStorage: RuuviStorage!
    var ruuviReactor: RuuviReactor!
    var cloudSyncService: RuuviServiceCloudSync!
    var settings: RuuviLocalSettings!
    var flags: RuuviLocalFlags!
    var ruuviTagSensor: AnyRuuviTagSensor!
    var sensorSettings: SensorSettings?
    var exportService: RuuviServiceExport!
    var ruuviSensorRecords: RuuviServiceSensorRecords!
    var featureToggleService: FeatureToggleService!
    var localSyncState: RuuviLocalSyncState!
    var ruuviAppSettingsService: RuuviServiceAppSettings!

    var lastMeasurement: RuuviMeasurement?
    var lastMeasurementRecord: RuuviTagSensorRecord?
    var ruuviTagData: [RuuviMeasurement] = []

    private var ruuviTagSensorObservationToken: RuuviReactorToken?
    private var timer: Timer?
    private var sensors: [AnyRuuviTagSensor] = []
    private var usesCloudGraph = false

    private let highDensityIntervalMinutes: Int = 15
    private let minimumDownsampleThreshold: Int = 1000
    private var maximumPointsCount: Double {
        Double(min(5000, max(1000, flags.graphDownsampleMaximumPoints)))
    }

    deinit {
        ruuviTagSensorObservationToken?.invalidate()
        ruuviTagSensorObservationToken = nil
        timer = nil
        timer?.invalidate()
    }
}

// MARK: - TagChartsInteractorInput

extension CardsGraphViewInteractor: CardsGraphViewInteractorInput {
    func historyPage(sensor: String, from: Date, to: Date, before: HistoryRecordCursor?) async throws -> HistoryRecordPage {
        guard let reader = ruuviStorage as? HistoryRecordReader else { throw URLError(.unsupportedURL) }
        return try await reader.historyPage(sensor, from: from, to: to, before: before, limit: 1500)
    }
    func restartObservingTags() {
        ruuviTagSensorObservationToken?.invalidate()
        ruuviTagSensorObservationToken = ruuviReactor.observe { [weak self] change in
            switch change {
            case let .initial(sensors):
                self?.sensors = sensors
                if let id = self?.ruuviTagSensor.id,
                   let sensor = sensors.first(where: { $0.id == id }) {
                    self?.ruuviTagSensor = sensor
                }
            case let .insert(sensor):
                self?.sensors.append(sensor)
            case let .update(sensor):
                if self?.ruuviTagSensor.id == sensor.id,
                   let index = self?.sensors.firstIndex(where: { $0.id == sensor.id }) {
                    self?.ruuviTagSensor = sensor
                    self?.sensors[index] = sensor
                    self?.presenter.interactorDidUpdate(sensor: sensor)
                }
            default:
                return
            }
        }
    }

    func stopObservingTags() {
        ruuviTagSensorObservationToken?.invalidate()
        ruuviTagSensorObservationToken = nil
    }

    func configure(
        withTag ruuviTag: AnyRuuviTagSensor,
        andSettings settings: SensorSettings?,
        syncFromCloud: Bool
    ) {
        usesCloudGraph = false
        ruuviTagSensor = ruuviTag
        sensorSettings = settings
        lastMeasurement = nil
        lastMeasurementRecord = nil
        ruuviTagData.removeAll()
        restartScheduler()
        fetchLast()

        if syncFromCloud {
            syncFullHistory(for: ruuviTag)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.fetchPoints { [weak self] in
                guard let self else { return }
                self.presenter.interactorDidFinishLoadingHistory()
                self.presenter.interactorDidUpdate(sensor: self.ruuviTagSensor)
            }
        }
    }

    func configureCloudGraph(withTag sensor: AnyRuuviTagSensor, settings: SensorSettings?) {
        stopObservingRuuviTagsData()
        usesCloudGraph = true
        ruuviTagSensor = sensor
        sensorSettings = settings
        ruuviTagData.removeAll()
        lastMeasurement = nil
        lastMeasurementRecord = nil
        fetchLast()
    }

    func updateSensorSettings(settings: SensorSettings?) {
        sensorSettings = settings
    }

    func restartObservingData() {
        guard !usesCloudGraph else { return }
        ruuviTagData.removeAll()
        fetchPoints { [weak self] in
            guard let self else { return }
            self.presenter.interactorDidFinishLoadingHistory()
            self.restartScheduler()
            self.reloadCharts()
        }
    }

    func stopObservingRuuviTagsData() {
        timer?.invalidate()
        timer = nil
    }

    func export() -> Future<URL, RUError> {
        let promise = Promise<URL, RUError>()
        guard let sensorSettings
        else {
            return promise.future
        }
        let op = exportService.csvLog(
            for: ruuviTagSensor.id,
            version: ruuviTagSensor.version,
            settings: sensorSettings
        )
        op.on(success: { url in
            promise.succeed(value: url)
        }, failure: { error in
            promise.fail(error: .ruuviService(error))
        })
        return promise.future
    }

    func isSyncingAnyRecords() -> Bool {
        gattService.isSyncingLogs()
    }

    func isSyncingRecords(for luid: LocalIdentifier?) -> Bool {
        guard let luid else { return false }
        return gattService.isSyncingLogs(with: luid.value)
    }

    func isSyncingRecordsQueued(for luid: LocalIdentifier?) -> Bool {
        guard let luid else { return false }
        return gattService.isSyncingLogsQueued(with: luid.value)
    }

    func currentSyncProgress(for luid: LocalIdentifier?) -> BTServiceProgress? {
        guard let luid else { return nil }
        return gattService.syncProgress(with: luid.value)
    }

    func getLastGattSyncDate() -> Date? {
        guard let ruuviTagSensor = ruuviTagSensor else { return nil }
        return localSyncState.getGattSyncDate(for: ruuviTagSensor.macId)
    }

    func isAutoGattSyncSuppressed() -> Bool {
        guard let ruuviTagSensor else { return false }
        return localSyncState.isAutoGattSyncSuppressed(for: ruuviTagSensor.macId)
    }

    func getAutoGattSyncAttemptDate() -> Date? {
        guard let ruuviTagSensor = ruuviTagSensor else { return nil }
        return localSyncState.getAutoGattSyncAttemptDate(for: ruuviTagSensor.macId)
    }

    func setAutoGattSyncAttemptDate(_ date: Date?) {
        guard let ruuviTagSensor = ruuviTagSensor else { return }
        localSyncState.setAutoGattSyncAttemptDate(date, for: ruuviTagSensor.macId)
    }

    func hasLoggedFirstAutoSyncGattHistoryForRuuviAir() -> Bool {
        localSyncState.hasLoggedFirstAutoSyncGattHistoryForRuuviAir(for: ruuviTagSensor.macId)
    }

    func setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(_ logged: Bool) {
        localSyncState.setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(
            logged,
            for: ruuviTagSensor.macId
        )
    }

    func syncRecords(progress: ((BTServiceProgress) -> Void)?) -> Future<Void, RUError> {
        let promise = Promise<Void, RUError>()
        guard let luid = ruuviTagSensor.luid
        else {
            promise.fail(error: .unexpected(.callbackErrorAndResultAreNil))
            return promise.future
        }
        let sensorMacId = ruuviTagSensor.macId
        let connectionTimeout: TimeInterval = settings.connectionTimeout
        let serviceTimeout: TimeInterval = settings.serviceTimeout
        var syncFrom = localSyncState.getGattSyncDate(for: sensorMacId)
        let historyLength = Calendar.autoupdatingCurrent.date(
            byAdding: .hour,
            value: -SensorHistoryRetention.localDays * 24,
            to: Date()
        )
        if syncFrom == nil {
            syncFrom = historyLength
        } else if let from = syncFrom,
                  let history = historyLength,
                  from < history {
            syncFrom = history
        }

        let op = gattService.syncLogs(
            uuid: luid.value,
            mac: sensorMacId?.value,
            firmware: ruuviTagSensor.version,
            from: syncFrom ?? Date.distantPast,
            settings: sensorSettings,
            progress: progress,
            timeouts: GATTServiceTimeouts(connection: connectionTimeout, service: serviceTimeout)
        )
        op.on(success: { [weak self] completed in
            if completed {
                self?.localSyncState.setGattSyncDate(Date(), for: sensorMacId)
            }
            promise.succeed(value: ())
        }, failure: { error in
            promise.fail(error: .ruuviService(error))
        })
        return promise.future
    }

    func stopSyncRecords() -> Future<Bool, RUError> {
        let promise = Promise<Bool, RUError>()
        guard let luid = ruuviTagSensor.luid
        else {
            promise.fail(error: .unexpected(.callbackErrorAndResultAreNil))
            return promise.future
        }
        let op = gattService.stopGattSync(for: luid.value)
        op.on(success: { response in
            promise.succeed(value: response)
        }, failure: { error in
            promise.fail(error: .ruuviService(error))
        })
        return promise.future
    }

    func deleteAllRecords(for sensor: RuuviTagSensor) -> Future<Void, RUError> {
        let promise = Promise<Void, RUError>()
        let syncState = localSyncState!
        let recordsService = ruuviSensorRecords!
        let wasSuppressed = syncState.isAutoGattSyncSuppressed(for: sensor.macId)
        let format = RuuviDataFormat.dataFormat(from: sensor.version)
        if format == .e1 || format == .v6 {
            syncState.setAutoGattSyncSuppressed(true, for: sensor.macId)
        }
        let stop = sensor.luid.map { gattService.stopGattSync(for: $0.value) } ??
            Future<Bool, RuuviServiceError>(value: false)
        stop.flatMap { _ in
            recordsService.clear(for: sensor)
        }.on(success: { [weak self] in
            if self?.ruuviTagSensor?.id == sensor.id {
                self?.restartObservingData()
            }
            promise.succeed(value: ())
        }, failure: { error in
            if !wasSuppressed {
                syncState.setAutoGattSyncSuppressed(false, for: sensor.macId)
            }
            promise.fail(error: .ruuviService(error))
        })
        return promise.future
    }

    func updateChartShowMinMaxAvgSetting(with show: Bool) {
        ruuviAppSettingsService.set(showMinMaxAvg: show)
    }
}

// MARK: - Private

extension CardsGraphViewInteractor {
    private func restartScheduler() {
        let timerInterval = settings.appIsOnForeground ? 2 : settings.chartIntervalSeconds
        timer?.invalidate()
        timer = Timer.scheduledTimer(
            withTimeInterval: TimeInterval(timerInterval),
            repeats: true,
            block: { [weak self] _ in
                self?.fetchLastFromDate()
                self?.removeFirst()
            }
        )
    }

    private func removeFirst() {
        let cutoff = RuuviHistoryWindow.start(
            limitHours: SensorHistoryRetention.localDays * 24,
            requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
        )
        let previousCount = ruuviTagData.count
        ruuviTagData.removeAll { $0.date < cutoff }
        if ruuviTagData.count != previousCount, let sensor = ruuviTagSensor {
            presenter.interactorDidUpdate(sensor: sensor)
        }
    }

    private func fetchLast() {
        guard ruuviTagSensor != nil
        else {
            return
        }
        let op = ruuviStorage.readLatest(ruuviTagSensor)
        op.on(success: { [weak self] record in
            guard let sSelf = self else { return }
            guard let record
            else {
                sSelf.presenter.createChartModules(from: [])
                return
            }
            sSelf.lastMeasurement = record.measurement
            sSelf.lastMeasurementRecord = record
            let chartVariants = sSelf.chartVariants(for: record)
            sSelf.presenter.createChartModules(from: chartVariants)
            sSelf.presenter.updateLatestRecord(record)
        }, failure: { [weak self] error in
            self?.presenter.interactorDidError(.ruuviStorage(error))
        })
    }

    private func fetchLastFromDate() {
        guard let lastMeasurement,
              let lastMeasurementRecord
        else {
            return
        }
        let op = ruuviStorage.readLast(
            ruuviTagSensor.id,
            from: lastMeasurement.date.timeIntervalSince1970
        )
        op.on(success: { [weak self] results in
            guard results.count > 0,
                  let last = results.last
            else {
                self?.presenter.updateLatestRecord(lastMeasurementRecord)
                return
            }
            guard let sSelf = self else { return }
            sSelf.lastMeasurement = last.measurement
            sSelf.lastMeasurementRecord = last
            let cutoff = RuuviHistoryWindow.start(
                limitHours: SensorHistoryRetention.localDays * 24,
                requestedHours: sSelf.settings.chartShowAll ? nil : sSelf.settings.chartDurationHours
            )
            if last.date >= cutoff {
                sSelf.ruuviTagData.append(last.measurement)
                sSelf.insertMeasurements([last.measurement])
            }
            sSelf.presenter.updateLatestRecord(last)
        }, failure: { [weak self] error in
            self?.presenter.updateLatestRecord(lastMeasurementRecord)
            self?.presenter.interactorDidError(.ruuviStorage(error))
        })
    }

    private func chartVariants(
        for record: RuuviTagSensorRecord
    ) -> [MeasurementDisplayVariant] {
        return orderedChartMeasurementVariants()
            .filter {
                record.hasMeasurement(
                    for: $0.type
                )
        }
    }

    private func orderedChartMeasurementVariants() -> [MeasurementDisplayVariant] {
        let profile: MeasurementDisplayProfile
        if let sensor = ruuviTagSensor {
            profile = RuuviTagDataService.measurementDisplayProfile(for: sensor)
        } else {
            profile = RuuviTagDataService.defaultMeasurementDisplayProfile()
        }

        return profile.orderedVisibleVariants(for: .graph)
    }

    private func fetchPoints(_ completion: (() -> Void)? = nil) {
        if settings.chartShowAllMeasurements {
            fetchAll(completion)
        } else {
            fetchAll { [weak self] in
                guard let self
                else {
                    return
                }
                if ruuviTagData.count < minimumDownsampleThreshold {
                    completion?()
                } else {
                    fetchDownSampled(completion)
                }
            }
        }
    }

    private func fetchAll(_ completion: (() -> Void)? = nil) {
        guard ruuviTagSensor != nil
        else {
            return
        }

        let date = RuuviHistoryWindow.start(
            limitHours: SensorHistoryRetention.localDays * 24,
            requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
        )
        let op = ruuviStorage.read(
            ruuviTagSensor.id,
            after: date,
            with: TimeInterval(2)
        )
        op.on(success: { [weak self] results in
            self?.ruuviTagData = results.map(\.measurement).filter { $0.date >= date }
        }, failure: { [weak self] error in
            self?.presenter.interactorDidError(.ruuviStorage(error))
        }, completion: completion)
    }

    private func fetchDownSampled(_ competion: (() -> Void)? = nil) {
        guard ruuviTagSensor != nil
        else {
            return
        }

        let date = RuuviHistoryWindow.start(
            limitHours: SensorHistoryRetention.localDays * 24,
            requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
        )
        let op = ruuviStorage.readDownsampled(
            ruuviTagSensor.id,
            after: date,
            with: highDensityIntervalMinutes,
            pick: maximumPointsCount
        )
        op.on(success: { [weak self] results in
            self?.ruuviTagData = results.map(\.measurement).filter { $0.date >= date }
        }, failure: { [weak self] error in
            self?.presenter.interactorDidError(.ruuviStorage(error))
        }, completion: competion)
    }

    private func syncFullHistory(for ruuviTag: RuuviTagSensor) {
        if ruuviTag.isCloud && settings.historySyncForEachSensor {
            ruuviStorage.readLatest(ruuviTag).on(success: { [weak self] record in
                if record != nil {
                    self?.cloudSyncService.sync(
                        sensor: ruuviTag
                    ).on(success: {
                        [weak self] _ in
                        self?.restartScheduler()
                    })
                }
            })
        }
    }

    // MARK: - Charts

    private func insertMeasurements(_ newValues: [RuuviMeasurement]) {
        presenter.insertMeasurements(newValues)
    }

    private func reloadCharts() {
        presenter.interactorDidUpdate(sensor: ruuviTagSensor)
    }
}
// swiftlint:enable file_length
