// swiftlint:disable file_length

import Combine
import RuuviCloud
import RuuviOntology
import Foundation
import RuuviLocal
import RuuviPresenters
import RuuviService
import BTKit
import RuuviReactor
import DGCharts
import UIKit

class CardsGraphPresenter: NSObject {
    weak var view: CardsGraphViewInput?
    weak var interactor: CardsGraphViewInteractorInput?
    weak var output: CardsGraphPresenterOutput?

    // MARK: Properties
    private var snapshots: [RuuviTagCardSnapshot] = []
    private var snapshot: RuuviTagCardSnapshot?
    private var sensor: AnyRuuviTagSensor?
    private var sensorSettings: SensorSettings?

    // MARK: Dependencies
    private let errorPresenter: ErrorPresenter
    private var settings: RuuviLocalSettings
    private let foreground: BTForeground
    private let ruuviReactor: RuuviReactor
    private let activityPresenter: ActivityPresenter
    private let alertPresenter: AlertPresenter
    private let measurementService: RuuviServiceMeasurement
    private let exportService: RuuviServiceExport
    private let alertService: RuuviServiceAlert
    private let background: BTBackground
    private var flags: RuuviLocalFlags
    private let cloud: RuuviCloud?
    private var configuredHistoryDays: Int?
    private var graphInteractionActive = false
    private var customHistory: ClosedRange<Int64>?
    private var historyExportTask: Task<Void, Never>?
    private var legacyExportID: UUID?
    private var legacyExportCancelled = false
    private var isExportingHistory = false {
        didSet { view?.setExportInProgress(isExportingHistory) }
    }
    private var usesCloudSummaries: Bool {
        flags.cloudHistoryAggregation && cloud != nil && snapshot?.metadata.isCloud == true
            && CloudGraphQuery.historyHours(maxHistoryDays: snapshot?.ownership.maxHistoryDays) != nil
    }
    private var historyLimitHours: Int {
        usesCloudSummaries ? CloudGraphQuery.historyHours(maxHistoryDays: snapshot?.ownership.maxHistoryDays)!
            : SensorHistoryRetention.localDays * 24
    }
    private lazy var cloudGraph: PaginatedCloudGraphLoader = PaginatedCloudGraphLoader(
        load: { [weak self] query in
            guard let cloud = self?.cloud else { throw CloudGraphError.unavailable }
            return try await cloud.loadHistoryPage(query)
        }, scope: { [weak self] in self?.cloud?.historyCacheScope },
        callbacks: .init(
            changed: { [weak self] viewport, preserving in
                guard let self, self.usesCloudSummaries else { return }
                self.renderCloudHistory(viewport, preservingViewport: preserving)
            }, progress: { [weak self] progress in
                self?.isLoadingHistory = progress != nil
                self?.view?.setCloudHistoryProgress(progress)
            }, failed: { [weak self] error, lostAccess in
                guard let self else { return }
                self.isLoadingHistory = false
                if lostAccess {
                    self.datasource.removeAll()
                    self.chartModules.removeAll()
                    self.view?.clearChartHistory()
                }
                self.view?.setHasChartData(!lostAccess && !self.datasource.isEmpty && self.cloudGraph.viewport != nil)
                self.errorPresenter.present(error: CloudHistoryPresentationError(error))
            }, isVisible: { [weak self] in self?.view?.graphIsVisibleForUser == true }))

    // MARK: Observation Tokens
    private var advertisementToken: ObservationToken?
    private var heartbeatToken: ObservationToken?
    private var temperatureUnitToken: NSObjectProtocol?
    private var humidityUnitToken: NSObjectProtocol?
    private var pressureUnitToken: NSObjectProtocol?
    private var backgroundToken: NSObjectProtocol?
    private var graphForegroundToken: NSObjectProtocol?
    private var alertDidChangeToken: NSObjectProtocol?
    private var didConnectToken: NSObjectProtocol?
    private var didDisconnectToken: NSObjectProtocol?
    private var lnmDidReceiveToken: NSObjectProtocol?
    private var historySyncToken: NSObjectProtocol?
    private var downsampleDidChangeToken: NSObjectProtocol?
    private var chartDurationHourDidChangeToken: NSObjectProtocol?
    private var chartDrawDotsDidChangeToken: NSObjectProtocol?
    private var chartShowStatsStateDidChangeToken: NSObjectProtocol?
    private var sensorSettingsToken: RuuviReactorToken?
    private var syncNotificationToken: NSObjectProtocol?
    private var alertDataCancellable: AnyCancellable?

    // MARK: Helper Properties
    private var shouldSyncFromCloud: Bool = true
    private let autoGattSyncStartDelay: TimeInterval = 0.25
    private var autoGattSyncWorkItem: DispatchWorkItem?
    private enum GATTSyncStartSource {
        case manual
        case automatic
    }
    private struct SnapshotGATTSyncState {
        var isSyncing: Bool
        var isQueued: Bool
        var progress: BTServiceProgress?
    }
    private var externalSyncSnapshotIds = Set<String>()
    private var externalGattObservationTokens: [NSObjectProtocol] = []
    private var syncStateBySnapshotId: [String: SnapshotGATTSyncState] = [:]
    private var syncSessionIdBySnapshotId: [String: UUID] = [:]
    private var isLoadingHistory: Bool = false
    private var shouldRefreshEmptyStateAfterLoad: Bool = false
    private var lastSyncSnapshotDate = Date()
    private var lastChartSyncDate = Date()
    private var datasource: [RuuviGraphViewDataModel] = []
    private var newpoints: [RuuviGraphViewDataModel] = []
    private var chartModules: [MeasurementDisplayVariant] = []
    private var ruuviTagData: [RuuviMeasurement] = []
    private let serviceCoordinatorManager: RuuviTagServiceCoordinatorManager
    private struct CachedChartData {
        let modules: [MeasurementDisplayVariant]
        let measurements: [RuuviMeasurement]
        let entries: [MeasurementDisplayVariant: [ChartDataEntrySnapshot]]
    }
    private struct AlertRangeBounds {
        let lower: Double?
        let upper: Double?
    }
    private struct AlertRangeModuleFingerprint: Equatable {
        let variant: MeasurementDisplayVariant
        let isActive: Bool
        let lower: Double?
        let upper: Double?
    }
    private struct AlertRangeFingerprint: Equatable {
        let showAlertRange: Bool
        let modules: [AlertRangeModuleFingerprint]
    }
    private struct AlertRangeChartContext {
        let states: [MeasurementDisplayVariant: Bool]
        let bounds: [MeasurementDisplayVariant: AlertRangeBounds]
        let fingerprint: AlertRangeFingerprint
    }
    private var chartCache: [String: CachedChartData] = [:]
    private var chartCacheOrder: [String] = []
    private let chartCacheLimit = 5
    private let chartComputationQueue = DispatchQueue(
        label: "com.ruuvi.cardsgraph.chartbuilder",
        qos: .userInitiated
    )
    private var chartDataGeneration: Int = 0
    private var currentFingerprint: MeasurementFingerprint?
    private var currentAlertRangeFingerprint: AlertRangeFingerprint?
    private lazy var variantResolver = MeasurementVariantResolver(
        settings: settings,
        measurementService: measurementService,
        alertService: alertService
    )

    // MARK: - Scroll State Management
    private var isUserScrolling: Bool = false
    private var pendingMeasurements: [RuuviMeasurement] = []
    private var pendingScrollRequest: (type: MeasurementType, variant: MeasurementDisplayVariant?)?

    // MARK: Init
    init(
        errorPresenter: ErrorPresenter,
        settings: RuuviLocalSettings,
        foreground: BTForeground,
        ruuviReactor: RuuviReactor,
        activityPresenter: ActivityPresenter,
        alertPresenter: AlertPresenter,
        measurementService: RuuviServiceMeasurement,
        exportService: RuuviServiceExport,
        alertService: RuuviServiceAlert,
        background: BTBackground,
        flags: RuuviLocalFlags,
        cloud: RuuviCloud? = nil,
        serviceCoordinatorManager: RuuviTagServiceCoordinatorManager = .shared
    ) {
        self.errorPresenter = errorPresenter
        self.settings = settings
        self.foreground = foreground
        self.ruuviReactor = ruuviReactor
        self.activityPresenter = activityPresenter
        self.alertPresenter = alertPresenter
        self.measurementService = measurementService
        self.exportService = exportService
        self.alertService = alertService
        self.background = background
        self.flags = flags
        self.cloud = cloud
        self.serviceCoordinatorManager = serviceCoordinatorManager
        super.init()
        observeExternalGattSync()
    }

