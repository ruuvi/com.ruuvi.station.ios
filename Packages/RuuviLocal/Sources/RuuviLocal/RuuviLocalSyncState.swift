import Foundation
import RuuviOntology

public enum NetworkSyncStatus: Int {
    case none = 0
    case syncing
    case complete
    case onError
}

public enum NetworkSyncStatusKey: String {
    case mac
    case status
}

public extension Notification.Name {
    static let NetworkSyncLatestDataDidChangeStatus =
        Notification.Name("NetworkPersistence.NetworkSyncLatestDataDidChangeStatus")
    static let NetworkSyncHistoryDidChangeStatus =
        Notification.Name("NetworkPersistence.NetworkSyncHistoryDidChangeStatus")
    static let NetworkSyncDidChangeCommonStatus =
        Notification.Name("NetworkPersistence.DidChangeCommonStatus")
    static let NetworkSyncDidFailForAuthorization =
        Notification.Name("NetworkPersistence.NetworkSyncDidFailForAuthorization")
}

public protocol RuuviLocalSyncState {
    func setSyncStatus(_ status: NetworkSyncStatus)
    func setSyncStatusLatestRecord(_ status: NetworkSyncStatus, for macId: MACIdentifier)
    func getSyncStatusLatestRecord(for macId: MACIdentifier) -> NetworkSyncStatus
    func setSyncStatusHistory(_ status: NetworkSyncStatus, for macId: MACIdentifier?)
    func setSyncDate(_ date: Date?, for macId: MACIdentifier?)
    func getSyncDate(for macId: MACIdentifier?) -> Date?
    /// Date of the latest measurement the cloud holds for the sensor, even when a newer
    /// Bluetooth measurement is stored locally.
    func setLatestCloudMeasurementDate(_ date: Date?, for macId: MACIdentifier?)
    func getLatestCloudMeasurementDate(for macId: MACIdentifier?) -> Date?
    /// Atomically stores the date unless a later one is stored: overlapping syncs can finish
    /// out of order, and the cloud's latest measurement never moves back.
    func advanceLatestCloudMeasurementDate(to date: Date, for macId: MACIdentifier?)
    /// When a sync last stored the latest cloud measurement dates. Unlike the sync date,
    /// removing a sensor or clearing its history does not reset it.
    func setCloudMeasurementSyncDate(_ date: Date?)
    func getCloudMeasurementSyncDate() -> Date?
    /// Atomically carries the sync date and a cached cloud record's date over from before these
    /// dates were stored, so an alert firing before an app update keeps firing. Does nothing once
    /// a sync has stored them: from then on a missing date means no cloud measurement.
    func carryOverCloudConnectionAlertState(latestCloudRecordDate: Date?, for macId: MACIdentifier?)
    func setGattSyncDate(_ date: Date?, for macId: MACIdentifier?)
    func getGattSyncDate(for macId: MACIdentifier?) -> Date?
    func setAutoGattSyncAttemptDate(_ date: Date?, for macId: MACIdentifier?)
    func getAutoGattSyncAttemptDate(for macId: MACIdentifier?) -> Date?
    /// In-memory suppression after clearing history; manual sync remains available.
    func setAutoGattSyncSuppressed(_ suppressed: Bool, for macId: MACIdentifier?)
    func isAutoGattSyncSuppressed(for macId: MACIdentifier?) -> Bool
    /// Called when a new foreground session begins.
    func resetAutoGattSyncSuppression()
    func setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(_ logged: Bool, for macId: MACIdentifier?)
    func hasLoggedFirstAutoSyncGattHistoryForRuuviAir(for macId: MACIdentifier?) -> Bool
    func setSyncDate(_ date: Date?)
    func getSyncDate() -> Date?
    func setDownloadFullHistory(for macId: MACIdentifier?, downloadFull: Bool?)
    func downloadFullHistory(for macId: MACIdentifier?) -> Bool?
}
