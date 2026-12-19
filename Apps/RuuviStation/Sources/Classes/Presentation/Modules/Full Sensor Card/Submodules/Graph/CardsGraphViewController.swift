import BTKit
import DGCharts
// swiftlint:disable file_length
import Foundation
import GestureInstructions
import RuuviLocal
import RuuviLocalization
import RuuviOntology
import Humidity
import RuuviService
import RuuviStorage
import RuuviCloud
import UIKit

// swiftlint:disable type_body_length
class CardsGraphViewController: UIViewController {
    weak var output: CardsGraphViewOutput?

    init(output: CardsGraphViewOutput, settings: RuuviLocalSettings) {
        self.output = output
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var chartModules: [MeasurementDisplayVariant] = [] {
        didSet {
            moreButton.updateMenu(
                with:
                    moreButtonOptions(
                        showChartStat: showChartStat
                    )
            )
        }
    }

    private var snapshot: RuuviTagCardSnapshot?
    private weak var activeGraphChart: CardsGraphView?
    private var cloudHistoryLimitHours: Int?
    private var exportProgressView: UIView?
    private var customHistoryDates: ClosedRange<Date>?
    private var usesPresetHistoryDurations = true
    private struct HistoryMenuState: Equatable {
        let limitHours: Int
        let durationHours: Int
        let showAll: Bool
        let usesCloudSummaries: Bool
        let usesPresets: Bool
        let customDates: ClosedRange<Date>?
    }
    private var displayedHistoryMenuState: HistoryMenuState?
    private var usesCloudSummaries: Bool { cloudHistoryLimitHours != nil }
    private var historyLimitHours: Int { cloudHistoryLimitHours ?? SensorHistoryRetention.localDays * 24 }
    private var historyStatistics: [MeasurementDisplayVariant: (String, (ClosedRange<Double>) -> CloudHistoryStatisticsDisplay)] = [:]
    private var summaryStatistics: [MeasurementDisplayVariant: (ClosedRange<Double>) -> (min: Double?, max: Double?, average: Double?)] = [:]

    var showAlertRangeInGraph: Bool = true

    var historyLengthInHours: Int = 1 {
        didSet {
            updateHistorySelectionTitle()
            updateHistorySelectionMenu()
        }
    }

    var showChartStat: Bool = true {
        didSet {
            moreButton.updateMenu(
                with:
                    moreButtonOptions(
                        showChartStat: showChartStat
                    )
            )
        }
    }

    var chartsPerScreen: Int = 3 {
        didSet {
            updateChartsCollectionConstaints(from: self.chartModules)
            moreButton.updateMenu(
                with:
                    moreButtonOptions(
                        showChartStat: showChartStat
                    )
            )
        }
    }

    var showChartAll: Bool = true {
        didSet {
            updateHistorySelectionMenu()
            updateHistorySelectionTitle()
        }
    }

    var measurementService: RuuviServiceMeasurement!

    // MARK: - UI COMPONENTS DECLARATION

    // Body
    lazy var noDataLabel: UILabel = {
        let label = UILabel()
        label.text = RuuviLocalization.emptyChartMessage
        label.accessibilityIdentifier = "history-empty"
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = UIFont.mulish(.bold, size: 14)
        return label
    }()

    // Chart toolbar
    private lazy var historySelectionButton: RuuviContextMenuButton =
        .init(
            menu: historyLengthOptions(),
            titleColor: .white,
            title: RuuviLocalization.day1,
            icon: RuuviAsset.arrowDropDown.image,
            iconTintColor: RuuviColor.logoTintColor.color,
            iconSize: .init(width: 14, height: 14),
            leadingPadding: 6,
            trailingPadding: 6,
            preccedingIcon: false
        )

    private lazy var moreButton: RuuviCustomButton =
        .init(
            menu: moreButtonOptions(),
            icon: RuuviAsset.more3dot.image,
            tintColor: .white,
            iconSize: .init(width: 24, height: 18),
            leadingPadding: 0,
            trailingPadding: 12
        )

    // Charts
    lazy var scrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.backgroundColor = .clear
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.alwaysBounceHorizontal = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.isScrollEnabled = false
        sv.indicatorStyle = .white
        sv.delegate = self
        return sv
    }()

    private var chartViews: [CardsGraphView] = []
    private var pendingScrollVariant: MeasurementDisplayVariant?
    private var needsDeferredLayoutUpdate = false
    private var isMarkerInteractionActive = false
    private var isSyncingHighlights = false

    private var isLandscapeLayout: Bool {
        if let interfaceOrientation = view.window?.windowScene?.interfaceOrientation {
            return interfaceOrientation.isLandscape
        }
        if view.bounds.width > 0, view.bounds.height > 0 {
            return view.bounds.width > view.bounds.height
        }
        return UIScreen.main.bounds.width > UIScreen.main.bounds.height
    }

    private lazy var graphScrollEdgeFadeConfiguration: ScrollViewEdgeFader.Configuration = {
        var configuration = ScrollViewEdgeFader.Configuration()
        configuration.fadeTransitionHeight = 30
        configuration.landscapeFadeTransitionHeight = 10
        return configuration
    }()