    deinit {
        externalGattObservationTokens.forEach(NotificationCenter.default.removeObserver)
    }
}

// MARK: CardsGraphPresenterInput
extension CardsGraphPresenter: CardsGraphPresenterInput {
    func configure(
        with snapshots: [RuuviTagCardSnapshot],
        snapshot: RuuviTagCardSnapshot,
        sensor: AnyRuuviTagSensor?,
        settings: SensorSettings?
    ) {
        self.snapshots = snapshots
        configure(with: snapshot, sensor: sensor, settings: settings)
        self.interactor?.updateSensorSettings(settings: sensorSettings)
    }

    func configure(
        with snapshot: RuuviTagCardSnapshot,
        sensor: AnyRuuviTagSensor?,
        settings: SensorSettings?
    ) {
        let previousId = self.snapshot?.id
        let previousHistoryDays = configuredHistoryDays
        configuredHistoryDays = snapshot.ownership.maxHistoryDays
        if previousId != snapshot.id {
            cancelHistoryExport()
            cloudGraph.stop(clear: true)
            customHistory = nil
        }
        self.snapshot = snapshot
        self.sensor = sensor
        self.sensorSettings = settings
        view?.setCloudHistoryLimit(hours: usesCloudSummaries ? historyLimitHours : nil)
        if previousId == snapshot.id, previousHistoryDays != snapshot.ownership.maxHistoryDays {
            cancelHistoryExport()
            cloudGraph.stop(clear: true)
            reloadChartsData(shouldSyncFromCloud: false)
        }
        observeAlertData(from: snapshot)
        handleSnapshotChangeIfNeeded(previousSnapshotId: previousId, newSnapshot: snapshot)
        applyVisibilityChangeIfNeeded()
        updateLatestAlertStates()
        rebuildChartDataIfAlertRangeChanged()
        refreshSyncUIForCurrentSnapshot()
    }

    func configure(output: CardsGraphPresenterOutput?) {
        self.output = output
    }

    func start() {
        // Use the one with `shouldSyncFromCloud` since we want to
        // avoid calling cloud sync on demand. For example when graph view is
        // presented from popup we should not call cloud sync as the sync already
        // called once when popup is presented.
    }

    func start(shouldSyncFromCloud: Bool) {
        self.shouldSyncFromCloud = shouldSyncFromCloud
        cancelScheduledAutoGattSync()
        view?.resetScrollPosition()
        observeLastOpenedChart()
        startListeningToSettings()
        tryToShowSwipeUpHint()
        reloadChartsData(shouldSyncFromCloud: shouldSyncFromCloud)
        stopGattSync()
        scheduleAutoGattSyncIfNeeded()
    }

    func stop() {
        cancelHistoryExport()
        cloudGraph.stop()
        cancelScheduledAutoGattSync()
    }

    func scroll(to index: Int, animated: Bool) {
        view?.setCloudHistoryLimit(hours: usesCloudSummaries ? historyLimitHours : nil)
        view?.setActiveSnapshot(snapshot)
        refreshSyncUIForCurrentSnapshot()
        restartObserving()
    }

    func scroll(
        to measurementType: MeasurementType,
        variant: MeasurementDisplayVariant?
    ) {
        guard !chartModules.isEmpty else {
            pendingScrollRequest = (measurementType, variant)
            return
        }

        guard let targetVariant = resolveVariant(
            for: measurementType,
            preferredVariant: variant
        ) else { return }

        view?.scroll(to: targetVariant)
        pendingScrollRequest = nil
    }

    func showAbortSyncConfirmationDialog(
        for snapshot: RuuviTagCardSnapshot,
        from source: GraphHistoryAbortSyncSource
    ) {
        if self.snapshot == snapshot {
            view?.showSyncAbortAlert(source: source)
        }
    }

    func reloadChartsData(shouldSyncFromCloud: Bool) {
        view?.setCloudHistoryLimit(hours: usesCloudSummaries ? historyLimitHours : nil)
        if usesCloudSummaries, let sensor {
            interactor?.configureCloudGraph(withTag: sensor, settings: sensorSettings)
            interactor?.restartObservingTags()
            loadCloudHistory()
            return
        }
        cloudGraph.stop(clear: true)
        isLoadingHistory = true
        view?.setChartLoading(hideCharts: false)
        if let sensor {
            interactor?.configure(
                withTag: sensor,
                andSettings: sensorSettings,
                syncFromCloud: shouldSyncFromCloud
            )
        }
        interactor?.restartObservingTags()
    }
}

// MARK: CardsGraphViewOutput
extension CardsGraphPresenter: CardsGraphViewOutput {
    func viewDidLoad() {
        startObservingSensorSettingsChanges()
        startObservingCloudSyncNotification()
    }

    func viewWillAppear() {
        view?.setHistoryDurationPresets(enabled: flags.useHistoryDurationPresets)
        view?.setActiveSnapshot(snapshot)
        refreshSyncUIForCurrentSnapshot()

        view?.historyLengthInHours = min(historyLimitHours, settings.chartDurationHours)
        view?.showChartStat = settings.chartStatsOn
        view?.chartsPerScreen = settings.chartsPerScreen
        view?.showChartAll = settings.chartShowAll
        view?.showAlertRangeInGraph = settings.showAlertsRangeInGraph
    }

    func viewDidStartScrolling() {
        isUserScrolling = true
        if usesCloudSummaries { cloudGraph.setInteraction(active: true) }
    }

    func viewDidEndScrolling() {
        isUserScrolling = false
        if usesCloudSummaries { cloudGraph.setInteraction(active: graphInteractionActive) }

        // Process all pending measurements
        if !pendingMeasurements.isEmpty {
            let measurementsToProcess = pendingMeasurements
            pendingMeasurements.removeAll()
            insertMeasurements(measurementsToProcess)
        }
    }

    func viewDidTransition() {
        tryToShowSwipeUpHint()
    }

    func viewDidTriggerSync(for snapshot: RuuviTagCardSnapshot?) {
        guard startSync(for: snapshot, source: .manual) else { return }

        guard let luid = sensor?.luid, let snapshot = snapshot else { return }
        if !settings.syncDialogHidden(for: luid) {
            view?.showSyncConfirmationDialog(for: snapshot)
        }
    }

    func viewDidTriggerDoNotShowSyncDialog() {
        guard let luid = sensor?.luid else { return }
        settings.setSyncDialogHidden(true, for: luid)
    }

    func viewDidAskGraphLongPressTutorialDialog() {
        guard settings.showGraphLongPressTutorial else { return }
        view?.showGraphLongPressTutorialDialog()
    }

    func viewDidTriggerDoNotShowGraphLongPressTutorialDialog() {
        settings.showGraphLongPressTutorial = false
    }

    func viewDidStartSync(for snapshot: RuuviTagCardSnapshot?) {
        startSync(for: snapshot, source: .manual)
    }

