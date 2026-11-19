import UIKit
import RuuviCloud
import XCTest
import RuuviLocalization

@MainActor
final class GraphSyncControlTests: XCTestCase {
    func testDownloadingNeverMovesThePlotOrDurationAndRestoresSync() {
        for width: CGFloat in [320, 390, 844] {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 600))
            let toolbar = UIView()
            let duration = UILabel()
            duration.text = "1,096 days"
            let sync = RuuviGraphSyncButton()
            let graph = UIView()
            root.addSubview(toolbar); root.addSubview(graph)
            toolbar.addSubview(sync); toolbar.addSubview(duration)
            toolbar.anchor(top: root.topAnchor, leading: root.leadingAnchor, bottom: nil, trailing: root.trailingAnchor,
                           size: CGSize(width: 0, height: 36))
            duration.anchor(top: toolbar.topAnchor, leading: nil, bottom: toolbar.bottomAnchor, trailing: toolbar.trailingAnchor,
                            size: CGSize(width: 130, height: 0))
            sync.anchor(top: toolbar.topAnchor, leading: toolbar.leadingAnchor, bottom: toolbar.bottomAnchor,
                        trailing: duration.leadingAnchor, padding: UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8))
            graph.anchor(top: toolbar.bottomAnchor, leading: root.leadingAnchor, bottom: root.bottomAnchor, trailing: root.trailingAnchor,
                         padding: UIEdgeInsets(top: 14, left: 0, bottom: 0, right: 0))
            root.layoutIfNeeded()
            let originalGraph = graph.frame
            let originalDuration = duration.frame
            let originalSync = sync.frame
            for fraction: Double? in [0, 0.01, 0.38, 0.99, 1, nil, 0.12, nil] {
                sync.setCloudProgress(fraction)
                root.layoutIfNeeded()
                XCTAssertEqual(graph.frame, originalGraph)
                XCTAssertEqual(duration.frame, originalDuration)
                XCTAssertEqual(sync.frame, originalSync)
                XCTAssertEqual(sync.button.isEnabled, fraction == nil)
                XCTAssertFalse(root.hasAmbiguousLayout)
                XCTAssertGreaterThan(sync.control.buttonTitleLabel.bounds.width, 0)
                let expected = fraction.map { RuuviLocalization.TagCharts.Sync.downloading($0.formatted(.percent.precision(.fractionLength(0)))) }
                    ?? RuuviLocalization.TagCharts.Sync.title
                XCTAssertEqual(sync.control.buttonTitleLabel.text, expected)
                XCTAssertEqual(sync.button.accessibilityLabel, expected)
            }
        }
    }

    func testProgressIsClampedAndInvalidValuesRestoreIdle() {
        let sync = RuuviGraphSyncButton()
        sync.setCloudProgress(2)
        XCTAssertEqual(sync.button.accessibilityLabel, RuuviLocalization.TagCharts.Sync.downloading(1.0.formatted(.percent.precision(.fractionLength(0)))))
        for value in [Double.nan, Double.infinity] {
            sync.setCloudProgress(value)
            XCTAssertTrue(sync.button.isEnabled)
            XCTAssertEqual(sync.button.accessibilityLabel, RuuviLocalization.TagCharts.Sync.title)
        }
    }
}

extension GraphSyncControlTests {
    func testStatisticsKeepValuesWithoutMovingGraphAndNeverCrossSensors() {
        for width: CGFloat in [320, 390, 844] {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 500))
            let label = RuuviHistoryStatisticsLabel()
            label.font = .systemFont(ofSize: 12)
            let graph = UIView()
            root.addSubview(label); root.addSubview(graph)
            label.anchor(top: root.topAnchor, leading: root.leadingAnchor, bottom: nil, trailing: root.trailingAnchor)
            graph.anchor(top: label.bottomAnchor, leading: root.leadingAnchor, bottom: root.bottomAnchor, trailing: root.trailingAnchor)
            let values = "Min: 1 Max: 9 Average: 4"
            label.render(values, empty: "—", phase: .ready, sensor: "one")
            root.layoutIfNeeded(); let frame = graph.frame
            for phase: CloudHistoryStatisticsPhase in [.updating, .partial, .failed, .ready] {
                label.render(phase == .ready ? values : nil, empty: "—", phase: phase, sensor: "one")
                root.layoutIfNeeded()
                XCTAssertEqual(graph.frame, frame)
                XCTAssertEqual(label.text, values)
                XCTAssertEqual(label.accessibilityLabel, values)
                XCTAssertEqual(label.alpha, phase == .ready ? 1 : 0.65, accuracy: 0.001)
            }
            label.render(nil, empty: "—", phase: .updating, sensor: "two")
            XCTAssertFalse(label.text?.contains(values) == true)
            label.render(nil, empty: "—", phase: .ready, sensor: "two")
            XCTAssertEqual(label.text, "—")
        }
    }
}