    private lazy var chartsStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        stack.distribution = .fill
        return stack
    }()

    private var chartViewCache: [MeasurementDisplayVariant: CardsGraphView] = [:]
    private var chartHeightConstraints: [MeasurementDisplayVariant: NSLayoutConstraint] = [:]

    // Sync view
    lazy var syncProgressView = UIView(color: .clear)
    lazy var syncStatusLabel: UILabel = {
        let label = UILabel()
        label.textColor = .white
        label.textAlignment = .left
        label.font = UIFont.ruuviBody()
        return label
    }()

    private lazy var syncButton: RuuviGraphSyncButton = {
        let button = RuuviGraphSyncButton()
        button.button.addTarget(
            self,
            action: #selector(syncButtonDidTap),
            for: .touchUpInside
        )
        return button
    }()

    lazy var syncCancelButton: UIButton = {
        let button = UIButton()
        let closeImage = UIImage(systemName: "xmark")
        button.tintColor = .white
        button.setImage(closeImage, for: .normal)
        button.addTarget(self, action: #selector(cancelButtonDidTap), for: .touchUpInside)
        return button
    }()

    // UI END

    private let historyHoursOptions: [Int] = [1, 2, 3, 6, 12]
    private let highlightAnimationDelay: TimeInterval = 0.3

    private var settings: RuuviLocalSettings
    private var shouldHighlightOnScroll = false
    private var hasChartData: Bool?
    private var shouldHideChartsForLoading = false

    // MARK: - LIFECYCLE

    override func viewDidLoad() {
        super.viewDidLoad()
        setUpUI()
        localize()
        applyHasChartDataState()
        output?.viewDidLoad()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        output?.viewWillAppear()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateScrollInsetsForFade()
        if needsDeferredLayoutUpdate,
           scrollView.frame.height > 0 {
            needsDeferredLayoutUpdate = false
            updateChartsCollectionConstaints(from: chartModules)
        } else if let variant = pendingScrollVariant,
                  !chartModules.isEmpty,
                  scrollView.frame.height > 0 {
            scroll(to: variant)
        }
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        coordinator.animate(alongsideTransition: { _ in
        }, completion: { [weak self] _ in
            guard let sSelf = self else { return }
            sSelf.updateScrollviewBehaviour()
            sSelf.updateChartsCollectionConstaints(
                from: sSelf.chartModules,
                withAnimation: true
            )
            sSelf.moreButton.updateMenu(
                with: sSelf.moreButtonOptions(
                    showChartStat: sSelf.showChartStat
                )
            )
            sSelf.updateScrollInsetsForFade()
            self?.output?.viewDidTransition()
        })
        super.viewWillTransition(to: size, with: coordinator)
        gestureInstructor.dismissThenResume()
    }

    fileprivate func setUpUI() {
        setUpContentView()
        configureViews()
    }

    // swiftlint:disable:next function_body_length
    fileprivate func setUpContentView() {
        let chartToolbarView = UIView(color: .clear)
        chartToolbarView.directionalLayoutMargins = .init(top: 0, leading: 20, bottom: 0, trailing: 20)
        view.addSubview(chartToolbarView)
        chartToolbarView.anchor(
            top: view.safeTopAnchor,
            leading: view.safeLeftAnchor,
            bottom: nil,
            trailing: view.safeRightAnchor,
            size: .init(width: 0, height: 36)
        )

        chartToolbarView.addSubview(moreButton)
        moreButton.anchor(
            top: nil,
            leading: nil,
            bottom: nil,
            trailing: chartToolbarView.trailingAnchor
        )
        moreButton.centerYInSuperview()

        historySelectionButton.button.accessibilityIdentifier = "history-duration"
        historySelectionButton.buttonTitleLabel.adjustsFontSizeToFitWidth = true
        historySelectionButton.buttonTitleLabel.minimumScaleFactor = 0.6
        historySelectionButton.buttonTitleLabel.lineBreakMode = .byTruncatingMiddle
        historySelectionButton.buttonTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        moreButton.button.accessibilityIdentifier = "history-actions"
        moreButton.button.accessibilityLabel = RuuviLocalization.more
        chartToolbarView.addSubview(historySelectionButton)
        historySelectionButton.anchor(
            top: nil,
            leading: nil,
            bottom: nil,
            trailing: moreButton.leadingAnchor,
            padding: .init(
                top: 0,
                left: 0,
                bottom: 0,
                right: 4
            ),
            size: .init(
                width: 0,
                height: 28
            )
        )
        historySelectionButton.centerYInSuperview()

        chartToolbarView.addSubview(syncProgressView)
        syncProgressView.anchor(
            top: chartToolbarView.topAnchor,
            leading: chartToolbarView.leadingAnchor,
            bottom: chartToolbarView.bottomAnchor,
            trailing: historySelectionButton.leadingAnchor,
            padding: .init(
                top: 0,
                left: 0,
                bottom: 0,
                right: 8
            )
        )

        syncProgressView.addSubview(syncCancelButton)
        syncCancelButton.anchor(
            top: nil,
            leading: syncProgressView.leadingAnchor,
            bottom: nil,
            trailing: nil,
            padding: .init(top: 0, left: 12, bottom: 0, right: 0),
            size: .init(width: 32, height: 32)
        )
        syncCancelButton.centerYInSuperview()
        syncProgressView.alpha = 0

        syncProgressView.addSubview(syncStatusLabel)
        syncStatusLabel.anchor(
            top: nil,
            leading: syncCancelButton.trailingAnchor,
            bottom: nil,
            trailing: syncProgressView.trailingAnchor,
            padding: .init(top: 0, left: 6, bottom: 0, right: 0)
        )
        syncStatusLabel.centerYInSuperview()

        chartToolbarView.addSubview(syncButton)
        syncButton.anchor(
            top: nil,
            leading: chartToolbarView.leadingAnchor,
            bottom: nil,
            trailing: historySelectionButton.leadingAnchor,
            padding: .init(top: 0, left: 8, bottom: 0, right: 8),
            size: .init(
                width: 0,
                height: 28
            )
        )
        syncButton.centerYInSuperview()
        syncButton.alpha = 1

        view.addSubview(scrollView)
        scrollView.anchor(
            top: chartToolbarView.bottomAnchor,
            leading: view.safeLeftAnchor,
            bottom: view.safeBottomAnchor,
            trailing: view.safeRightAnchor,
            padding: .init(top: 14, left: 0, bottom: 0, right: 0)
        )

        scrollView.addSubview(chartsStackView)
        chartsStackView.anchor(
            top: scrollView.topAnchor,
            leading: scrollView.leadingAnchor,
            bottom: scrollView.bottomAnchor,
            trailing: scrollView.trailingAnchor
        )
        chartsStackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor).isActive = true

        view.addSubview(noDataLabel)
        noDataLabel.anchor(
            top: nil,
            leading: view.safeLeftAnchor,
            bottom: nil,
            trailing: view.safeRightAnchor
        )
        noDataLabel.centerYInSuperview()
        noDataLabel.alpha = hasChartData == false ? 1 : 0
    }

    private func configureViews() {
        scrollView.enableEdgeFading(configuration: graphScrollEdgeFadeConfiguration)
        updateScrollInsetsForFade()
    }

    @objc fileprivate func syncButtonDidTap() {
        output?.viewDidTriggerSync(for: snapshot)
    }

    @objc fileprivate func cancelButtonDidTap() {
        output?.viewDidTriggerStopSync(for: snapshot)
    }

    private var historyDurationOptions: [(hours: Int, title: String)] {
        var options = historyHoursOptions.map { hours in
            (hours: hours, title: "\(hours) \(hours == 1 ? RuuviLocalization.hour : RuuviLocalization.hours)".lowercased())
        }
        if usesPresetHistoryDurations {
            let days: [(Int, String)] = [
                (1, 1.days), (2, 2.days), (3, 3.days),
                (7, "1 \(RuuviLocalization.week.lowercased())"),
                (10, 10.days),
                (14, "2 \(RuuviLocalization.weeks.lowercased())"),
                (30, "1 \(RuuviLocalization.month.lowercased())"),
                (90, "3 \(RuuviLocalization.months.lowercased())"),
                (180, "6 \(RuuviLocalization.months.lowercased())"),
                (365, "1 \(RuuviLocalization.year.lowercased())"),
                (730, "2 \(RuuviLocalization.years.lowercased())"),
                (1096, "3 \(RuuviLocalization.years.lowercased())"),
            ]
            options += days.map { (hours: $0.0 * 24, title: $0.1) }
        } else if historyLimitHours >= 24 {
            options += (1...(historyLimitHours / 24)).map { (hours: $0 * 24, title: $0.days) }
        }
        return options.filter { $0.hours <= historyLimitHours }
    }

    private func historyDurationTitle(hours: Int) -> String {
        if let option = historyDurationOptions.first(where: { $0.hours == hours }) { return option.title }
        // Preserve a previously selected intermediate duration when switching presets on.
        if hours >= 24 { return (hours / 24).days }
        return "\(hours) \(hours == 1 ? RuuviLocalization.hour : RuuviLocalization.hours)".lowercased()
    }

    private func updateHistorySelectionTitle() {
        if let dates = customHistoryDates {
            let formatter = DateIntervalFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .none
            historySelectionButton.updateTitle(with: formatter.string(from: dates.lowerBound, to: dates.upperBound))
            formatter.dateStyle = .medium
            historySelectionButton.button.accessibilityLabel = formatter.string(from: dates.lowerBound, to: dates.upperBound)
        } else {
            historySelectionButton.updateTitle(
                with: showChartAll ? RuuviLocalization.all : historyDurationTitle(hours: historyLengthInHours)
            )
            historySelectionButton.button.accessibilityLabel = historySelectionButton.buttonTitleLabel.text
        }
    }

    private func updateHistorySelectionMenu() {
        let state = HistoryMenuState(
            limitHours: historyLimitHours,
            durationHours: historyLengthInHours,
            showAll: showChartAll,
            usesCloudSummaries: usesCloudSummaries,
            usesPresets: usesPresetHistoryDurations,
            customDates: customHistoryDates
        )
        // Sensor snapshots arrive while the menu is open. Replacing an unchanged
        // UIMenu resets UIKit's scroll position, making longer durations hard to select.
        guard displayedHistoryMenuState != state else { return }
        displayedHistoryMenuState = state
        historySelectionButton.updateMenu(with: historyLengthOptions())
    }

    fileprivate func historyLengthOptions() -> UIMenu {
        var actions: [UIAction] = []

        // Add 'All' at the top
        let all_action = UIAction(title: RuuviLocalization.all) { [weak self] _ in
            self?.handleHistorySelectionAll()
        }
        all_action.state = showChartAll && customHistoryDates == nil ? .on : .off
        actions.append(all_action)

        for option in historyDurationOptions {
            let action = UIAction(title: option.title) { [weak self] _ in
                self?.handleHistoryLengthSelection(hours: option.hours)
            }
            action.state = option.hours == historyLengthInHours && !showChartAll && customHistoryDates == nil
                ? .on : .off
            actions.append(action)
        }

        // Add more at the bottom
        let more_action = UIAction(title: RuuviLocalization.more) { [weak self] _ in
            self?.handleHistoryLengthSelection(hours: nil)
        }
        if !usesCloudSummaries { actions.append(more_action) }
        if usesCloudSummaries {
            let custom = UIAction(title: NSLocalizedString("history.custom", tableName: "History", value: "Custom dates…", comment: "History dates")) { [weak self] _ in
                guard let self else { return }
                let now = Date()
                let allowed = now.addingTimeInterval(-Double(self.historyLimitHours) * 3600)...now
                let selected = self.customHistoryDates ?? now.addingTimeInterval(-Double(self.historyLengthInHours) * 3600)...now
                let picker = RuuviHistoryDatePicker(allowed: allowed, selected: selected) { [weak self] from, through in
                    guard let self else { return }
                    self.customHistoryDates = from...max(from, through)
                    self.output?.viewDidSelectCustomHistory(from: from, through: through)
                    self.updateHistorySelectionTitle()
                    self.updateHistorySelectionMenu()
                }
                self.present(UINavigationController(rootViewController: picker), animated: true)
            }
            custom.state = customHistoryDates == nil ? .off : .on
            actions.append(custom)
        }

        return UIMenu(
            title: "",
            children: actions
        )
    }

    fileprivate func handleHistoryLengthSelection(hours: Int?) {
        customHistoryDates = nil
        if let hours {
            historySelectionButton.updateTitle(with: historyDurationTitle(hours: hours))
            historySelectionButton.button.accessibilityLabel = historySelectionButton.buttonTitleLabel.text
            output?.viewDidSelectChartHistoryLength(hours: hours)
            updateHistorySelectionMenu()
        } else {
            output?.viewDidSelectLongerHistory()
        }
    }

    fileprivate func handleHistorySelectionAll() {
        customHistoryDates = nil
        resetXAxisTimeline()
        output?.viewDidSelectAllChartHistory()
    }

    // swiftlint:disable:next function_body_length
    fileprivate func moreButtonOptions(
        showChartStat: Bool = true
    ) -> UIMenu {
        let exportHistoryCSVAction = UIAction(title: RuuviLocalization.exportHistory) {
            [weak self] _ in
            self?.output?.viewDidTapOnExportCSV()
        }

        let exportHistoryXLSXAction = UIAction(title: RuuviLocalization.exportHistoryXlsx) {
            [weak self] _ in
            self?.output?.viewDidTapOnExportXLSX()
        }

        let clearViewHistory = UIAction(title: RuuviLocalization.clearView) {
            [weak self] _ in
            guard let sSelf = self else { return }
            sSelf.output?.viewDidTriggerClear(for: sSelf.snapshot)
        }

        let minMaxAvgAction = UIAction(
            title: !showChartStat ? RuuviLocalization.chartStatShow : RuuviLocalization.chartStatHide
        ) {
            [weak self] _ in
            guard let sSelf = self else { return }
            sSelf.output?.viewDidSelectTriggerChartStat(show: !showChartStat)
            sSelf.chartViews.forEach { chartView in
                chartView.setChartStatVisible(show: !showChartStat)
            }
        }

        let increaseChartSizeAction = UIAction(
            title: RuuviLocalization.increaseGraphSize
        ) {
            [weak self] _ in
            guard let sSelf = self else { return }
            sSelf.output?.viewDidSelectChartsPerScreen(
                max(sSelf.chartsPerScreen - 1, 1)
            )
            sSelf.updateChartsCollectionConstaints(
                from: sSelf.chartModules,
                withAnimation: true
            )
        }

        let decreaseChartSizeAction = UIAction(
            title: RuuviLocalization.decreaseGraphSize
        ) {
            [weak self] _ in
            guard let sSelf = self else { return }
            sSelf.output?.viewDidSelectChartsPerScreen(
                min(sSelf.chartsPerScreen + 1, 3)
            )
            sSelf.updateChartsCollectionConstaints(
                from: sSelf.chartModules,
                withAnimation: true
            )
        }

        var actions: [UIAction] = [
            exportHistoryCSVAction,
            exportHistoryXLSXAction,
            clearViewHistory,
            minMaxAvgAction,
        ]

        if chartModules.count > 2, !isLandscapeLayout {
            if chartsPerScreen > 1 {
                actions.append(increaseChartSizeAction)
            }
            if chartsPerScreen < 3 {
                actions.append(decreaseChartSizeAction)
            }
        }

        return UIMenu(
            title: "",
            children: actions
        )
    }
}