    @discardableResult
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private func startSync(
        for snapshot: RuuviTagCardSnapshot?,
        source: GATTSyncStartSource
    ) -> Bool {
        guard let snapshot = snapshot else { return false }
        if source == .manual, usesCloudSummaries, self.snapshot?.id == snapshot.id {
            refreshHistory(refreshCloud: true)
            // A cloud-only sensor has no Bluetooth connection to synchronize.
            guard snapshot.identifierData.luid != nil else { return false }
        }
        if source == .automatic, !isRuuviAir(snapshot) { return false }
        cancelScheduledAutoGattSync()
        // Check bluetooth
        let resolvedState = serviceCoordinatorManager.getCurrentBluetoothState()
        guard resolvedState.isEnabled && !resolvedState.userDeclined else {
            view?.showBluetoothDisabled(userDeclined: resolvedState.userDeclined)
            return false
        }
        // A foreground advertisement may already have queued this sensor's history.
        if isRuuviAir(snapshot), interactor?.isSyncingRecords(for: snapshot.identifierData.luid) == true {
            refreshSyncUIForCurrentSnapshot()
            return false
        }
        guard syncStateBySnapshotId[snapshot.id]?.isSyncing != true else {
            refreshSyncUIForCurrentSnapshot()
            return false
        }
        if !flags.allowConcurrentGattSyncForMultipleSensors,
           interactor?.isSyncingAnyRecords() == true {
            if source == .manual { view?.showSyncInProgressDialog() }
            return false
        }
        let syncSessionId = UUID()
        syncSessionIdBySnapshotId[snapshot.id] = syncSessionId
        setSyncState(
            isSyncing: true,
            isQueued: false,
            progress: .connecting,
            for: snapshot
        )
        let op = interactor?.syncRecords { [weak self] progress in
            DispatchQueue.main.async { [weak self] in
                guard self?.isActiveSyncSession(syncSessionId, for: snapshot.id) == true else { return }
                self?.updateSyncProgress(progress, for: snapshot)
            }
        }
        let isQueued = interactor?.isSyncingRecordsQueued(for: snapshot.identifierData.luid) == true
        if isQueued {
            setSyncState(
                isSyncing: true,
                isQueued: true,
                progress: nil,
                for: snapshot
            )
        }
        guard let op else {
            setSyncState(
                isSyncing: false,
                isQueued: false,
                progress: nil,
                for: snapshot
            )
            return false
        }
        if source == .automatic {
            interactor?.setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(true)
            interactor?.setAutoGattSyncAttemptDate(Date())
        }
        op.on(success: { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard self?.isActiveSyncSession(syncSessionId, for: snapshot.id) == true else { return }
                guard self?.snapshot?.id == snapshot.id else { return }
                self?.refreshHistory(refreshCloud: true)
            }
        }, failure: { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard self?.isActiveSyncSession(syncSessionId, for: snapshot.id) == true else { return }
                guard self?.snapshot?.id == snapshot.id else { return }
                guard source == .manual else { return }
                self?.view?.showFailedToSyncIn()
            }
        }, completion: { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard self?.isActiveSyncSession(syncSessionId, for: snapshot.id) == true else { return }
                self?.setSyncState(
                    isSyncing: false,
                    isQueued: false,
                    progress: nil,
                    for: snapshot
                )
            }
        })
        return true
    }

    func viewDidTriggerStopSync(for snapshot: RuuviTagCardSnapshot?) {
        view?.showSyncAbortAlert(source: .inPageCancel)
    }

    func viewDidTriggerClear(for snapshot: RuuviTagCardSnapshot?) {
        guard let snapshot else { return }
        view?.showClearConfirmationDialog(for: snapshot)
    }

    func viewDidConfirmToClear(for snapshot: RuuviTagCardSnapshot?) {
        guard let sensor, let snapshot, self.snapshot?.id == snapshot.id else { return }
        cancelScheduledAutoGattSync()
        activityPresenter.show(with: .loading(message: nil))
        // Capture and stop this sensor's producer before either deletion starts.
        // A later sensor switch must not clear the newly displayed sensor.
        let cloudClear = usesCloudSummaries ? cloudGraph.clear() : nil
        interactor?.deleteAllRecords(for: sensor)
            .on(success: { [weak self] in
                self?.clearSyncState(for: snapshot.id)
                self?.chartCache.removeValue(forKey: snapshot.id)
                Task { @MainActor [weak self] in
                    do {
                        try await cloudClear?.value
                        guard let self, cloudClear != nil, self.snapshot?.id == snapshot.id else { return }
                        self.clearChartStateForNewSensor()
                    } catch { self?.errorPresenter.present(error: error) }
                }
            }, failure: { [weak self] error in
                self?.errorPresenter.present(error: error)
            }, completion: { [weak self] in
                self?.activityPresenter.dismiss(immediately: true)
            })
    }

    func viewDidConfirmAbortSync(source: GraphHistoryAbortSyncSource) {
        stopGattSync(allowExternal: true)
        if let snapshot = snapshot {
            setSyncState(
                isSyncing: false,
                isQueued: false,
                progress: nil,
                for: snapshot
            )
        }

        if let snapshot = snapshot {
            output?.graphGattSyncAborted(for: snapshot, source: source)
        }
    }

    func viewDidTapOnExportCSV() {
        if usesCloudSummaries { exportCloudHistory(xlsx: false) } else { exportLocalHistory(xlsx: false) }
    }

    func viewDidTapOnExportXLSX() {
        if usesCloudSummaries { exportCloudHistory(xlsx: true) } else { exportLocalHistory(xlsx: true) }
    }

    private func cancelHistoryExport() {
        historyExportTask?.cancel()
        // The legacy Future cannot cancel its writer. Keep exports serialized until it
        // finishes: two legacy files can otherwise have the same second-based filename.
        if legacyExportID != nil { legacyExportCancelled = true }
    }

    private func exportLocalHistory(xlsx: Bool) {
        guard !isExportingHistory, let ruuviTag = sensor else { return }
        let id = UUID()
        legacyExportID = id
        legacyExportCancelled = false
        isExportingHistory = true
        let result = xlsx
            ? exportService.xlsxLog(for: ruuviTag.id, version: ruuviTag.version, settings: sensorSettings)
            : exportService.csvLog(for: ruuviTag.id, version: ruuviTag.version, settings: sensorSettings)
        result.on(success: { [weak self] url in
            guard let self, self.legacyExportID == id else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.legacyExportID = nil
            self.isExportingHistory = false
            guard !self.legacyExportCancelled, self.sensor?.id == ruuviTag.id,
                  self.view?.graphIsVisibleForUser == true else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.view?.showExportSheet(with: url)
        }, failure: { [weak self] error in
            guard let self, self.legacyExportID == id else { return }
            self.legacyExportID = nil
            self.isExportingHistory = false
            guard !self.legacyExportCancelled, self.sensor?.id == ruuviTag.id,
                  self.view?.graphIsVisibleForUser == true else { return }
            self.errorPresenter.present(error: error)
        })
    }

    func viewDidSelectChartHistoryLength(hours: Int) {
        customHistory = nil
        settings.chartShowAll = false
        settings.chartDurationHours = min(historyLimitHours, max(1, hours))
        view?.showChartAll = false
        view?.historyLengthInHours = min(historyLimitHours, settings.chartDurationHours)
    }

    func viewDidSelectAllChartHistory() {
        customHistory = nil
        settings.chartShowAll = true
        settings.chartDurationHours = historyLimitHours
        view?.showChartAll = settings.chartShowAll
    }

    func viewDidSelectLongerHistory() {
        view?.showLongerHistoryDialog()
    }

    func viewDidSelectTriggerChartStat(show: Bool) {
        settings.chartStatsOn = show
        view?.showChartStat = show
        interactor?.updateChartShowMinMaxAvgSetting(with: show)
    }

    func viewDidSelectChartsPerScreen(_ count: Int) {
        settings.chartsPerScreen = count
        view?.chartsPerScreen = count
    }
}

// MARK: - Private

