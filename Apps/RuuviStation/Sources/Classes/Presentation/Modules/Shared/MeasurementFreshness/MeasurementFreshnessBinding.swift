import Combine
import UIKit
import RuuviLocalization

/// A single binding keeps the source badge, timestamp text and freshness callback consistent.
@MainActor
final class MeasurementFreshnessBinding: TimestampUpdateable {
    var onFresh: ((RuuviTagCardSnapshot) -> Void)?
    private let button: SensorDataSourceButton
    private let timestamp: UILabel
    private let timestampColor: UIColor?
    private weak var snapshot: RuuviTagCardSnapshot?
    private var observation: AnyCancellable?
    private var alertObservation: AnyCancellable?
    private var lastStaleState: Bool?
    private var live = false

    init(button: SensorDataSourceButton, timestamp: UILabel) {
        self.button = button
        self.timestamp = timestamp
        timestampColor = timestamp.textColor
    }

    func bind(_ snapshot: RuuviTagCardSnapshot?, service: MeasurementFreshnessService?) {
        guard self.snapshot !== snapshot || live != (service != nil) else { return }
        observation = nil
        alertObservation = nil
        self.snapshot = snapshot
        live = service != nil
        lastStaleState = nil
        if let snapshot, let service {
            service.track(snapshot)
            observation = snapshot.$isOutdated.sink { [weak self] isOutdated in
                self?.setStale(isOutdated)
            }
            // @Published emits before assignment. Read the resulting snapshot on the next main turn.
            alertObservation = Publishers.Merge3(
                snapshot.$alertData.removeDuplicates().dropFirst().map { _ in () },
                snapshot.$metadata.map(\.isCloud).removeDuplicates().dropFirst().map { _ in () },
                snapshot.$latestCloudMeasurementDate.removeDuplicates().dropFirst().map { _ in () }
            ).receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                self.updateIndicators(isStale: self.lastStaleState ?? false)
            }
            TimestampUpdateService.shared.addSubscriber(self)
        } else {
            TimestampUpdateService.shared.removeSubscriber(self)
            setStale(false)
        }
        updateTimestampLabel()
    }

    func updateTimestampLabel() {
        updateIndicators(isStale: live && (lastStaleState ?? false))
        timestamp.text = snapshot?.lastUpdated?.ruuviAgo() ?? RuuviLocalization.Cards.UpdatedLabel.NoData.message
    }

    private func setStale(_ stale: Bool) {
        updateIndicators(isStale: stale)
        guard lastStaleState != stale else { return }
        lastStaleState = stale
        if live, !stale, let snapshot { onFresh?(snapshot) }
    }

    /// A triggered cloud offline alert colours the timestamp; after an hour the gateway shows a warning.
    private func updateIndicators(isStale: Bool) {
        let alertTriggered = live && snapshot?.isCloudOfflineAlertTriggered == true
        button.update(
            source: snapshot?.displayData.source,
            isStale: isStale,
            showsCloudOfflineWarning: alertTriggered && snapshot?.shouldShowCloudOfflineWarningIcon() == true
        )
        timestamp.textColor = alertTriggered ? RuuviColor.orangeColor.color : timestampColor
    }
}
