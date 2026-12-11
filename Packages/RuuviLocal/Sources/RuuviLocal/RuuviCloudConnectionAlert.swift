import Foundation
import RuuviOntology

/// Shared by the cloud connection alert and its dashboard and sensor card indicators.
public enum RuuviCloudConnectionAlert {
    /// As on Android, the alert is about the cloud as of the last sync: neither a fresh Bluetooth
    /// measurement nor time passing between syncs changes it.
    public static func isTriggered(
        latestCloudMeasurement: Date?,
        lastCloudSync: Date?,
        unseenDuration: TimeInterval
    ) -> Bool {
        // Unknown is not offline: the dates are missing until the first sync delivers them.
        guard let latestCloudMeasurement, let lastCloudSync else { return false }
        return lastCloudSync.timeIntervalSince(latestCloudMeasurement) > unseenDuration
    }
}

public extension RuuviLocalSyncState {
    /// A cloud record in the latest-record table is the only trace of the cloud date an install
    /// has before its first sync after an app update.
    func carryOverCloudConnectionAlertState(
        from latestRecord: RuuviTagSensorRecord?, for macId: MACIdentifier?
    ) {
        carryOverCloudConnectionAlertState(
            latestCloudRecordDate: latestRecord?.source == .ruuviNetwork ? latestRecord?.date : nil,
            for: macId
        )
    }
}