extension CardsGraphPresenter {
    func viewDidSelectCustomHistory(from: Date, through: Date) {
        guard usesCloudSummaries else { return }
        let now = Date()
        let calendar = Calendar.current
        let end = min(now, calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through))!.addingTimeInterval(-1))
        let start = max(now.addingTimeInterval(-Double(historyLimitHours) * 3600), calendar.startOfDay(for: from))
        guard start < end else { return }
        customHistory = Int64(start.timeIntervalSince1970)...Int64(end.timeIntervalSince1970)
        cloudGraph.stop(clear: true)
        loadCloudHistory()
    }
    private func observeAlertData(from snapshot: RuuviTagCardSnapshot) {
        alertDataCancellable?.cancel()
        alertDataCancellable = snapshot.$alertData
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleAlertDataChange()
            }
    }

    private func handleAlertDataChange() {
        updateLatestAlertStates()
        rebuildChartDataIfAlertRangeChanged()
    }

    private func handleSnapshotChangeIfNeeded(
        previousSnapshotId: String?,
        newSnapshot: RuuviTagCardSnapshot
    ) {
        guard previousSnapshotId != newSnapshot.id else { return }
        invalidatePendingChartComputation()
        pendingMeasurements.removeAll()
        newpoints.removeAll()

        if !applyCachedChartIfAvailable(for: newSnapshot) {
            clearChartStateForNewSensor()
            view?.setChartLoading(hideCharts: true)
        }
    }

    private func applyCachedChartIfAvailable(
        for snapshot: RuuviTagCardSnapshot
    ) -> Bool {
        guard
            let cached = chartCache[snapshot.id],
            !cached.modules.isEmpty
        else {
            return false
        }

        chartModules = cached.modules
        let cutoff = RuuviHistoryWindow.start(
            limitHours: SensorHistoryRetention.localDays * 24,
            requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
        )
        guard cached.measurements.allSatisfy({ $0.date >= cutoff }) else { return false }
        ruuviTagData = cached.measurements
        let restoredEntries = cached.entries.mapValues { $0.map { $0.toEntry() } }
        let alertRangeContext = alertRangeChartContext(
            for: chartModules,
            sensor: sensor
        )
        let models = buildChartModels(
            for: chartModules,
            entries: restoredEntries,
            alertRangeStates: alertRangeContext.states,
            alertRangeBounds: alertRangeContext.bounds
        )
        datasource = models
        view?.createChartViews(from: chartModules)
        let hasData = restoredEntries.contains(where: { !$0.value.isEmpty })
        view?.setHasChartData(hasData)
        view?.setChartViewData(from: models, settings: settings)
        if let lastMeasurement = ruuviTagData.last {
            updateLatestMeasurement(lastMeasurement)
        }
        currentFingerprint = MeasurementFingerprint(measurements: ruuviTagData)
        currentAlertRangeFingerprint = alertRangeContext.fingerprint
        return true
    }

    private func clearChartStateForNewSensor() {
        chartModules.removeAll()
        ruuviTagData.removeAll()
        datasource.removeAll()
        view?.clearChartHistory()
        invalidatePendingChartComputation()
        currentFingerprint = nil
        currentAlertRangeFingerprint = nil
    }

    private func cacheCurrentChartData(
        entries: [MeasurementDisplayVariant: [ChartDataEntry]],
        measurements: [RuuviMeasurement]
    ) {
        guard let key = snapshot?.id else { return }
        let snapshots = entries.mapValues { $0.map { ChartDataEntrySnapshot(entry: $0) } }
        let cached = CachedChartData(
            modules: chartModules,
            measurements: measurements,
            entries: snapshots
        )
        chartCache[key] = cached
        updateCacheOrder(for: key)
        currentFingerprint = MeasurementFingerprint(measurements: measurements)
    }

    private func updateCacheOrder(for key: String) {
        chartCacheOrder.removeAll { $0 == key }
        chartCacheOrder.append(key)
        if chartCacheOrder.count > chartCacheLimit,
           let removed = chartCacheOrder.first {
            chartCacheOrder.removeFirst()
            chartCache.removeValue(forKey: removed)
        }
    }

    private func nextChartDataGeneration() -> Int {
        chartDataGeneration &+= 1
        return chartDataGeneration
    }

    private func invalidatePendingChartComputation() {
        chartDataGeneration &+= 1
    }

    private func alertStatesForChartModules() -> [MeasurementDisplayVariant: Bool] {
        guard let snapshot else { return [:] }
        return chartModules.reduce(into: [MeasurementDisplayVariant: Bool]()) { result, variant in
            guard let alertType = variant.toAlertType() else {
                result[variant] = false
                return
            }
            result[variant] = snapshot.getAlertConfig(for: alertType)?.isHighlighted == true
        }
    }

    private func alertRangeStatesForChartModules(
        variants: [MeasurementDisplayVariant]? = nil,
        sensor: AnyRuuviTagSensor? = nil
    ) -> [MeasurementDisplayVariant: Bool] {
        let variants = variants ?? chartModules
        let sensor = sensor ?? self.sensor

        return variants.reduce(into: [MeasurementDisplayVariant: Bool]()) { result, variant in
            result[variant] = isAlertRangeActive(for: variant, sensor: sensor)
        }
    }

    private func isAlertRangeActive(
        for variant: MeasurementDisplayVariant,
        sensor: AnyRuuviTagSensor? = nil
    ) -> Bool {
        guard let alertType = variant.toAlertType() else { return false }

        if let config = snapshot?.getAlertConfig(for: alertType) {
            return config.isActive
        }

        guard let sensor = sensor ?? self.sensor else { return false }
        return alertService.isOn(type: alertType, for: sensor)
    }

    private func alertRangeBoundsForChartModules(
        variants: [MeasurementDisplayVariant]? = nil,
        sensor: AnyRuuviTagSensor? = nil
    ) -> [MeasurementDisplayVariant: AlertRangeBounds] {
        let variants = variants ?? chartModules
        let sensor = sensor ?? self.sensor

        return variants.reduce(into: [MeasurementDisplayVariant: AlertRangeBounds]()) { result, variant in
            let bounds = variantResolver.alertBounds(
                for: variant,
                sensor: sensor,
                alertConfig: alertConfig(for: variant)
            )
            result[variant] = AlertRangeBounds(
                lower: bounds.lower,
                upper: bounds.upper
            )
        }
    }

    private func alertConfig(
        for variant: MeasurementDisplayVariant
    ) -> RuuviTagCardSnapshotAlertConfig? {
        guard let alertType = variant.toAlertType() else { return nil }
        return snapshot?.getAlertConfig(for: alertType)
    }

    private func alertRangeFingerprint(
        for variants: [MeasurementDisplayVariant],
        alertRangeStates: [MeasurementDisplayVariant: Bool],
        alertRangeBounds: [MeasurementDisplayVariant: AlertRangeBounds]
    ) -> AlertRangeFingerprint {
        let moduleFingerprints = variants.map { variant in
            let bounds = alertRangeBounds[variant]
            let isRangeVisible = settings.showAlertsRangeInGraph &&
                (alertRangeStates[variant] == true)
            return AlertRangeModuleFingerprint(
                variant: variant,
                isActive: isRangeVisible,
                lower: isRangeVisible ? bounds?.lower : nil,
                upper: isRangeVisible ? bounds?.upper : nil
            )
        }
        return AlertRangeFingerprint(
            showAlertRange: settings.showAlertsRangeInGraph,
            modules: moduleFingerprints
        )
    }

    private func alertRangeChartContext(
        for variants: [MeasurementDisplayVariant],
        sensor: AnyRuuviTagSensor?
    ) -> AlertRangeChartContext {
        let states = alertRangeStatesForChartModules(
            variants: variants,
            sensor: sensor
        )
        let bounds = alertRangeBoundsForChartModules(
            variants: variants,
            sensor: sensor
        )
        let fingerprint = alertRangeFingerprint(
            for: variants,
            alertRangeStates: states,
            alertRangeBounds: bounds
        )
        return AlertRangeChartContext(
            states: states,
            bounds: bounds,
            fingerprint: fingerprint
        )
    }

    @discardableResult
    private func rebuildChartDataIfAlertRangeChanged() -> Bool {
        guard !chartModules.isEmpty else { return false }

        let alertRangeContext = alertRangeChartContext(
            for: chartModules,
            sensor: sensor
        )

        guard alertRangeContext.fingerprint != currentAlertRangeFingerprint else {
            return false
        }

        currentAlertRangeFingerprint = alertRangeContext.fingerprint
        view?.showAlertRangeInGraph = settings.showAlertsRangeInGraph
        rebuildChartData(updateView: true)
        return true
    }

    private struct MeasurementFingerprint: Equatable {
        let count: Int
        let firstDate: Date?
        let lastDate: Date?

        init(measurements: [RuuviMeasurement]) {
            count = measurements.count
            firstDate = measurements.first?.date
            lastDate = measurements.last?.date
        }
    }

    private struct ChartDataEntrySnapshot {
        let x: Double
        let y: Double

        init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        init(entry: ChartDataEntry) {
            self.init(x: entry.x, y: entry.y)
        }

        func toEntry() -> ChartDataEntry {
            ChartDataEntry(x: x, y: y)
        }
    }

    private func restartObserving() {
        cancelScheduledAutoGattSync()
        shutDownModule()
        startObservingSensorSettingsChanges()
        startObservingCloudSyncNotification()
        observeLastOpenedChart()
        startListeningToSettings()
        startObservingNetworkSyncNotification(for: sensor)
        tryToShowSwipeUpHint()

        reloadChartsData(shouldSyncFromCloud: shouldSyncFromCloud)
        scheduleAutoGattSyncIfNeeded()
    }

    private func startObservingNetworkSyncNotification(
        for ruuviTag: RuuviTagSensor?
    ) {
        syncNotificationToken?.invalidate()
        syncNotificationToken = nil

        syncNotificationToken = NotificationCenter
            .default
            .addObserver(
                forName: .NetworkSyncHistoryDidChangeStatus,
                object: nil,
                queue: .main,
                using: { [weak self] notification in
                    guard let mac = notification.userInfo?[NetworkSyncStatusKey.mac] as? MACIdentifier,
                          let status = notification.userInfo?[NetworkSyncStatusKey.status] as? NetworkSyncStatus,
                          mac.any == ruuviTag?.macId?.any
                    else {
                        return
                    }
                    switch status {
                    case .complete:
                        self?.refreshHistory()
                    default:
                        break
                    }
                }
            )
    }

    private func shutDownModule() {
        advertisementToken?.invalidate()
        heartbeatToken?.invalidate()
        temperatureUnitToken?.invalidate()
        humidityUnitToken?.invalidate()
        pressureUnitToken?.invalidate()
        backgroundToken?.invalidate()
        graphForegroundToken?.invalidate()
        alertDidChangeToken?.invalidate()
        didConnectToken?.invalidate()
        didDisconnectToken?.invalidate()
        lnmDidReceiveToken?.invalidate()
        historySyncToken?.invalidate()
        downsampleDidChangeToken?.invalidate()
        chartDurationHourDidChangeToken?.invalidate()
        chartShowStatsStateDidChangeToken?.invalidate()
        chartDrawDotsDidChangeToken?.invalidate()
        sensorSettingsToken?.invalidate()
    }

    private func observeLastOpenedChart() {
        guard let sensor = sensor else {
            return
        }
        if let lastOpenedChart = settings.lastOpenedChart(),
           lastOpenedChart != sensor.id {
            // Don't clear history automatically
        }
        settings.setLastOpenedChart(with: sensor.id)
    }

    private func tryToShowSwipeUpHint() {
        if UIWindow.isLandscape,
           !settings.tagChartsLandscapeSwipeInstructionWasShown {
            settings.tagChartsLandscapeSwipeInstructionWasShown = true
            view?.showSwipeUpInstruction()
        }
    }

    private func stopGattSync(allowExternal: Bool = false) {
        // Lifecycle changes leave external downloads running; an explicit cancel may stop them.
        if let snapshot, isRuuviAir(snapshot) {
            guard syncStateBySnapshotId[snapshot.id]?.isSyncing == true else { return }
            guard allowExternal || !externalSyncSnapshotIds.contains(snapshot.id) else { return }
        }
        interactor?.stopSyncRecords()
            .on(success: { [weak self] _ in
                guard self?.view != nil else { return }
                self?.view?.setSyncProgressViewHidden()
            })
    }

    private func scheduleAutoGattSyncIfNeeded() {
        cancelScheduledAutoGattSync()
        guard shouldAutoStartGattSyncOnGraphOpen() else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.shouldAutoStartGattSyncOnGraphOpen() else { return }
            guard self.view?.graphIsVisibleForUser == true else { return }
            self.startSync(for: self.snapshot, source: .automatic)
        }
        autoGattSyncWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + autoGattSyncStartDelay,
            execute: workItem
        )
    }

    private func cancelScheduledAutoGattSync() {
        autoGattSyncWorkItem?.cancel()
        autoGattSyncWorkItem = nil
    }

    private func updateSyncProgress(
        _ progress: BTServiceProgress,
        for snapshot: RuuviTagCardSnapshot
    ) {
        guard var state = syncStateBySnapshotId[snapshot.id], state.isSyncing else { return }
        state.isQueued = false
        state.progress = progress
        syncStateBySnapshotId[snapshot.id] = state
        if self.snapshot?.id == snapshot.id {
            refreshSyncUIForCurrentSnapshot()
        }
    }

    private func setSyncState(
        isSyncing: Bool,
        isQueued: Bool,
        progress: BTServiceProgress?,
        for snapshot: RuuviTagCardSnapshot
    ) {
        if isSyncing {
            syncStateBySnapshotId[snapshot.id] = SnapshotGATTSyncState(
                isSyncing: true,
                isQueued: isQueued,
                progress: progress
            )
            if self.snapshot?.id == snapshot.id {
                refreshSyncUIForCurrentSnapshot()
            }
        } else {
            clearSyncState(for: snapshot.id)
        }
    }

    private func observeExternalGattSync() {
        let names: [Notification.Name] = [
            .RuuviTagReadLogsOperationDidStart,
            .RuuviTagReadLogsOperationProgress,
            .RuuviTagReadLogsOperationDidFinish,
            .RuuviTagReadLogsOperationDidFail,
        ]
        externalGattObservationTokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.handleExternalGattSync(note)
            }
        }
    }

    private func adoptExternalSyncForCurrentSnapshot() {
        guard let snapshot, isRuuviAir(snapshot) else { return }
        let luid = snapshot.identifierData.luid
        let isActive = interactor?.isSyncingRecords(for: luid) == true
        if externalSyncSnapshotIds.contains(snapshot.id), !isActive {
            externalSyncSnapshotIds.remove(snapshot.id)
            syncStateBySnapshotId.removeValue(forKey: snapshot.id)
        } else if isActive, syncStateBySnapshotId[snapshot.id]?.isSyncing != true {
            externalSyncSnapshotIds.insert(snapshot.id)
            syncStateBySnapshotId[snapshot.id] = SnapshotGATTSyncState(
                isSyncing: true,
                isQueued: interactor?.isSyncingRecordsQueued(for: luid) == true,
                progress: interactor?.currentSyncProgress(for: luid) ?? .connecting
            )
        }
    }

    private func handleExternalGattSync(_ notification: Notification) {
        let uuid: String?
        switch notification.name {
        case .RuuviTagReadLogsOperationDidStart:
            uuid = notification.userInfo?[RuuviTagReadLogsOperationDidStartKey.uuid] as? String
        case .RuuviTagReadLogsOperationProgress:
            uuid = notification.userInfo?[RuuviTagReadLogsOperationProgressKey.uuid] as? String
        case .RuuviTagReadLogsOperationDidFinish:
            uuid = notification.userInfo?[RuuviTagReadLogsOperationDidFinishKey.uuid] as? String
        default:
            uuid = notification.userInfo?[RuuviTagReadLogsOperationDidFailKey.uuid] as? String
        }
        guard let uuid,
              let target = snapshots.first(where: { $0.identifierData.luid?.value == uuid }) ??
                snapshot.flatMap({ $0.identifierData.luid?.value == uuid ? $0 : nil }),
              isRuuviAir(target),
              syncSessionIdBySnapshotId[target.id] == nil
        else { return }
        if notification.name == .RuuviTagReadLogsOperationDidFinish ||
            notification.name == .RuuviTagReadLogsOperationDidFail {
            externalSyncSnapshotIds.remove(target.id)
            syncStateBySnapshotId.removeValue(forKey: target.id)
            // Notifications are posted just before the operation leaves its queue.
            DispatchQueue.main.async { [weak self] in
                self?.refreshSyncUIForCurrentSnapshot()
                if self?.snapshot?.id == target.id {
                    self?.refreshHistory(refreshCloud: notification.name == .RuuviTagReadLogsOperationDidFinish)
                }
            }
        } else {
            externalSyncSnapshotIds.insert(target.id)
            let progress = notification.userInfo?[
                RuuviTagReadLogsOperationProgressKey.serviceProgress
            ] as? BTServiceProgress
            let points = notification.userInfo?[RuuviTagReadLogsOperationProgressKey.progress] as? Int
            syncStateBySnapshotId[target.id] = SnapshotGATTSyncState(
                isSyncing: true,
                isQueued: false,
                progress: progress ?? points.map { .reading($0) } ?? .connecting
            )
            if snapshot?.id == target.id { refreshSyncUIForCurrentSnapshot() }
        }
    }

    private func refreshSyncUIForCurrentSnapshot() {
        adoptExternalSyncForCurrentSnapshot()
        guard let snapshot else {
            output?.setGraphGattSyncInProgress(false)
            return
        }

        guard let state = syncStateBySnapshotId[snapshot.id], state.isSyncing else {
            output?.setGraphGattSyncInProgress(false)
            view?.setSync(status: nil, for: snapshot)
            return
        }

        output?.setGraphGattSyncInProgress(true)
        if state.isQueued {
            view?.setSync(status: .queued, for: snapshot)
        } else if let progress = state.progress {
            view?.setSync(status: .progress(progress), for: snapshot)
        } else {
            view?.setSync(status: nil, for: snapshot)
        }
    }

    private func isRuuviAir(_ snapshot: RuuviTagCardSnapshot) -> Bool {
        let firmwareVersion = self.snapshot?.id == snapshot.id ?
            sensor?.version ?? snapshot.displayData.version.bound : snapshot.displayData.version.bound
        let firmwareType = RuuviDataFormat.dataFormat(from: firmwareVersion)
        return firmwareType == .e1 || firmwareType == .v6
    }

    private func shouldAutoStartGattSyncOnGraphOpen() -> Bool {
        guard flags.autoSyncGattHistoryForRuuviAir else { return false }
        guard interactor?.isAutoGattSyncSuppressed() != true else { return false }
        guard let snapshot, isRuuviAir(snapshot) else { return false }
        let isCloudSensor = sensor?.isCloud ?? snapshot.metadata.isCloud
        guard !isCloudSensor else { return false }
        if interactor?.hasLoggedFirstAutoSyncGattHistoryForRuuviAir() != true {
            return true
        }
        let minimumLastSyncDateAgeMinutes = max(0, flags.autoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes)
        guard minimumLastSyncDateAgeMinutes > 0 else { return true }
        let lastAutoGattSyncAttemptDate = interactor?.getAutoGattSyncAttemptDate()
        let lastGattSyncDate = interactor?.getLastGattSyncDate()
        guard let lastSyncReferenceDate = [lastAutoGattSyncAttemptDate, lastGattSyncDate]
            .compactMap({ $0 })
            .max()
        else {
            return true
        }
        let minimumLastSyncDateAge = TimeInterval(minimumLastSyncDateAgeMinutes * 60)
        return Date().timeIntervalSince(lastSyncReferenceDate) >= minimumLastSyncDateAge
    }

    private func isActiveSyncSession(_ sessionId: UUID, for snapshotId: String) -> Bool {
        syncStateBySnapshotId[snapshotId]?.isSyncing == true &&
            syncSessionIdBySnapshotId[snapshotId] == sessionId
    }

    private func clearSyncState(for snapshotId: String) {
        externalSyncSnapshotIds.remove(snapshotId)
        syncStateBySnapshotId.removeValue(forKey: snapshotId)
        syncSessionIdBySnapshotId.removeValue(forKey: snapshotId)
        if self.snapshot?.id == snapshotId {
            refreshSyncUIForCurrentSnapshot()
        }
    }

    // swiftlint:disable:next function_body_length
    private func startListeningToSettings() {
        backgroundToken?.invalidate()
        graphForegroundToken?.invalidate()
        backgroundToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cancelHistoryExport()
            self?.cloudGraph.stop()
        }
        graphForegroundToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.usesCloudSummaries, self.view?.graphIsVisibleForUser == true else { return }
            self.loadCloudHistory()
        }
        temperatureUnitToken = NotificationCenter
            .default
            .addObserver(
                forName: .TemperatureUnitDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshHistory()
            }
        humidityUnitToken = NotificationCenter
            .default
            .addObserver(
                forName: .HumidityUnitDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] _ in
                    self?.refreshHistory()
                }
            )
        pressureUnitToken = NotificationCenter
            .default
            .addObserver(
                forName: .PressureUnitDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] _ in
                    self?.refreshHistory()
                }
            )
        downsampleDidChangeToken = NotificationCenter
            .default
            .addObserver(
                forName: .DownsampleOnDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] _ in
                    self?.refreshHistory()
                }
            )
        chartDurationHourDidChangeToken = NotificationCenter
            .default
            .addObserver(
                forName: .ChartDurationHourDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] _ in
                    guard let sSelf = self else { return }
                    sSelf.refreshHistory()
                }
            )
        chartShowStatsStateDidChangeToken = NotificationCenter
            .default
            .addObserver(
                forName: .ChartStatsOnDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] _ in
                    guard let sSelf = self else { return }
                    DispatchQueue.main.async {
                        sSelf.view?.showChartStat = sSelf.settings.chartStatsOn
                    }
                }
            )
        chartDrawDotsDidChangeToken = NotificationCenter
            .default
            .addObserver(
                forName: .ChartDrawDotsOnDidChange,
                object: nil,
                queue: .main,
                using: { _ in
                    // TODO: Add this implemention when draw dots is back.
                }
            )
        alertDidChangeToken?.invalidate()
        alertDidChangeToken = NotificationCenter
            .default
            .addObserver(
                forName: .RuuviServiceAlertDidChange,
                object: nil,
                queue: .main,
                using: { [weak self] notification in
                    self?.handleAlertDidChange(notification)
                }
            )
    }

    private func handleAlertDidChange(_ notification: Notification) {
        guard settings.showAlertsRangeInGraph,
              !chartModules.isEmpty,
              let physicalSensor = notification
                  .userInfo?[RuuviServiceAlertDidChangeKey.physicalSensor] as? PhysicalSensor,
              alertChangeBelongsToCurrentSensor(physicalSensor)
        else {
            return
        }

        updateLatestAlertStates()
        rebuildChartDataIfAlertRangeChanged()
    }

    private func alertChangeBelongsToCurrentSensor(_ physicalSensor: PhysicalSensor) -> Bool {
        guard let sensor else { return false }

        if let sensorMac = sensor.macId?.any,
           let alertMac = physicalSensor.macId?.any,
           sensorMac == alertMac {
            return true
        }

        if let sensorLuid = sensor.luid?.any,
           let alertLuid = physicalSensor.luid?.any,
           sensorLuid == alertLuid {
            return true
        }

        return sensor.id == physicalSensor.id
    }

    private func startObservingSensorSettingsChanges() {
        if let ruuviTag = sensor {
            sensorSettingsToken = ruuviReactor.observe(ruuviTag) { [weak self] reactorChange in
                guard let self else { return }
                switch reactorChange {
                case let .update(settings):
                    self.sensorSettings = settings
                    self.reloadChartsWithSensorSettingsChanges()
                case let .insert(sensorSettings):
                    self.sensorSettings = sensorSettings
                    self.reloadChartsWithSensorSettingsChanges()
                case let .initial(initialSensorSettings):
                    self.sensorSettings = initialSensorSettings.first
                case let .error(error):
                    self.errorPresenter.present(error: error)
                case .delete:
                    self.sensorSettings = nil
                    self.reloadChartsWithSensorSettingsChanges()
                }
            }
        }
    }

    private func startObservingCloudSyncNotification() {
        historySyncToken = NotificationCenter
            .default
            .addObserver(
                forName: .NetworkSyncHistoryDidChangeStatus,
                object: nil,
                queue: .main,
                using: { [weak self] notification in
                    guard let mac = notification.userInfo?[NetworkSyncStatusKey.mac] as? MACIdentifier,
                          let status = notification.userInfo?[NetworkSyncStatusKey.status] as? NetworkSyncStatus,
                          mac.any == self?.sensor?.macId?.any
                    else {
                        return
                    }
                    if status == .complete {
                        self?.refreshHistory()
                    }
                }
            )
    }

    private func reloadChartsWithSensorSettingsChanges() {
        if usesCloudSummaries {
            // The cloud loader publishes loading/empty state itself. An unchanged
            // settings notification can be a no-op and must not hide an empty result.
            loadCloudHistory()
            return
        }
        isLoadingHistory = true
        view?.setChartLoading(hideCharts: false)
        refreshHistory()
    }

    private func stopRunningProcesses() {
        cloudGraph.stop()
        interactor?.stopObservingTags()
        interactor?.stopObservingRuuviTagsData()
        stopGattSync()
    }
}

