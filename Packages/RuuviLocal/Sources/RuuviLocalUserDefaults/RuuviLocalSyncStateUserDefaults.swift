import Foundation
import RuuviOntology

final class RuuviLocalSyncStateUserDefaults: RuuviLocalSyncState {
    private let syncStatusPrefix = "RuuviLocalSyncStateUserDefaults.syncState."
    private let syncStatusHistoryPrefix = "RuuviLocalSyncStateUserDefaults.syncStatusHistoryPrefix."
    private let syncDatePrefix = "RuuviLocalSyncStateUserDefaults.syncDate."
    private let latestCloudMeasurementDatePrefix = "RuuviLocalSyncStateUserDefaults.latestCloudMeasurementDate."
    private let cloudMeasurementSyncDateKey = "RuuviLocalSyncStateUserDefaults.cloudMeasurementSyncDate"
    private let cloudMeasurementDatesSyncedKey = "RuuviLocalSyncStateUserDefaults.cloudMeasurementDatesSynced"
    /// Shared by every instance: the dates are compared and written as one step.
    private static let cloudMeasurementLock = NSLock()
    private let syncDateAllIDKey = "RuuviLocalSyncStateUserDefaults.syncDateAllIDKey."
    private let fullHistorySyncPrefix = "RuuviLocalSyncStateUserDefaults.fullHistorySyncPrefix."
    private let gattSyncDatePrefix = "RuuviLocalSyncStateUserDefaults.gattSyncDate."
    private let autoGattSyncAttemptDatePrefix = "RuuviLocalSyncStateUserDefaults.autoGattSyncAttemptDate."
    private let firstAutoGattSyncLogPrefix = "RuuviLocalSyncStateUserDefaults.firstAutoGattSyncLog."
    private var syncingEnqueue: [AnyMACIdentifier] = []
    private let autoGattSyncSuppressionLock = NSLock()
    private var autoGattSyncSuppressedSensors = Set<String>()

    func setSyncStatus(_ status: NetworkSyncStatus) {
        DispatchQueue.main.async { [weak self] in
            self?.syncStatus = status
        }
    }

    func setSyncStatusLatestRecord(_ status: NetworkSyncStatus, for macId: MACIdentifier) {
        UserDefaults.standard.set(status.rawValue, forKey: syncStatusPrefix + macId.mac)
        DispatchQueue.main.async {
            NotificationCenter
                .default
                .post(name: .NetworkSyncLatestDataDidChangeStatus, object: nil, userInfo: [
                    NetworkSyncStatusKey.status: status,
                    NetworkSyncStatusKey.mac: macId,
                ])
        }
    }

    func getSyncStatusLatestRecord(for macId: MACIdentifier) -> NetworkSyncStatus {
        let value = UserDefaults.standard.integer(forKey: syncStatusPrefix + macId.mac)
        return NetworkSyncStatus(rawValue: value) ?? .none
    }

    func setSyncStatusHistory(_ status: NetworkSyncStatus, for macId: MACIdentifier?) {
        guard let macId else { return }
        UserDefaults.standard.set(status.rawValue, forKey: syncStatusHistoryPrefix + macId.mac)
        DispatchQueue.main.async {
            NotificationCenter
                .default
                .post(name: .NetworkSyncHistoryDidChangeStatus, object: nil, userInfo: [
                    NetworkSyncStatusKey.status: status,
                    NetworkSyncStatusKey.mac: macId,
                ])
        }
    }

    func setSyncDate(_ date: Date?, for macId: MACIdentifier?) {
        guard let macId else { return }
        UserDefaults.standard.set(date, forKey: syncDatePrefix + macId.mac)
    }

    func getSyncDate(for macId: MACIdentifier?) -> Date? {
        guard let macId else { assertionFailure(); return nil }
        return UserDefaults.standard.value(forKey: syncDatePrefix + macId.mac) as? Date
    }

    func setLatestCloudMeasurementDate(_ date: Date?, for macId: MACIdentifier?) {
        guard let macId else { return }
        Self.cloudMeasurementLock.lock()
        defer { Self.cloudMeasurementLock.unlock() }
        UserDefaults.standard.set(date, forKey: latestCloudMeasurementDateKey(for: macId))
    }

    func getLatestCloudMeasurementDate(for macId: MACIdentifier?) -> Date? {
        guard let macId else { return nil }
        return UserDefaults.standard.value(forKey: latestCloudMeasurementDateKey(for: macId)) as? Date
    }

    func advanceLatestCloudMeasurementDate(to date: Date, for macId: MACIdentifier?) {
        guard let macId else { return }
        Self.cloudMeasurementLock.lock()
        defer { Self.cloudMeasurementLock.unlock() }
        advanceLatestCloudMeasurementDateLocked(to: date, for: macId)
    }

    func setCloudMeasurementSyncDate(_ date: Date?) {
        Self.cloudMeasurementLock.lock()
        defer { Self.cloudMeasurementLock.unlock() }
        UserDefaults.standard.set(date, forKey: cloudMeasurementSyncDateKey)
        UserDefaults.standard.set(date != nil, forKey: cloudMeasurementDatesSyncedKey)
    }

    func getCloudMeasurementSyncDate() -> Date? {
        UserDefaults.standard.value(forKey: cloudMeasurementSyncDateKey) as? Date
    }