extension CardsGraphViewController: CardsGraphViewDelegate {
    func chartDidTranslate(_ chartView: CardsGraphView) {
        let chart = chartView.underlyingView
        let lower = chart.lowestVisibleX
        let upper = chart.highestVisibleX
        if lower.isFinite, upper.isFinite, lower < upper {
            output?.viewDidChangeGraphViewport(lower...upper)
        }
        guard chartViews.count > 1
        else {
            calculateMinMaxForChart(for: chartView)
            if showAlertRangeInGraph {
                calculateAlertFillIfNeeded(for: chartView)
            }
            return
        }
        let sourceMatrix = chartView.underlyingView.viewPortHandler.touchMatrix
        chartViews.filter { $0 != chartView }.forEach { otherChart in
            var targetMatrix = otherChart.underlyingView.viewPortHandler.touchMatrix
            targetMatrix.a = sourceMatrix.a
            let sourceWidth = chartView.underlyingView.viewPortHandler.contentWidth
            let targetWidth = otherChart.underlyingView.viewPortHandler.contentWidth
            targetMatrix.tx = sourceWidth > 0 ? sourceMatrix.tx * targetWidth / sourceWidth : sourceMatrix.tx
            otherChart.underlyingView.viewPortHandler.refresh(
                newMatrix: targetMatrix,
                chart: otherChart.underlyingView,
                invalidate: true
            )
        }

        for view in chartViews {
            calculateMinMaxForChart(for: view)
            if showAlertRangeInGraph {
                calculateAlertFillIfNeeded(for: view)
            }
        }
    }

    func chartDidSingleTap(
        _: CardsGraphView,
        location _: CGPoint
    ) {
        output?.viewDidAskGraphLongPressTutorialDialog()
    }

    func chartMarkerInteractionDidBegin(_: CardsGraphView) {
        isMarkerInteractionActive = true
        updateScrollviewBehaviour()
    }

    func chartMarkerInteractionDidEnd(_: CardsGraphView) {
        isMarkerInteractionActive = false
        updateScrollviewBehaviour()
    }

    func chartValueDidSelect(
        _ chartView: CardsGraphView,
        entry: ChartDataEntry,
        highlight: Highlight
    ) {
        guard chartViews.count > 1
        else {
            return
        }

        guard !isSyncingHighlights else { return }
        isSyncingHighlights = true
        defer { isSyncingHighlights = false }

        chartViews.filter { $0 != chartView }.forEach { otherChart in
            otherChart.underlyingView.highlightEntry(
                atX: highlight.x,
                closestToY: entry.y,
                dataSetIndex: highlight.dataSetIndex
            )
        }
    }