extension CardsGraphPresenter: CardsGraphViewInteractorOutput {
    func interactorDidFinishLoadingHistory() {
        guard !usesCloudSummaries else { return }
        isLoadingHistory = false
        shouldRefreshEmptyStateAfterLoad = true
    }

    func updateLatestRecord(_ record: RuuviTagSensorRecord) {
        // No op.
    }

    func createChartModules(from: [MeasurementDisplayVariant]) {
        guard !usesCloudSummaries else { return }
        guard view != nil else { return }
        let filtered = filteredVariants(from: from)
        chartModules = filtered.isEmpty ? from : filtered
        view?.createChartViews(from: chartModules)
        if chartModules.isEmpty, !isLoadingHistory {
            view?.setHasChartData(false)
        }
        if let pending = pendingScrollRequest {
            scroll(to: pending.type, variant: pending.variant)
        }
    }

    func interactorDidError(_ error: RUError) {
        errorPresenter.present(error: error)
    }

    func interactorDidUpdate(sensor: AnyRuuviTagSensor) {
        self.sensor = sensor
        guard !usesCloudSummaries else { return }
        let newMeasurements = interactor?.ruuviTagData ?? []
        let newFingerprint = MeasurementFingerprint(measurements: newMeasurements)
        ruuviTagData = newMeasurements
        if newFingerprint == currentFingerprint {
            if rebuildChartDataIfAlertRangeChanged() {
                shouldRefreshEmptyStateAfterLoad = false
                return
            }
            if shouldRefreshEmptyStateAfterLoad {
                let hasData = !datasource.isEmpty
                view?.setHasChartData(hasData)
                shouldRefreshEmptyStateAfterLoad = false
            }
            return
        }
        shouldRefreshEmptyStateAfterLoad = false
        rebuildChartData(updateView: true)
    }

