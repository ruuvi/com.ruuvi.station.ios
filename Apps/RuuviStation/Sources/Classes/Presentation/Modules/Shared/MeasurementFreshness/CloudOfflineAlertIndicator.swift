import Foundation
import RuuviOntology

/// Cloud offline alert indicators shared by the dashboard and the sensor card.
extension RuuviTagCardSnapshot {
    static let cloudOfflineWarningIconDelay: TimeInterval = 60 * 60

    /// True when a cloud sensor's offline alert is triggered: its last updated time shows in the alert colour.
    var isCloudOfflineAlertTriggered: Bool {
        guard metadata.isCloud, latestCloudMeasurementDate != nil else { return false }
        return getAlertConfig(for: .cloudConnection(unseenDuration: 0))?.isHighlighted == true
    }

    /// True when the offline alert is triggered and the last cloud update is at least an hour old:
    /// the gateway icon shows a warning.
    func shouldShowCloudOfflineWarningIcon(now: Date = Date()) -> Bool {
        guard isCloudOfflineAlertTriggered, let latestCloudMeasurementDate else { return false }
        return now.timeIntervalSince(latestCloudMeasurementDate) >= Self.cloudOfflineWarningIconDelay
    }
}