    func chartValueDidDeselect(_: CardsGraphView) {
        guard chartViews.count > 1
        else {
            return
        }

        guard !isSyncingHighlights else { return }
        isSyncingHighlights = true
        defer { isSyncingHighlights = false }

        chartViews.forEach { chart in
            chart.underlyingView.clearMarker()
        }
    }
}

// MARK: - TagChartsViewInput

extension CardsGraphViewController: CardsGraphViewInput {
    func setActiveSnapshot(_ snapshot: RuuviTagCardSnapshot?) {
        if self.snapshot?.id != snapshot?.id { customHistoryDates = nil }
        self.snapshot = snapshot
        updateHistorySelectionTitle()
        updateHistorySelectionMenu()
        moreButton.updateMenu(with: moreButtonOptions(showChartStat: showChartStat))
        pendingScrollVariant = nil
        shouldHighlightOnScroll = false
    }

    var viewIsVisible: Bool {
        isViewLoaded && view.window != nil
    }

    var graphIsVisibleForUser: Bool {
        viewIsVisible && !view.isHidden && view.alpha > 0.01
    }

    func clearChartHistory() {
        clearChartData()
    }

    func createChartViews(from variants: [MeasurementDisplayVariant]) {
        chartModules = variants
        updateChartsCollectionConstaints(from: variants)
    }

    func resetScrollPosition() {
        scrollView.setContentOffset(.zero, animated: false)
    }

    func scroll(to variant: MeasurementDisplayVariant) {
        shouldHighlightOnScroll = true
        guard !chartModules.isEmpty else {
            pendingScrollVariant = variant
            return
        }

        guard let targetView = visibleChartView(for: variant),
              !targetView.isHidden else {
            pendingScrollVariant = variant
            return
        }

        pendingScrollVariant = nil

        ensureLayoutComplete()

        let targetFrame = targetView.convert(targetView.bounds, to: scrollView)
        let visibleRect = scrollView.visibleRect

        if visibleRect.contains(targetFrame) {
            if shouldHighlightOnScroll {
                highlightTarget(targetView)
                shouldHighlightOnScroll = false
            }
        } else {
            scrollToTarget(targetFrame, targetView: targetView)
        }
    }