    func insertMeasurements(_ newValues: [RuuviMeasurement]) {
        guard !usesCloudSummaries else { return }
        guard view != nil else { return }

        // If user is scrolling, queue the measurements instead of updating immediately
        if isUserScrolling {
            pendingMeasurements.append(contentsOf: newValues)
            return
        }

        ruuviTagData = interactor?.ruuviTagData ?? []

        let entries = collectChartEntries(
            from: newValues,
            variants: chartModules
        )

        view?.updateChartViewData(
            entries,
            isFirstEntry: ruuviTagData.count == 1,
            firstEntry: ruuviTagData.first,
            settings: settings
        )
        if !newValues.isEmpty {
            view?.setHasChartData(true)
        }

        // Update the latest measurement label.
        if let lastMeasurement = newValues.last {
            updateLatestMeasurement(lastMeasurement)
        }
        rebuildChartData(updateView: false)
    }

    private func updateLatestMeasurement(_ measurement: RuuviMeasurement) {
        let latestEntries = chartModules.reduce(
            into: [MeasurementDisplayVariant: ChartDataEntry?]()
        ) {
            result,
            variant in
            result[variant] = chartEntry(
                for: measurement,
                variant: variant
            )
        }

        view?.updateLatestMeasurement(
            latestEntries,
            alertStates: alertStatesForChartModules(),
            settings: settings
        )
    }

