import UIKit
import RuuviLocalization

/// Idle/cloud states share a single toolbar slot. Bluetooth progress remains in its existing overlay.
final class RuuviGraphSyncButton: UIView {
    let control = RuuviContextMenuButton(
        menu: nil,
        titleColor: .white,
        title: RuuviLocalization.TagCharts.Sync.title,
        icon: RuuviAsset.iconSyncBt.image,
        iconTintColor: .white,
        iconSize: .init(width: 22, height: 22),
        leadingPadding: 12,
        preccedingIcon: true
    )
    var button: UIButton { control.button }
    private var cloudProgress: Double?
    private var readableWidthConstraint: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        addSubview(control)
        control.fillSuperview()
        button.showsMenuAsPrimaryAction = false
        button.accessibilityIdentifier = "history-sync"
        // A longer localized title fits the available slot instead of moving the duration selector.
        control.buttonTitleLabel.numberOfLines = 1
        control.buttonTitleLabel.adjustsFontSizeToFitWidth = true
        control.buttonTitleLabel.minimumScaleFactor = 0.6
        control.buttonTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Reserve the same readable space while idle and downloading. A custom
        // date title must yield before the cloud percentage is truncated.
        let minimumWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        minimumWidth.priority = .defaultHigh
        minimumWidth.isActive = true
        readableWidthConstraint = minimumWidth
        localize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder _:) has not been implemented") }

    func setCloudProgress(_ fraction: Double?) {
        cloudProgress = fraction.flatMap { $0.isFinite ? max(0, min(1, $0)) : nil }
        localize()
    }

    func localize() {
        let maximumProgress = RuuviLocalization.TagCharts.Sync.downloading(
            1.0.formatted(.percent.precision(.fractionLength(0)))
        )
        let label = control.buttonTitleLabel
        let textWidth = max(
            (maximumProgress as NSString).size(withAttributes: [.font: label.font as Any]).width,
            (RuuviLocalization.TagCharts.Sync.title as NSString).size(withAttributes: [.font: label.font as Any]).width
        )
        // The control's leading padding, icon and spacing are 12 + 22 + 6 points.
        readableWidthConstraint?.constant = ceil(textWidth * label.minimumScaleFactor) + 40
        let title: String
        if let cloudProgress {
            let percentage = cloudProgress.formatted(.percent.precision(.fractionLength(0)))
            title = RuuviLocalization.TagCharts.Sync.downloading(percentage)
        } else {
            title = RuuviLocalization.TagCharts.Sync.title
        }
        control.updateTitle(with: title)
        button.accessibilityLabel = title
        button.isEnabled = cloudProgress == nil
    }
}