extension GraphSyncControlTests {
    func testLongCustomDateTitleCannotSqueezeOutTheDownloadPercentage() {
        for width: CGFloat in [320, 402, 844] {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 600))
            let sync = RuuviGraphSyncButton()
            let duration = UILabel()
            duration.font = .systemFont(ofSize: 18)
            duration.text = "27 November 2023 – 27 November 2026"
            duration.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            root.addSubview(sync); root.addSubview(duration)
            duration.anchor(top: root.topAnchor, leading: nil, bottom: nil, trailing: root.trailingAnchor,
                            padding: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 40),
                            size: CGSize(width: 0, height: 28))
            sync.anchor(top: root.topAnchor, leading: root.leadingAnchor, bottom: nil, trailing: duration.leadingAnchor,
                        padding: UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8), size: CGSize(width: 0, height: 28))
            root.layoutIfNeeded()
            let syncFrame = sync.frame, durationFrame = duration.frame
            for percent in 0...100 {
                sync.setCloudProgress(Double(percent) / 100)
                root.layoutIfNeeded()
                let label = sync.control.buttonTitleLabel
                XCTAssertGreaterThanOrEqual(label.bounds.width + 1, label.intrinsicContentSize.width * label.minimumScaleFactor)
                XCTAssertEqual(sync.frame, syncFrame)
                XCTAssertEqual(duration.frame, durationFrame)
                XCTAssertGreaterThan(duration.bounds.width, 0)
            }
            sync.setCloudProgress(nil)
            root.layoutIfNeeded()
            XCTAssertEqual(sync.frame, syncFrame)
        }
    }
}


extension GraphSyncControlTests {
    func testFirstHistoryStatisticsStayInvisibleWithoutCollapsingTheirRow() {
        for width: CGFloat in [320, 390, 844] {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 500))
            let label = RuuviHistoryStatisticsLabel()
            label.font = .systemFont(ofSize: 12)
            let graph = UIView()
            root.addSubview(label); root.addSubview(graph)
            label.anchor(top: root.topAnchor, leading: root.leadingAnchor, bottom: nil, trailing: root.trailingAnchor)
            graph.anchor(top: label.bottomAnchor, leading: root.leadingAnchor, bottom: root.bottomAnchor, trailing: root.trailingAnchor)
            let empty = "Min: — Max: — Average: —"
            label.render(nil, empty: empty, phase: .updating, sensor: "one")
            root.layoutIfNeeded()
            let frame = graph.frame
            XCTAssertGreaterThan(label.bounds.height, 0)
            for phase: CloudHistoryStatisticsPhase in [.updating, .partial, .failed] {
                label.render(nil, empty: empty, phase: phase, sensor: "one")
                root.layoutIfNeeded()
                XCTAssertEqual(label.alpha, 0)
                XCTAssertFalse(label.isHidden, "The label must continue reserving its row")
                XCTAssertFalse(label.isAccessibilityElement)
                XCTAssertNil(label.accessibilityLabel)
                XCTAssertEqual(graph.frame, frame)
            }
            let values = "Min: 1 Max: 9 Average: 4"
            for phase: CloudHistoryStatisticsPhase in [.partial, .ready, .updating] {
                label.render(phase == .updating ? nil : values, empty: empty, phase: phase, sensor: "one")
                root.layoutIfNeeded()
                XCTAssertEqual(label.text, values)
                XCTAssertEqual(label.alpha, phase == .ready ? 1 : 0.65, accuracy: 0.001)
                XCTAssertTrue(label.isAccessibilityElement)
                XCTAssertEqual(label.accessibilityLabel, values)
                XCTAssertEqual(graph.frame, frame)
            }
            label.render(nil, empty: empty, phase: .updating, sensor: "two")
            XCTAssertEqual(label.alpha, 0, "Another sensor must not inherit old values")
            label.resetHistory()
            XCTAssertEqual(label.alpha, 1, "Returning to legacy statistics restores visibility")
            XCTAssertTrue(label.isAccessibilityElement)
            XCTAssertNil(label.accessibilityLabel)
        }
    }
}