    private func updateLatestAlertStates() {
        view?.updateLatestAlertStates(alertStatesForChartModules())
    }

    private func createChartData() {
        rebuildChartData(updateView: true)
    }

    private func rebuildChartData(updateView: Bool) {
        if usesCloudSummaries {
            loadCloudHistory() // Visibility and unit changes also update the decoder's metric set.
            if let viewport = cloudGraph.viewport { renderCloudHistory(viewport) }
            return
        }
        guard view != nil else { return }
        let variants = chartModules
        let measurements = ruuviTagData
        let alertRangeContext = alertRangeChartContext(for: variants, sensor: sensor)

        if handleEmptyChartDataIfNeeded(
            variants: variants,
            measurements: measurements,
            alertRangeContext: alertRangeContext,
            updateView: updateView
        ) {
            return
        }

        let generation = nextChartDataGeneration()
        chartComputationQueue.async { [weak self] in
            guard let self else { return }
            let chartEntries = self.collectChartEntries(
                from: measurements,
                variants: variants
            )
            let models = self.buildChartModels(
                for: variants,
                entries: chartEntries,
                alertRangeStates: alertRangeContext.states,
                alertRangeBounds: alertRangeContext.bounds
            )

            DispatchQueue.main.async { [weak self] in
                guard let self,
                      generation == self.chartDataGeneration else { return }
                self.datasource = models
                let hasData = chartEntries.contains(where: { !$0.value.isEmpty })
                if !self.isLoadingHistory || hasData {
                    self.view?.setHasChartData(hasData)
                }
                if updateView, !self.isLoadingHistory || !models.isEmpty {
                    self.view?.setChartViewData(from: models, settings: self.settings)
                    if let lastMeasurement = measurements.last {
                        self.updateLatestMeasurement(lastMeasurement)
                    }
                }
                self.cacheCurrentChartData(
                    entries: chartEntries,
                    measurements: measurements
                )
                if updateView {
                    self.currentAlertRangeFingerprint = alertRangeContext.fingerprint
                }
            }
        }
    }

    private func handleEmptyChartDataIfNeeded(
        variants: [MeasurementDisplayVariant],
        measurements: [RuuviMeasurement],
        alertRangeContext: AlertRangeChartContext,
        updateView: Bool
    ) -> Bool {
        guard variants.isEmpty else { return false }

        if updateView {
            view?.setChartViewData(from: [], settings: settings)
            currentAlertRangeFingerprint = alertRangeContext.fingerprint
        }
        view?.setHasChartData(false)
        cacheCurrentChartData(entries: [:], measurements: measurements)
        return true
    }

    private func buildChartModels(
        for variants: [MeasurementDisplayVariant],
        entries: [MeasurementDisplayVariant: [ChartDataEntry]],
        alertRangeStates: [MeasurementDisplayVariant: Bool],
        alertRangeBounds: [MeasurementDisplayVariant: AlertRangeBounds]
    ) -> [RuuviGraphViewDataModel] {
        var models: [RuuviGraphViewDataModel] = []

        for variant in variants {
            guard let variantEntries = entries[variant], !variantEntries.isEmpty else {
                continue
            }

            let bounds = alertRangeBounds[variant] ?? AlertRangeBounds(
                lower: nil,
                upper: nil
            )
            let shouldShowAlertRange = settings.showAlertsRangeInGraph &&
                (alertRangeStates[variant] == true)
            let dataSet = RuuviGraphDataSetFactory.newDataSet(
                upperAlertValue: bounds.upper,
                entries: variantEntries,
                lowerAlertValue: bounds.lower,
                showAlertRangeInGraph: shouldShowAlertRange
            )
            let model = RuuviGraphViewDataModel(
                upperAlertValue: bounds.upper,
                variant: variant,
                chartData: LineChartData(dataSet: dataSet),
                lowerAlertValue: bounds.lower
            )
            models.append(model)
        }

        return models
    }

    // Draw dots is disabled for v1.3.0 onwards until further notice.
    private func drawCirclesIfNeeded(for chartData: LineChartData?, entriesCount: Int? = nil) {
        if let dataSet = chartData?.dataSets.first as? LineChartDataSet {
            let count: Int = if let entriesCount {
                entriesCount
            } else {
                dataSet.entries.count
            }
            switch count {
            case 1:
                dataSet.circleRadius = 6
                dataSet.drawCirclesEnabled = true
            default:
                dataSet.circleRadius = 0.8
                dataSet.drawCirclesEnabled = settings.chartDrawDotsOn
            }
        }
    }

    private func chartEntry(for data: RuuviMeasurement, variant: MeasurementDisplayVariant) -> ChartDataEntry? {
        guard
            let y = variantResolver.value(
                for: data,
                variant: variant,
                sensorSettings: sensorSettings,
                configuration: .cardsGraph
            ),
            y.isFinite
        else {
            return nil
        }

        let x = data.date.timeIntervalSince1970
        guard x.isFinite else { return nil }

        return ChartDataEntry(x: x, y: y)
    }

    private func collectChartEntries(
        from measurements: [RuuviMeasurement],
        variants: [MeasurementDisplayVariant]
    ) -> [MeasurementDisplayVariant: [ChartDataEntry]] {
        var result: [MeasurementDisplayVariant: [ChartDataEntry]] = [:]
        let cutoff = RuuviHistoryWindow.start(
            limitHours: SensorHistoryRetention.localDays * 24,
            requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
        )

        for measurement in measurements where measurement.date >= cutoff {
            for variant in variants {
                guard let entry = chartEntry(
                    for: measurement,
                    variant: variant
                ) else {
                    continue
                }
                result[variant, default: []].append(entry)
            }
        }

        return result
    }