    func setExportInProgress(_ exporting: Bool) {
        moreButton.button.isEnabled = !exporting
        guard exporting else {
            exportProgressView?.removeFromSuperview()
            exportProgressView = nil
            return
        }
        guard exportProgressView == nil else { return }
        loadViewIfNeeded()
        let status = UIView()
        status.translatesAutoresizingMaskIntoConstraints = false
        status.backgroundColor = RuuviColor.snackbarBackground.color
        status.layer.cornerRadius = 6
        status.accessibilityIdentifier = "history-export-progress"
        status.isAccessibilityElement = true
        status.accessibilityLabel = RuuviLocalization.historyPreparingExport
        status.accessibilityTraits = .updatesFrequently
        status.isUserInteractionEnabled = false
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = RuuviColor.ruuviGreen.color
        spinner.accessibilityIdentifier = "history-export-spinner"
        spinner.startAnimating()
        let label = UILabel()
        label.text = RuuviLocalization.historyPreparingExport
        label.textColor = RuuviColor.ruuviGreen.color
        label.font = RuuviFonts.mulish(.bold, size: 14, for: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [spinner, label])
        content.translatesAutoresizingMaskIntoConstraints = false
        content.alignment = .center
        content.spacing = 12
        status.addSubview(content)
        // Own the overlay here, not on a temporary context-menu controller.
        // It floats above the plot without changing the graph's layout.
        view.addSubview(status)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            status.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            content.leadingAnchor.constraint(equalTo: status.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: status.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: status.bottomAnchor, constant: -14),
            spinner.widthAnchor.constraint(equalToConstant: 24),
        ])
        exportProgressView = status
        UIAccessibility.post(notification: .announcement, argument: label.text)
    }

    func setCloudHistoryProgress(_ fraction: Double?) {
        syncButton.setCloudProgress(fraction)
    }

    func setHistoryDurationPresets(enabled: Bool) {
        usesPresetHistoryDurations = enabled
        updateHistorySelectionTitle()
        updateHistorySelectionMenu()
    }

    func setCloudHistoryLimit(hours: Int?) {
        cloudHistoryLimitHours = hours
        if !usesCloudSummaries { customHistoryDates = nil }
        // Card navigation reuses this view without calling viewWillAppear. Apply
        // this sensor's limit while retaining the user's cloud duration preference.
        historyLengthInHours = min(historyLimitHours, max(1, settings.chartDurationHours))
        showChartAll = settings.chartShowAll
        moreButton.updateMenu(with: moreButtonOptions(showChartStat: showChartStat))
    }

    func setChartViewData(from chartViewData: [RuuviGraphViewDataModel], settings: RuuviLocalSettings) {
        setChartViewData(from: chartViewData, settings: settings, preservingViewport: false)
    }

    func setChartViewData(
        from chartViewData: [RuuviGraphViewDataModel],
        settings: RuuviLocalSettings,
        preservingViewport: Bool
    ) {
        self.settings = settings
        if chartViewData.isEmpty {
            clearChartData()
            hideChartViews()
            return
        }

        // Replacing summary data must not reset an in-progress zoom/pan or its Y scale.
        let matrices = preservingViewport
            ? chartViewCache.mapValues { $0.underlyingView.viewPortHandler.touchMatrix } : [:]
        if !preservingViewport { clearChartData() }
        showChartViews()
        let summaryRange = chartViewData.compactMap(\.timelineRange).first
        let timelineRange = summaryRange ?? resolveGlobalTimelineRange(from: chartViewData)
        historyStatistics = chartViewData.reduce(into: [:]) { result, model in
            if let sensor = model.historySensor, let statistics = model.historyStatistics {
                result[model.variant] = (sensor, statistics)
            }
        }
        summaryStatistics = chartViewData.reduce(into: [:]) { result, model in
            result[model.variant] = model.summaryStatistics
        }

        for data in chartViewData {
            let view = chartView(for: data.variant)
            populateChartView(
                from: data,
                displayType: data.variant.type,
                unit: data.variant.type.unit(for: data.variant, settings: settings),
                settings: settings,
                view: view,
                preservingViewport: preservingViewport
            )
        }

        let updatedViews = chartViewData.map { chartView(for: $0.variant) }
        updatedViews.forEach {
            $0.setSettings(settings: settings)
            $0.setXAxisRenderer(
                showAll: summaryRange != nil || settings.chartShowAll,
                timelineRange: timelineRange
            )
            if let summaryRange {
                // A two-year overview must still zoom to a minute, where the server
                // can return its one-second grid. The legacy fixed scale stopped at hours.
                let maximumScale = max(1, (summaryRange.upperBound - summaryRange.lowerBound) / 60)
                $0.underlyingView.viewPortHandler.setMaximumScaleX(maximumScale)
            } else {
                $0.underlyingView.viewPortHandler.setMaximumScaleX(5000)
            }
        }

        updatedViews.forEach { $0.underlyingView.needsGraphRenderTiming = true }
        for (variant, matrix) in matrices {
            guard let chart = chartViewCache[variant]?.underlyingView else { continue }
            chart.viewPortHandler.refresh(newMatrix: matrix, chart: chart, invalidate: true)
        }
        DispatchQueue.main.async { [weak self] in
            self?.view.layoutIfNeeded()
            if let variant = self?.pendingScrollVariant {
                self?.pendingScrollVariant = nil
                self?.scroll(to: variant)
            }
        }
    }

    func updateChartViewData(
        _ entries: [MeasurementDisplayVariant: [ChartDataEntry]],
        isFirstEntry: Bool,
        firstEntry: RuuviMeasurement?,
        settings: RuuviLocalSettings
    ) {
        self.settings = settings
        showChartViews()

        entries.forEach { variant, dataEntries in
            let view = chartView(for: variant)
            view.setSettings(settings: settings)
            view.updateDataSet(
                with: dataEntries,
                isFirstEntry: isFirstEntry,
                firstEntry: firstEntry,
                showAlertRangeInGraph: settings.showAlertsRangeInGraph
            )
        }

        if settings.chartShowAll {
            let timelineRange = resolveGlobalTimelineRange(from: chartViews)
            chartViews.forEach {
                $0.setSettings(settings: settings)
                $0.setXAxisRenderer(
                    showAll: true,
                    timelineRange: timelineRange
                )
            }
        }
    }

    func updateLatestMeasurement(
        _ entries: [MeasurementDisplayVariant: ChartDataEntry?],
        alertStates: [MeasurementDisplayVariant: Bool],
        settings: RuuviLocalSettings
    ) {
        self.settings = settings
        entries.forEach { variant, entry in
            let view = chartView(for: variant)
            view.updateLatest(
                with: entry,
                isHighlighted: alertStates[variant] ?? false,
                type: variant.type,
                measurementService: measurementService
            )
        }
    }

    func updateLatestAlertStates(_ alertStates: [MeasurementDisplayVariant: Bool]) {
        alertStates.forEach { variant, isHighlighted in
            chartView(for: variant)
                .updateLatestAlertState(isHighlighted: isHighlighted)
        }
    }

    func setHasChartData(_ hasData: Bool) {
        hasChartData = hasData
        shouldHideChartsForLoading = false
        guard isViewLoaded else { return }
        applyHasChartDataState()
    }

    func setChartLoading(hideCharts: Bool) {
        hasChartData = nil
        hideNoDataLabel()
        if hideCharts {
            shouldHideChartsForLoading = true
            hideChartViews()
        } else {
            shouldHideChartsForLoading = false
        }
    }

    func localize() {
        syncButton.localize()
    }

    func showBluetoothDisabled(userDeclined: Bool) {
        let title = RuuviLocalization.TagCharts.BluetoothDisabledAlert.title
        let message = RuuviLocalization.TagCharts.BluetoothDisabledAlert.message
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(
            title: RuuviLocalization.PermissionPresenter.settings,
            style: .default,
            handler: { _ in
                guard let url = URL(string: userDeclined ?
                                    UIApplication.openSettingsURLString : "App-prefs:Bluetooth"),
                      UIApplication.shared.canOpenURL(url)
                else {
                    return
                }
                UIApplication.shared.open(url)
            }
        ))
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        present(alertVC, animated: true)
    }

    func showClearConfirmationDialog(for snapshot: RuuviTagCardSnapshot) {
        let title = RuuviLocalization.clearLocalHistory
        let message = RuuviLocalization.clearLocalHistoryDescription
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.cancel, style: .cancel, handler: nil))
        let actionTitle = RuuviLocalization.TagCharts.Clear.title
        alertVC.addAction(UIAlertAction(title: actionTitle, style: .destructive, handler: { [weak self] _ in
            self?.output?.viewDidConfirmToClear(for: snapshot)

        }))
        present(alertVC, animated: true)
    }

    func setSync(status: GraphGattSyncStatus?, for snapshot: RuuviTagCardSnapshot) {
        guard self.snapshot?.id == snapshot.id else { return }
        if let status {
            showSyncStatusLabel(show: true)
            switch status {
            case .queued:
                syncStatusLabel.text = RuuviLocalization.TagCharts.Status.queued
            case .progress(let progress):
                switch progress {
                case .connecting:
                    syncStatusLabel.text = RuuviLocalization.TagCharts.Status.connecting
                case .serving:
                    syncStatusLabel.text = RuuviLocalization.TagCharts.Status.serving
                case let .reading(points):
                    let format = RuuviLocalization.readingHistoryX
                    syncStatusLabel.text = format(Float(points))
                case .disconnecting:
                    syncStatusLabel.text = RuuviLocalization.TagCharts.Status.disconnecting
                case .success:
                    syncStatusLabel.text = RuuviLocalization.TagCharts.Status.success
                case .failure:
                    syncStatusLabel.text = RuuviLocalization.TagCharts.Status.error
                }
            }
        } else {
            showSyncStatusLabel(show: false)
        }
    }

    func setSyncProgressViewHidden() {
        showSyncStatusLabel(show: false)
    }

    func showSyncInProgressDialog() {
        let alertVC = UIAlertController(
            title: RuuviLocalization.synchronisation,
            message: RuuviLocalization.TagCharts.Dismiss.Alert.message,
            preferredStyle: .alert
        )
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        present(alertVC, animated: true)
    }

    func showFailedToSyncIn() {
        let title = RuuviLocalization.TagCharts.FailedToSyncDialog.title
        let message = RuuviLocalization.TagCharts.FailedToSyncDialog.message
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        alertVC.addAction(UIAlertAction(
            title: RuuviLocalization.TagCharts.TryAgain.title,
            style: .default,
            handler: { [weak self] _ in
                guard let self else { return }
                self.output?.viewDidTriggerSync(for: self.snapshot)
            }
        ))
        present(alertVC, animated: true)
    }

    func showSwipeUpInstruction() {
        gestureInstructor.show(.swipeUp, after: 0.1)
    }

    func showSyncConfirmationDialog(for snapshot: RuuviTagCardSnapshot) {
        let title = RuuviLocalization.synchronisation
        let message = RuuviLocalization.gattSyncDescription
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.close, style: .cancel, handler: nil))
        let actionTitle = RuuviLocalization.doNotShowAgain
        alertVC.addAction(UIAlertAction(
            title: actionTitle,
            style: .default,
            handler: { [weak self] _ in
                self?.output?.viewDidTriggerDoNotShowSyncDialog()
            }
        ))
        present(alertVC, animated: true)
    }

    func showSyncAbortAlert(source: GraphHistoryAbortSyncSource) {
        let title = RuuviLocalization.TagCharts.DeleteHistoryConfirmationDialog.title
        var showAbortSyncMessage: Bool = false
        if case .inPageCancel = source {
            showAbortSyncMessage = true
        }
        let message = showAbortSyncMessage ? RuuviLocalization.TagCharts.AbortSync.Alert.message :
            RuuviLocalization.TagCharts.Dismiss.Alert.message

        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        let actionTitle = RuuviLocalization.TagCharts.AbortSync.Button.title
        alertVC.addAction(UIAlertAction(title: actionTitle, style: .destructive, handler: { [weak self] _ in
            self?.output?.viewDidConfirmAbortSync(source: source)
        }))
        present(alertVC, animated: true)
    }

    func showSyncAbortAlertForSwipe(to index: Int) {
        let title = RuuviLocalization.TagCharts.DeleteHistoryConfirmationDialog.title
        let message = RuuviLocalization.TagCharts.Dismiss.Alert.message
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        let actionTitle = RuuviLocalization.TagCharts.AbortSync.Button.title
        alertVC.addAction(UIAlertAction(title: actionTitle, style: .destructive, handler: { [weak self] _ in
            self?.output?
                .viewDidConfirmAbortSync(source: .rootNavigationButton(index))
        }))
        present(alertVC, animated: true)
    }

    func showExportSheet(with path: URL) {
        let vc = UIActivityViewController(
            activityItems: [path],
            applicationActivities: []
        )
        vc.excludedActivityTypes = [
            UIActivity.ActivityType.assignToContact,
            UIActivity.ActivityType.saveToCameraRoll,
            UIActivity.ActivityType.postToFlickr,
            UIActivity.ActivityType.postToVimeo,
            UIActivity.ActivityType.postToTencentWeibo,
            UIActivity.ActivityType.postToTwitter,
            UIActivity.ActivityType.postToFacebook,
            UIActivity.ActivityType.openInIBooks,
        ]
        vc.popoverPresentationController?.permittedArrowDirections = .up
        vc.popoverPresentationController?.sourceView = moreButton
        present(vc, animated: true)
    }

    func showLongerHistoryDialog() {
        let title = RuuviLocalization.longerHistoryTitle
        let message = RuuviLocalization.longerHistoryMessage
        let controller = UIAlertController(
            title: title,
            message: message,
            preferredStyle: .alert
        )
        controller.addAction(UIAlertAction(
            title: RuuviLocalization.ok,
            style: .cancel,
            handler: nil
        ))
        present(controller, animated: true)
    }

    func showGraphLongPressTutorialDialog() {
        let message = RuuviLocalization.tutorialChartLongTap
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertVC
            .addAction(
                UIAlertAction(
                    title: RuuviLocalization.ok,
                    style: .cancel,
                    handler: nil
                )
            )
        alertVC.addAction(UIAlertAction(
            title: RuuviLocalization.doNotShowAgain,
            style: .default,
            handler: { [weak self] _ in
                self?.output?.viewDidTriggerDoNotShowGraphLongPressTutorialDialog()
            }
        ))
        present(alertVC, animated: true)
    }
}

