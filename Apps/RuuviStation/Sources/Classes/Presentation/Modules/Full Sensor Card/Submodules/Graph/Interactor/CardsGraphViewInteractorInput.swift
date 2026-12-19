import BTKit
import Foundation
import Future
import RuuviOntology

protocol CardsGraphViewInteractorInput: AnyObject {
    var ruuviTagData: [RuuviMeasurement] { get }
    var lastMeasurement: RuuviMeasurement? { get }
    func historyPage(sensor: String, from: Date, to: Date, before: HistoryRecordCursor?) async throws -> HistoryRecordPage
    func configure(
        withTag ruuviTag: AnyRuuviTagSensor,
        andSettings settings: SensorSettings?,
        syncFromCloud: Bool
    )
    func configureCloudGraph(withTag sensor: AnyRuuviTagSensor, settings: SensorSettings?)
    func updateSensorSettings(settings: SensorSettings?)
    func restartObservingTags()
    func stopObservingTags()
    func restartObservingData()
    func stopObservingRuuviTagsData()
    func export() -> Future<URL, RUError>
    func syncRecords(progress: ((BTServiceProgress) -> Void)?) -> Future<Void, RUError>
    func stopSyncRecords() -> Future<Bool, RUError>
    func isSyncingAnyRecords() -> Bool
    func isSyncingRecords(for luid: LocalIdentifier?) -> Bool
    func isSyncingRecordsQueued(for luid: LocalIdentifier?) -> Bool
    func currentSyncProgress(for luid: LocalIdentifier?) -> BTServiceProgress?
    func isAutoGattSyncSuppressed() -> Bool
    func getLastGattSyncDate() -> Date?
    func getAutoGattSyncAttemptDate() -> Date?
    func setAutoGattSyncAttemptDate(_ date: Date?)
    func hasLoggedFirstAutoSyncGattHistoryForRuuviAir() -> Bool
    func setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(_ logged: Bool)
    func deleteAllRecords(for sensor: RuuviTagSensor) -> Future<Void, RUError>
    func updateChartShowMinMaxAvgSetting(with show: Bool)
}

extension CardsGraphViewInteractorInput {
    func historyPage(sensor _: String, from _: Date, to _: Date, before _: HistoryRecordCursor?) async throws
        -> HistoryRecordPage {
        HistoryRecordPage(records: [], next: nil)
    }
    func configureCloudGraph(withTag sensor: AnyRuuviTagSensor, settings: SensorSettings?) {
        configure(withTag: sensor, andSettings: settings, syncFromCloud: false)
    }
}