    private func resolveVariant(
        for measurementType: MeasurementType,
        preferredVariant: MeasurementDisplayVariant?
    ) -> MeasurementDisplayVariant? {
        if let preferred = preferredVariant,
           chartModules.contains(preferred) {
            return preferred
        }

        switch measurementType {
        case .humidity:
            return chartModules.first { $0.type.isSameCase(as: measurementType) }
        default:
            return chartModules.first { $0.type.isSameCase(as: measurementType) }
        }
    }

    private func filteredVariants(from modules: [MeasurementDisplayVariant]) -> [MeasurementDisplayVariant] {
        guard let visibility = snapshot?.displayData.measurementVisibility else {
            return modules
        }
        return modules.filter { variant in
            visibility.visibleVariants.contains(where: { $0 == variant })
        }
    }

    private func applyVisibilityChangeIfNeeded() {
        let orderedVariants = orderedChartMeasurementVariants()
        let filtered = filteredVariants(from: orderedVariants)
        guard filtered != chartModules else { return }
        chartModules = filtered
        view?.createChartViews(from: chartModules)
        createChartData()
        if let pending = pendingScrollRequest {
            scroll(to: pending.type, variant: pending.variant)
        }
    }

    private func orderedChartMeasurementVariants() -> [MeasurementDisplayVariant] {
        let profile: MeasurementDisplayProfile
        if let sensor {
            profile = RuuviTagDataService.measurementDisplayProfile(for: sensor)
        } else if let snapshot {
            profile = RuuviTagDataService.measurementDisplayProfile(for: snapshot)
        } else {
            profile = RuuviTagDataService.defaultMeasurementDisplayProfile()
        }

        return profile.orderedVisibleVariants(for: .graph)
    }
}

// MARK: - Current-cloud aggregated history
extension CardsGraphPresenter {
    private func exportCloudHistory(xlsx: Bool) {
        guard !isExportingHistory, historyExportTask == nil, let sensor, let cloud, let scope = cloud.historyCacheScope,
              let interactor, let exporter = exportService as? RuuviServiceHistoryExport,
              let timeline = cloudGraph.viewport?.timeline, let mac = snapshot?.identifierData.mac else { return }
        let sensorSettings = sensorSettings
        cloudGraph.stop()
        isExportingHistory = true
        historyExportTask = Task { @MainActor [weak self] in
            let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer {
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
                self?.historyExportTask = nil
                self?.isExportingHistory = false
                if !Task.isCancelled, self?.view?.graphIsVisibleForUser == true { self?.loadCloudHistory() }
            }
            do {
                let query = try CloudGraphQuery(sensors: [mac.value], since: timeline.since, until: timeline.until)
                let url = try await exporter.historyLog(name: sensor.name, version: sensor.version,
                    settings: sensorSettings, xlsx: xlsx) { consume in
                        try await CloudHistoryRecordExporter.read(query: query, scope: scope, cloud: cloud,
                            localID: sensor.id, interactor: interactor, consume: consume)
                    }
                try CloudHistoryRecordExporter.validateForSharing(url) {
                    try Task.checkCancellation()
                    guard cloud.historyCacheScope == scope else { throw CloudGraphError.unauthorized }
                    guard self?.sensor?.id == sensor.id, self?.view?.graphIsVisibleForUser == true else { throw CancellationError() }
                }
                self?.isExportingHistory = false
                self?.view?.showExportSheet(with: url)
            } catch is CancellationError {
                // Cancelling export is a user action and must not show an error.
            } catch {
                self?.isExportingHistory = false
                self?.errorPresenter.present(error: CloudHistoryPresentationError(error))
            }
        }
    }
    func viewDidChangeGraphViewport(_ range: ClosedRange<Double>) {
        guard usesCloudSummaries else { return }
        cloudGraph.move(to: range)
    }

    func viewDidChangeGraphInteraction(active: Bool) {
        guard usesCloudSummaries else { return }
        graphInteractionActive = active
        cloudGraph.setInteraction(active: active || isUserScrolling)
    }

    private func refreshHistory(refreshCloud: Bool = false) {
        if usesCloudSummaries {
            loadCloudHistory()
            if refreshCloud { cloudGraph.refreshAfterSync() }
        } else { interactor?.restartObservingData() }
    }

    private func loadCloudHistory() {
        guard usesCloudSummaries, let mac = snapshot?.identifierData.mac else { return }
        // The loader's progress callback owns loading state. Repeated sensor
        // notifications can be a no-op and must not leave an idle graph loading.
        let hours = settings.chartShowAll ? historyLimitHours : min(historyLimitHours, max(1, settings.chartDurationHours))
        let metrics = filteredVariants(from: orderedChartMeasurementVariants()).compactMap {
            CloudGraphAdapter.metric(for: $0, settings: settings)
        }
        guard !metrics.isEmpty else {
            cloudGraph.stop(clear: true)
            isLoadingHistory = false
            datasource.removeAll()
            view?.clearChartHistory()
            view?.setHasChartData(false)
            return
        }
        let decoder = RawHistoryGraphDecoder(resolver: variantResolver, sensorSettings: sensorSettings, metrics: metrics)
        let revision = "\(sensorSettings?.temperatureOffset ?? 0)/\(sensorSettings?.humidityOffset ?? 0)/\(sensorSettings?.pressureOffset ?? 0)"
        let localID = sensor?.id ?? mac.value
        let local: CloudHistoryLocalMerger.Load = { [weak interactor] range, cursor in
            guard let interactor else { throw CancellationError() }
            let before = try cursor.map { value -> HistoryRecordCursor in
                guard let data = Data(base64Encoded: value) else { throw CloudGraphError.invalid("Invalid local history cursor.") }
                return try JSONDecoder().decode(HistoryRecordCursor.self, from: data)
            }
            let page = try await interactor.historyPage(sensor: localID,
                from: Date(timeIntervalSince1970: Double(range.lowerBound)),
                to: Date(timeIntervalSince1970: Double(range.upperBound) + 0.999), before: before)
            return CloudHistoryLocalMerger.Page(readings: page.records.map {
                (Int64(floor($0.date.timeIntervalSince1970)), decoder.values($0.with(sensorSettings: nil).measurement))
            }, next: try page.next.map { try JSONEncoder().encode($0).base64EncodedString() })
        }
        if let selected = customHistory {
            let oldest = Int64(Date().timeIntervalSince1970) - Int64(historyLimitHours) * 3600
            if selected.upperBound <= oldest { customHistory = nil }
            else { customHistory = max(oldest, selected.lowerBound)...selected.upperBound }
        }
        cloudGraph.start(sensor: mac.value, hours: hours, metrics: metrics, revision: revision,
                         selected: customHistory, local: local, decode: decoder.values)
    }

    private func renderCloudHistory(_ viewport: CloudGraphViewport, preservingViewport: Bool = true) {
        let began = ProcessInfo.processInfo.systemUptime
        let variants = filteredVariants(from: orderedChartMeasurementVariants())
        let alertContext = alertRangeChartContext(for: variants, sensor: sensor)
        currentAlertRangeFingerprint = alertContext.fingerprint
        let models = variants.compactMap { variant in
            CloudGraphAdapter.model(
                viewport: viewport, variant: variant, settings: settings,
                lowerAlertValue: alertContext.bounds[variant]?.lower,
                upperAlertValue: alertContext.bounds[variant]?.upper,
                showAlertRangeInGraph: settings.showAlertsRangeInGraph && alertContext.states[variant] == true,
                includeEmpty: true
            )
        }
        let modules = models.map(\.variant)
        let modulesChanged = chartModules != modules
        chartModules = modules
        datasource = models
        if modulesChanged || !preservingViewport { view?.createChartViews(from: modules) }
        view?.setChartViewData(from: models, settings: settings, preservingViewport: preservingViewport)
        let metrics = variants.compactMap { CloudGraphAdapter.metric(for: $0, settings: settings) }
        view?.setHasChartData(!CloudGraphAdapter.isEmptyHistoryWindow(viewport, metrics: metrics))
        if let record = snapshot?.latestRawRecord { updateLatestMeasurement(record.measurement) }
        if let pending = pendingScrollRequest { scroll(to: pending.type, variant: pending.variant) }
        GraphInteractionDiagnostics.record(
            "publish detail=\(viewport.detail != nil)"
            + " resolution=\(viewport.detail?.resolutionSeconds ?? viewport.overview.resolutionSeconds)"
            + " prepare_ms=\((ProcessInfo.processInfo.systemUptime - began) * 1000)"
        )
    }
}

// swiftlint:enable file_length
