import UIKit
import RuuviCloud

final class RuuviHistoryStatisticsLabel: UILabel {
    private var identity: String?
    private var previous: String?
    var isShowingHistory: Bool { identity != nil }

    func resetHistory() {
        identity = nil; previous = nil; alpha = 1
        isAccessibilityElement = true
        accessibilityLabel = nil
    }
    func render(_ values: String?, empty: String, phase: CloudHistoryStatisticsPhase, sensor: String) {
        if identity != sensor { previous = nil; identity = sensor }
        if phase == .ready { previous = values }
        else if let values { previous = values }
        text = previous ?? empty
        // Retain a one-line layout while the first readings are unavailable.
        // Existing values remain visible and dimmed during subsequent updates.
        let waitingForFirstValues = previous == nil && phase != .ready
        accessibilityLabel = waitingForFirstValues ? nil : text
        isAccessibilityElement = !waitingForFirstValues
        if waitingForFirstValues { alpha = 0 } else { alpha = phase == .ready ? 1 : 0.65 }
        numberOfLines = 1
        adjustsFontSizeToFitWidth = true
        minimumScaleFactor = 0.6
    }
}