extension CardsGraphViewController {
    private func updateChartsCollectionConstaints(
        from variants: [MeasurementDisplayVariant],
        withAnimation: Bool = false
    ) {
        if variants.isEmpty {
            chartViews.removeAll()
            hideChartViews()
            return
        }

        guard viewIsVisible, scrollView.frame.height > 0 else {
            needsDeferredLayoutUpdate = true
            pendingScrollVariant = pendingScrollVariant ?? variants.first
            return
        }
        needsDeferredLayoutUpdate = false
        updateScrollviewBehaviour()

        chartViews = variants.map { chartView(for: $0) }
        rebuildChartsStack(with: variants)

        let scrollViewHeight = scrollView.frame.height
        let itemCount = variants.count

        let shouldShowCharts = !shouldHideChartsForLoading && (hasChartData ?? true)
        variants.forEach { variant in
            let view = chartView(for: variant)
            view.isHidden = !shouldShowCharts
            updateChartViewHeight(
                for: variant,
                totalHeight: scrollViewHeight,
                itemCount: itemCount,
                animated: withAnimation
            )
        }

        let hiddenVariants = Set(chartViewCache.keys).subtracting(variants)
        hiddenVariants.forEach { variant in
            chartViewCache[variant]?.isHidden = true
            chartHeightConstraints[variant]?.constant = 0
        }

        DispatchQueue.main.async { [weak self] in
            self?.view.layoutIfNeeded()
            self?.scrollView.layoutIfNeeded()
            if let variant = self?.pendingScrollVariant {
                self?.pendingScrollVariant = nil
                self?.scroll(to: variant)
            }
        }
    }