    func carryOverCloudConnectionAlertState(latestCloudRecordDate: Date?, for macId: MACIdentifier?) {
        Self.cloudMeasurementLock.lock()
        defer { Self.cloudMeasurementLock.unlock() }
        guard !UserDefaults.standard.bool(forKey: cloudMeasurementDatesSyncedKey) else { return }
        // Removing a sensor or clearing its history resets the sync date this is copied from.
        if getCloudMeasurementSyncDate() == nil, let syncDate = getSyncDate() {
            UserDefaults.standard.set(syncDate, forKey: cloudMeasurementSyncDateKey)
        }
        if let latestCloudRecordDate, let macId {
            advanceLatestCloudMeasurementDateLocked(to: latestCloudRecordDate, for: macId)
        }
    }

    private func advanceLatestCloudMeasurementDateLocked(to date: Date, for macId: MACIdentifier) {
        let key = latestCloudMeasurementDateKey(for: macId)
        if let stored = UserDefaults.standard.value(forKey: key) as? Date, stored >= date { return }
        UserDefaults.standard.set(date, forKey: key)
    }

    /// Cloud sync matches cloud and local sensors by their last three MAC bytes,
    /// so the writer and the readers may hold different full MACs for one sensor.
    private func latestCloudMeasurementDateKey(for macId: MACIdentifier) -> String {
        latestCloudMeasurementDatePrefix + macId.mac.macSuffix
    }

    func setGattSyncDate(_ date: Date?, for macId: MACIdentifier?) {
        guard let macId else { return }
        UserDefaults.standard.set(date, forKey: gattSyncDatePrefix + macId.mac)
    }

    func getGattSyncDate(for macId: MACIdentifier?) -> Date? {
        guard let macId else { assertionFailure(); return nil }
        return UserDefaults.standard.value(forKey: gattSyncDatePrefix + macId.mac) as? Date
    }

    func setAutoGattSyncAttemptDate(_ date: Date?, for macId: MACIdentifier?) {
        guard let macId else { return }
        UserDefaults.standard.set(date, forKey: autoGattSyncAttemptDatePrefix + macId.mac)
    }

    func getAutoGattSyncAttemptDate(for macId: MACIdentifier?) -> Date? {
        guard let macId else { assertionFailure(); return nil }
        return UserDefaults.standard.value(forKey: autoGattSyncAttemptDatePrefix + macId.mac) as? Date
    }

    func setAutoGattSyncSuppressed(_ suppressed: Bool, for macId: MACIdentifier?) {
        guard let macId else { return }
        autoGattSyncSuppressionLock.lock()
        defer { autoGattSyncSuppressionLock.unlock() }
        if suppressed {
            autoGattSyncSuppressedSensors.insert(macId.mac)
        } else {
            autoGattSyncSuppressedSensors.remove(macId.mac)
        }
    }

    func isAutoGattSyncSuppressed(for macId: MACIdentifier?) -> Bool {
        guard let macId else { return false }
        autoGattSyncSuppressionLock.lock()
        defer { autoGattSyncSuppressionLock.unlock() }
        return autoGattSyncSuppressedSensors.contains(macId.mac)
    }

    func resetAutoGattSyncSuppression() {
        autoGattSyncSuppressionLock.lock()
        defer { autoGattSyncSuppressionLock.unlock() }
        autoGattSyncSuppressedSensors.removeAll()
    }

    func setHasLoggedFirstAutoSyncGattHistoryForRuuviAir(_ logged: Bool, for macId: MACIdentifier?) {
        guard let macId else { return }
        UserDefaults.standard.set(logged, forKey: firstAutoGattSyncLogPrefix + macId.mac)
    }

    func hasLoggedFirstAutoSyncGattHistoryForRuuviAir(for macId: MACIdentifier?) -> Bool {
        guard let macId else { return false }
        return UserDefaults.standard.bool(forKey: firstAutoGattSyncLogPrefix + macId.mac)
    }

    func setSyncDate(_ date: Date?) {
        UserDefaults.standard.set(date, forKey: syncDateAllIDKey)
        setSyncStatus(.none)
    }

    func getSyncDate() -> Date? {
        UserDefaults.standard.value(forKey: syncDateAllIDKey) as? Date
    }

    func setDownloadFullHistory(for macId: MACIdentifier?, downloadFull: Bool?) {
        guard let macId else { return }
        if let downloadFull {
            UserDefaults.standard.set(downloadFull, forKey: fullHistorySyncPrefix + macId.mac)
        } else {
            UserDefaults.standard.removeObject(forKey: fullHistorySyncPrefix + macId.mac)
        }
    }

    func downloadFullHistory(for macId: MACIdentifier?) -> Bool? {
        guard let macId else { assertionFailure(); return nil }
        return UserDefaults.standard.value(forKey: fullHistorySyncPrefix + macId.mac) as? Bool
    }

    @UserDefault("RuuviLocalSyncStateUserDefaults.syncStatus", defaultValue: 0)
    private var syncStatusInt: Int

    var syncStatus: NetworkSyncStatus {
        get {
            NetworkSyncStatus(rawValue: syncStatusInt) ?? NetworkSyncStatus.none
        }
        set {
            syncStatusInt = newValue.rawValue
            NotificationCenter
                .default
                .post(name: .NetworkSyncDidChangeCommonStatus, object: self, userInfo: [
                    NetworkSyncStatusKey.status: newValue
                ])
        }
    }
}