    private func chartView(for variant: MeasurementDisplayVariant) -> CardsGraphView {
        if let cached = chartViewCache[variant] {
            return cached
        }

        let view = CardsGraphView(variant: variant)
        view.chartDelegate = self
        view.underlyingView.graphInteractionChanged = { [weak self, weak view] active in
            guard let self, let view, self.usesCloudSummaries else { return }
            if active { self.activeGraphChart = view }
            self.chartViewCache.values.forEach { $0.underlyingView.historyYAxis.setInteraction(active) }
            self.output?.viewDidChangeGraphInteraction(active: active)
        }
        view.underlyingView.graphViewportChanged = { [weak self, weak view] _ in
            guard let self, let view, self.usesCloudSummaries, self.activeGraphChart === view else { return }
            self.chartDidTranslate(view)
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        chartViewCache[variant] = view
        ensureHeightConstraint(for: view, variant: variant)
        return view
    }

    private func visibleChartView(
        for variant: MeasurementDisplayVariant
    ) -> CardsGraphView? {
        chartViewCache[variant]
    }

    private func ensureHeightConstraint(
        for view: CardsGraphView,
        variant: MeasurementDisplayVariant
    ) {
        if chartHeightConstraints[variant] != nil {
            return
        }
        let constraint = view.heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        chartHeightConstraints[variant] = constraint
    }

    private func rebuildChartsStack(
        with variants: [MeasurementDisplayVariant]
    ) {
        chartsStackView.arrangedSubviews.forEach {
            chartsStackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        variants.forEach { variant in
            let view = chartView(for: variant)
            chartsStackView.addArrangedSubview(view)
        }
    }

    private func variant(for view: CardsGraphView) -> MeasurementDisplayVariant? {
        return chartViewCache.first(where: { $0.value === view })?.key
    }

    private func getItemHeight(
        from totalHeight: CGFloat,
        count: CGFloat
    ) -> CGFloat {
        if isLandscapeLayout {
            return totalHeight
        } else {
            let effectiveChartsPerScreen = count > 2 ? CGFloat(chartsPerScreen) : count
            return totalHeight / effectiveChartsPerScreen
        }
    }

    private func updateScrollviewBehaviour() {
        if isMarkerInteractionActive {
            scrollView.isScrollEnabled = false
            scrollView.showsVerticalScrollIndicator = false
            updateScrollInsetsForFade()
            scrollView.edgeFader?.updateFadeMask()
            return
        }
        if isLandscapeLayout {
            scrollView.isPagingEnabled = true
            scrollView.isScrollEnabled = true
            scrollView.showsVerticalScrollIndicator = true
        } else {
            let effectiveChartsPerScreen = chartModules.count > 2 ?
                chartsPerScreen : chartModules.count
            let needsScrolling = chartModules.count > effectiveChartsPerScreen
            scrollView.isPagingEnabled = false
            scrollView.isScrollEnabled = needsScrolling
            scrollView.showsVerticalScrollIndicator = needsScrolling
        }
        updateScrollInsetsForFade()
        scrollView.edgeFader?.updateFadeMask()
    }

    private func updateScrollInsetsForFade() {
        let insetHeight = scrollView.isScrollEnabled ? currentFadeTransitionHeight() : 0
        var inset = scrollView.contentInset
        inset.bottom = insetHeight
        scrollView.contentInset = inset
        scrollView.scrollIndicatorInsets = inset
    }

    private func currentFadeTransitionHeight() -> CGFloat {
        let baseHeight = graphScrollEdgeFadeConfiguration.fadeTransitionHeight
        let landscapeHeight = graphScrollEdgeFadeConfiguration.landscapeFadeTransitionHeight ?? baseHeight
        let portraitHeight = graphScrollEdgeFadeConfiguration.portraitFadeTransitionHeight ?? baseHeight

        if let orientation = view.window?.windowScene?.interfaceOrientation {
            return orientation.isLandscape ? landscapeHeight : portraitHeight
        }

        let bounds = view.bounds
        if bounds.width > 0, bounds.height > 0 {
            return bounds.width > bounds.height ? landscapeHeight : portraitHeight
        }

        let screenBounds = UIScreen.main.bounds
        return screenBounds.width > screenBounds.height ? landscapeHeight : portraitHeight
    }

    private func updateChartViewHeight(
        for variant: MeasurementDisplayVariant,
        totalHeight: CGFloat,
        itemCount: Int,
        animated: Bool
    ) {
        guard let constraint = chartHeightConstraints[variant], itemCount > 0 else {
            return
        }

        let targetHeight = getItemHeight(
            from: totalHeight,
            count: CGFloat(itemCount)
        )

        if animated {
            UIView.animate(withDuration: 0.2, animations: { [weak self] in
                constraint.constant = targetHeight
                self?.view.layoutIfNeeded()
            })
        } else {
            constraint.constant = targetHeight
        }
    }

    private func populateChartView(
        from data: RuuviGraphViewDataModel,
        displayType: MeasurementType,
        unit: String,
        settings: RuuviLocalSettings,
        view: CardsGraphView,
        preservingViewport: Bool = false
    ) {
        view.setChartLabel(
            type: displayType,
            measurementService: measurementService,
            unit: unit
        )
        let hadEntries = (view.underlyingView.data?.entryCount ?? 0) > 0
        view.underlyingView.data = data.chartData
        view.underlyingView.lowerAlertValue = data.lowerAlertValue
        view.underlyingView.upperAlertValue = data.upperAlertValue
        view.setSettings(settings: settings)
        view.localize()
        if let timeline = data.timelineRange {
            func range(_ minimum: Double?, _ maximum: Double?) -> ClosedRange<Double>? {
                guard let minimum, let maximum, minimum.isFinite, maximum.isFinite, minimum <= maximum else { return nil }
                return minimum...maximum
            }
            let extrema = data.summaryStatistics?(timeline)
            let drawn = (data.chartData?.entryCount ?? 0) > 0
                ? range(data.chartData?.yMin, data.chartData?.yMax) : nil
            view.underlyingView.historyYAxis.update(exact: range(extrema?.min, extrema?.max), drawn: drawn,
                reset: !preservingViewport || !hadEntries)
        } else {
            view.underlyingView.historyYAxis.clear()
            if !preservingViewport || !hadEntries {
                let minimum = data.chartData?.yMin ?? 0
                let maximum = data.chartData?.yMax ?? 0
                view.setYAxisLimit(min: minimum.isFinite ? minimum : 0, max: maximum.isFinite ? maximum : 0)
            }
        }
        view.underlyingView.highlightValue(nil)
        view.setChartStatVisible(show: showChartStat)
        if let sensor = data.historySensor {
            // Enter history state before latest-value callbacks or the next frame:
            // the exact statistics below are deliberately calculated after layout.
            view.setHistoryChartStat(.init(values: nil, phase: .updating), sensor: sensor,
                                     type: displayType, measurementService: measurementService)
        }

        // Calculation of min/max depends on the chart
        // internal viewport state. Give it a chance to
        // redraw itself before calculation.
        // Fixes https://github.com/ruuvi/com.ruuvi.station.ios/issues/1758
        DispatchQueue.main.async { [weak self] in
            guard let sSelf = self else { return }
            sSelf.calculateMinMaxForChart(for: view)
            if sSelf.showAlertRangeInGraph {
                sSelf.calculateAlertFillIfNeeded(for: view)
            }
        }
        if showAlertRangeInGraph {
            calculateAlertFillIfNeeded(for: view)
        }
    }

    private func clearChartData() {
        historyStatistics.removeAll()
        summaryStatistics.removeAll()
        chartViewCache.values.forEach {
            $0.clearChartData()
            $0.underlyingView.highlightValue(nil)
        }
    }

    private func resetXAxisTimeline() {
        chartViewCache.values.forEach {
            $0.resetCustomAxisMinMax()
        }
    }

    private func resolveGlobalTimelineRange(
        from chartViewData: [RuuviGraphViewDataModel]
    ) -> ClosedRange<Double>? {
        let ranges = chartViewData.compactMap { model -> ClosedRange<Double>? in
            guard let dataSet = model.chartData?.dataSets.first as? LineChartDataSet,
                  !dataSet.entries.isEmpty else {
                return nil
            }
            return resolveTimelineRange(from: dataSet.entries)
        }

        return mergeTimelineRanges(ranges)
    }

    private func resolveGlobalTimelineRange(
        from chartViews: [CardsGraphView]
    ) -> ClosedRange<Double>? {
        let ranges = chartViews.compactMap { view -> ClosedRange<Double>? in
            guard let dataSet = view.underlyingView.data?.dataSets.first as? LineChartDataSet,
                  !dataSet.entries.isEmpty else {
                return nil
            }
            return resolveTimelineRange(from: dataSet.entries)
        }

        return mergeTimelineRanges(ranges)
    }

    private func resolveTimelineRange(
        from entries: [ChartDataEntry]
    ) -> ClosedRange<Double>? {
        let xValues = entries.map(\.x)
        guard let minX = xValues.min(),
              let maxX = xValues.max(),
              minX.isFinite,
              maxX.isFinite else {
            return nil
        }
        return minX...maxX
    }

    private func mergeTimelineRanges(
        _ ranges: [ClosedRange<Double>]
    ) -> ClosedRange<Double>? {
        guard let minX = ranges.map(\.lowerBound).min(),
              let maxX = ranges.map(\.upperBound).max() else {
            return nil
        }
        return minX...maxX
    }

    // MARK: - UI RELATED METHODS

    private func showSyncStatusLabel(show: Bool) {
        syncProgressView.alpha = show ? 1 : 0
        syncButton.alpha = show ? 0 : 1
    }

    private func hideChartViews() {
        chartViewCache.values.forEach {
            $0.isHidden = true
        }
    }

    private func showChartViews() {
        chartViews.forEach {
            $0.isHidden = false
        }
    }

    private func applyHasChartDataState() {
        guard let hasData = hasChartData else { return }
        if hasData {
            hideNoDataLabel()
            showChartViews()
        } else {
            showNoDataLabel()
            hideChartViews()
        }
    }

    private func hideNoDataLabel() {
        if noDataLabel.alpha != 0 {
            noDataLabel.alpha = 0
        }
    }

    private func showNoDataLabel() {
        if noDataLabel.alpha != 1 {
            noDataLabel.alpha = 1
        }
    }

    private func calculateAlertFillIfNeeded(for view: CardsGraphView) {
        guard let data = view.underlyingView.data,
              let dataSet = data.dataSets.first as? LineChartDataSet else {
            return
        }

        let upperAlertValue = view.underlyingView.upperAlertValue
        let lowerAlertValue = view.underlyingView.lowerAlertValue
        guard upperAlertValue != nil || lowerAlertValue != nil else {
            dataSet.hasAlertRange = false
            return
        }

        let shouldKeepAlertRangeVisible = dataSet.hasAlertRange

        // Update limits without changing whether the current alert range is visible.
        dataSet.lowerAlertLimit = lowerAlertValue.map { CGFloat($0) } ?? .nan
        dataSet.upperAlertLimit = upperAlertValue.map { CGFloat($0) } ?? .nan
        dataSet.alertColor = RuuviColor.graphAlertColor.color
        dataSet.hasAlertRange = shouldKeepAlertRangeVisible
    }

    private func calculateMinMaxForChart(for view: CardsGraphView) {
        if let variant = variant(for: view), let (sensor, summarize) = historyStatistics[variant] {
            let lower = view.underlyingView.lowestVisibleX
            let upper = view.underlyingView.highestVisibleX
            guard lower.isFinite, upper.isFinite, lower <= upper else { return }
            view.setHistoryChartStat(summarize(lower...upper), sensor: sensor,
                                     type: variant.type, measurementService: measurementService)
            return
        }
        if let variant = variant(for: view), let summarize = summaryStatistics[variant] {
            let lower = view.underlyingView.lowestVisibleX
            let upper = view.underlyingView.highestVisibleX
            guard lower.isFinite, upper.isFinite, lower <= upper else { return }
            let stats = summarize(lower...upper)
            view.setChartStat(min: stats.min, max: stats.max, avg: stats.average,
                              type: variant.type, measurementService: measurementService)
            return
        }
        guard let data = view.underlyingView.data,
              let dataSet = data.dataSets.first as? LineChartDataSet else {
            return
        }

        let lowestVisibleX = view.underlyingView.lowestVisibleX
        let highestVisibleX = view.underlyingView.highestVisibleX

        var minVisibleYValue = Double.greatestFiniteMagnitude
        var maxVisibleYValue = -Double.greatestFiniteMagnitude

        dataSet.entries.forEach { entry in
            if entry.x >= lowestVisibleX, entry.x <= highestVisibleX {
                minVisibleYValue = min(minVisibleYValue, entry.y)
                maxVisibleYValue = max(maxVisibleYValue, entry.y)
            }
        }

        if minVisibleYValue == Double.greatestFiniteMagnitude {
            minVisibleYValue = 0
        }
        if maxVisibleYValue == -Double.greatestFiniteMagnitude {
            maxVisibleYValue = 0
        }

        let averageYValue = calculateVisibleAverage(
            chartView: view.underlyingView,
            dataSet: dataSet
        )

        let measurementType = variant(for: view).map { $0.type } ?? view.measurementType

        view.setChartStat(
            min: minVisibleYValue,
            max: maxVisibleYValue,
            avg: averageYValue,
            type: measurementType,
            measurementService: measurementService
        )
    }

    /**
     Calculate the average value of visible data points on a `LineChartView`.
     This function computes the average by considering the area under the curve
     formed by the visible data points and then divides it by the width of the visible x-range.
     The area under the curve is approximated using the trapezoidal rule.

     - Parameters:
     - chartView: The `LineChartView` instance whose visible range's average needs to be calculated.
     - dataSet: The `LineChartDataSet` containing data points to be considered.

     - Returns: The average value of visible data points.

     - Note:
     The function uses the trapezoidal rule for approximation. The formula for the trapezoidal rule is:
     A = (b - a) * (f(a) + f(b)) / 2
     Where:
     - A is the area of the trapezium.
     - a and b are the x-coordinates of the two data points.
     - f(a) and f(b) are the y-coordinates (or values) of the two data points.

     The average is then computed as the total area divided by the width of the visible x-range.
     */
    private func calculateVisibleAverage(chartView: LineChartView, dataSet: LineChartDataSet) -> Double {
        // Get the x-values defining the visible range of the chart.
        let lowestVisibleX = chartView.lowestVisibleX
        let highestVisibleX = chartView.highestVisibleX

        // Filter out the entries that lie within the visible range.
        let visibleEntries = dataSet.entries.filter { $0.x >= lowestVisibleX && $0.x <= highestVisibleX }

        // If there are no visible entries, return an average of 0.
        guard !visibleEntries.isEmpty else { return 0.0 }

        var totalArea = 0.0
        // Compute the area under the curve for each pair of consecutive points.
        for i in 1 ..< visibleEntries.count {
            let x1 = visibleEntries[i - 1].x
            let y1 = visibleEntries[i - 1].y
            let x2 = visibleEntries[i].x
            let y2 = visibleEntries[i].y

            // Calculate the area of the trapezium formed by two consecutive data points.
            let area = (x2 - x1) * (y1 + y2) / 2.0
            totalArea += area
        }

        // Calculate the width of the visible x-range.
        let timeSpan = visibleEntries.last!.x - visibleEntries.first!.x

        // If all visible data points have the same x-value, simply return the average of their y-values.
        if timeSpan == 0 {
            return visibleEntries.map(\.y).reduce(0, +) / Double(visibleEntries.count)
        }

        // Compute the average using the trapezoidal rule.
        return totalArea / timeSpan
    }

    private func ensureLayoutComplete() {
        view.layoutIfNeeded()
        scrollView.layoutIfNeeded()
    }

    private func scrollToTarget(
        _ targetFrame: CGRect,
        targetView: CardsGraphView
    ) {
        let newOffset = calculateNewOffset(for: targetFrame)
        let clampedOffset = clampOffset(newOffset)
        scrollView.setContentOffset(clampedOffset, animated: false)
        if shouldHighlightOnScroll {
            scheduleHighlightAnimation(for: targetView)
            shouldHighlightOnScroll = false
        }
    }

    private func calculateNewOffset(for targetFrame: CGRect) -> CGPoint {
        var newOffset = scrollView.contentOffset

        if scrollView.isPagingEnabled {
            newOffset.y = calculatePageOffset(for: targetFrame)
        } else {
            newOffset.y = calculateRegularOffset(for: targetFrame)
        }

        return newOffset
    }

    private func calculatePageOffset(for targetFrame: CGRect) -> CGFloat {
        let pageHeight = scrollView.bounds.height
        let maxOffset = max(0, scrollView.contentSize.height - pageHeight)
        let targetPageIndex = floor(targetFrame.minY / pageHeight)
        return min(targetPageIndex * pageHeight, maxOffset)
    }

    private func calculateRegularOffset(for targetFrame: CGRect) -> CGFloat {
        let visibleRect = scrollView.visibleRect
        let currentOffset = scrollView.contentOffset.y

        if targetFrame.minY < visibleRect.minY {
            // Target is above - scroll up to show top
            return targetFrame.minY
        } else if targetFrame.maxY > visibleRect.maxY {
            // Target is below - scroll down
            let idealOffset = targetFrame.maxY - scrollView.bounds.height
            let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
            let calculatedOffset = min(idealOffset, maxOffset)

            // If target is taller than visible area, prioritize showing the top
            return targetFrame.height > scrollView.bounds.height ? targetFrame.minY : calculatedOffset
        }

        return currentOffset
    }

    private func clampOffset(_ offset: CGPoint) -> CGPoint {
        let maxY = scrollView.contentSize.height - scrollView.bounds.height
        return CGPoint(
            x: offset.x,
            y: max(0, min(offset.y, maxY))
        )
    }

    private func scheduleHighlightAnimation(for targetView: CardsGraphView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + highlightAnimationDelay) { [weak self] in
            self?.highlightTarget(targetView)
        }
    }

    private func highlightTarget(_ targetView: CardsGraphView) {
        addHighlightAnimation(to: targetView)
    }

    private func addHighlightAnimation(to chartView: CardsGraphView) {
        // Create a highlight overlay
        let highlightView = UIView()
        highlightView.backgroundColor = UIColor.white.withAlphaComponent(0.3)
        highlightView.alpha = 0
        highlightView.translatesAutoresizingMaskIntoConstraints = false

        chartView.addSubview(highlightView)
        NSLayoutConstraint.activate([
            highlightView.topAnchor.constraint(equalTo: chartView.topAnchor),
            highlightView.leadingAnchor.constraint(equalTo: chartView.leadingAnchor),
            highlightView.trailingAnchor.constraint(equalTo: chartView.trailingAnchor),
            highlightView.bottomAnchor.constraint(equalTo: chartView.bottomAnchor),
        ])

        // Animate the highlight
        UIView.animate(withDuration: 0.4, animations: {
            highlightView.alpha = 1
        }) { _ in
            UIView.animate(withDuration: 0.3, delay: 0.1, options: [], animations: {
                highlightView.alpha = 0
            }) { _ in
                highlightView.removeFromSuperview()
            }
        }

        // Add a subtle scale animation to the chart
        let originalTransform = chartView.transform
        UIView.animate(withDuration: 0.15, animations: {
            chartView.transform = CGAffineTransform(scaleX: 1.02, y: 1.02)
        }) { _ in
            UIView.animate(withDuration: 0.15, animations: {
                chartView.transform = originalTransform
            })
        }
    }
}

// MARK: - UIScrollViewDelegate
extension CardsGraphViewController: UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_: UIScrollView) {
        output?.viewDidStartScrolling()
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            output?.viewDidEndScrolling()
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        output?.viewDidEndScrolling()
    }
}

private extension Int {
    var days: String {
        switch self {
        case 1:
            RuuviLocalization.day1
        case 2:
            RuuviLocalization.day2
        case 3:
            RuuviLocalization.day3
        case 4:
            RuuviLocalization.day4
        case 5:
            RuuviLocalization.day5
        case 6:
            RuuviLocalization.day6
        case 7:
            RuuviLocalization.day7
        case 8:
            RuuviLocalization.day8
        case 9:
            RuuviLocalization.day9
        case 10:
            RuuviLocalization.day10
        default:
            RuuviLocalization.dayX(Float(self))
        }
    }
}

private extension UIScrollView {
    var visibleRect: CGRect {
        CGRect(
            x: contentOffset.x,
            y: contentOffset.y,
            width: bounds.width,
            height: bounds.height
        )
    }
}

// swiftlint:enable type_body_length
