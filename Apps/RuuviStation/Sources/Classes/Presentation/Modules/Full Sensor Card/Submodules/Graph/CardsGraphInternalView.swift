// swiftlint:disable file_length

import DGCharts
import RuuviLocal
import RuuviLocalization
import RuuviOntology
import RuuviService
import UIKit

enum CardsGraphSource {
    case cards
    case mesurementDetails
}

protocol CardsGraphInternalViewDelegate: NSObjectProtocol {
    func chartDidTranslate(_ chartView: CardsGraphInternalView)
    func chartValueDidSelect(
        _ chartView: CardsGraphInternalView,
        entry: ChartDataEntry,
        highlight: Highlight
    )
    func chartValueDidDeselect(_ chartView: CardsGraphInternalView)
    func chartDidSingleTap(_ chartView: CardsGraphInternalView, location: CGPoint)
    func chartMarkerInteractionDidBegin(_ chartView: CardsGraphInternalView)
    func chartMarkerInteractionDidEnd(_ chartView: CardsGraphInternalView)
}

class CardsGraphInternalView: LineChartView {
    weak var chartDelegate: CardsGraphInternalViewDelegate?

    var lowerAlertValue: Double?
    var upperAlertValue: Double?
    var graphType: MeasurementType = .temperature

    var graphInteractionChanged: ((Bool) -> Void)?
    var graphViewportChanged: ((ClosedRange<Double>) -> Void)?
    private var graphGestures = Set<ObjectIdentifier>()
    var isGraphInteracting: Bool { !graphGestures.isEmpty }
    private var lastReportedGraphRange: ClosedRange<Double>?
    private var indirectPanTranslation: CGPoint?

    lazy var historyYAxis = HistoryYAxisController(chart: self)

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { historyYAxis.cancel() }
    }

    var needsGraphRenderTiming = false

    override func draw(_ rect: CGRect) {
        let began = ProcessInfo.processInfo.systemUptime
        super.draw(rect)
        if needsGraphRenderTiming {
            needsGraphRenderTiming = false
            GraphInteractionDiagnostics.record(
                "draw"
                + " points=\(data?.entryCount ?? 0) span=\(highestVisibleX - lowestVisibleX)"
                + " draw_ms=\((ProcessInfo.processInfo.systemUptime - began) * 1000)"
            )
        }
        // Includes inertial pan frames, which don't consistently send chartTranslated.
        let lower = lowestVisibleX
        let upper = highestVisibleX
        guard lower.isFinite, upper.isFinite, lower < upper else { return }
        let range = lower...upper
        guard lastReportedGraphRange != range else { return }
        lastReportedGraphRange = range
        graphViewportChanged?(range)
    }

    @objc private func graphGestureChanged(_ recognizer: UIGestureRecognizer) {
        if let pan = recognizer as? UIPanGestureRecognizer { handleIndirectPan(pan) }
        let identifier = ObjectIdentifier(recognizer)
        switch recognizer.state {
        case .began: graphGestures.insert(identifier)
        case .ended, .cancelled, .failed: graphGestures.remove(identifier)
        default: return
        }
        GraphInteractionDiagnostics.record(
            "gesture kind=\(recognizer is UIPinchGestureRecognizer ? "pinch" : "pan") state=\(recognizer.state.rawValue) touches=\(recognizer.numberOfTouches)"
        )
        historyYAxis.setInteraction(!graphGestures.isEmpty)
        graphInteractionChanged?(!graphGestures.isEmpty)
    }

    /// DGCharts ignores pans that begin with no active touches. Simulator and
    /// indirect input can deliver a completed/coalesced drag in that form. Use
    /// its accumulated translation, including the final movement, without
    /// changing the normal touch-pan path or its deceleration.
    private func handleIndirectPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            guard pan.numberOfTouches == 0, dragEnabled, data != nil else { return }
            stopDeceleration()
            indirectPanTranslation = .zero
        case .changed, .ended:
            break
        case .cancelled, .failed:
            indirectPanTranslation = nil
            return
        default:
            return
        }
        guard let previous = indirectPanTranslation else { return }
        let current = pan.translation(in: self)
        GraphInteractionDiagnostics.record("indirect_pan state=\(pan.state.rawValue) x=\(current.x) y=\(current.y)")
        indirectPanTranslation = pan.state == .ended ? nil : current
        let deltaX = dragXEnabled ? current.x - previous.x : 0
        let deltaY = dragYEnabled ? (current.y - previous.y) * (leftAxis.isInverted ? -1 : 1) : 0
        let original = viewPortHandler.touchMatrix
        let translated = original.concatenating(CGAffineTransform(translationX: deltaX, y: deltaY))
        let result = viewPortHandler.refresh(newMatrix: translated, chart: self, invalidate: true)
        if result != original { chartDelegate?.chartDidTranslate(self) }
    }

    // MARK: - Private
    private lazy var markerView = CardsGraphMarkerView()
    private var settings: RuuviLocalSettings!
    private var source: CardsGraphSource = .cards
    private var markerInteractionActive = false
    private var dragWasEnabled: Bool?
    private var pinnedHighlight: Highlight?
    private var currentHighlight: Highlight?
    private var suppressNextDeselectCallback = false
    private var isLongPressActive = false
    private lazy var longPressRecognizer = UILongPressGestureRecognizer(
        target: self,
        action: #selector(handleLongPress(_:))
    )
    private lazy var tapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(
            target: self,
            action: #selector(handleTap(_:))
        )
        recognizer.cancelsTouchesInView = false
        return recognizer
    }()

    // MARK: - LifeCycle
    init(source: CardsGraphSource, graphType: MeasurementType) {
        self.source = source
        self.graphType = graphType
        super.init(frame: .zero)
        delegate = self
        configure()
        localize()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        configure()
        localize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // UIKit also asks the touched chart about its ancestors' recognizers.
        // Reject only our own pan so the page's scroll recognizer can begin.
        if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === self, pan.numberOfTouches < 2 {
            let translation = pan.translation(in: self)
            let direction = translation == .zero ? pan.velocity(in: self) : translation
            // One finger browses the chart list, even after X or Y zoom. Two
            // fingers can still pan a Y-zoomed chart. Accumulated movement is
            // more reliable than the first velocity sample for diagonal swipes.
            if abs(direction.y) > abs(direction.x), hasVerticallyScrollableAncestor {
                return false
            }
        }
        let shouldBegin = super.gestureRecognizerShouldBegin(gestureRecognizer)
        if gestureRecognizer is UIPinchGestureRecognizer {
            // Indirect pinches (for example Simulator trackpad gestures) may have
            // fewer than two touches. DGCharts' axis detection reads touch 1;
            // its simultaneous-axis mode uses the gesture centroid instead.
            pinchZoomEnabled = shouldBegin && gestureRecognizer.numberOfTouches < 2
        }
        GraphInteractionDiagnostics.record(
            "gesture_begin kind=\(gestureRecognizer is UIPinchGestureRecognizer ? "pinch" : "other")"
            + " allowed=\(shouldBegin) touches=\(gestureRecognizer.numberOfTouches)"
        )
        return shouldBegin
    }

    private var hasVerticallyScrollableAncestor: Bool {
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom
                   > scroll.bounds.height + 1 {
                return true
            }
            ancestor = view.superview
        }
        return false
    }

    // MARK: - Private

    @objc private func finishPinchGesture(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .ended, .cancelled, .failed:
            pinchZoomEnabled = false
        default:
            break
        }
    }

    private func configure() {
        renderer = HistoryLineChartRenderer(dataProvider: self, animator: chartAnimator, viewPortHandler: viewPortHandler)
        chartDescription.enabled = false
        dragEnabled = true
        setScaleEnabled(true)
        pinchZoomEnabled = false
        highlightPerDragEnabled = false
        highlightPerTapEnabled = false
        backgroundColor = .clear
        legend.enabled = false

        xAxis.labelPosition = .bottom
        xAxis.labelFont = UIFont.ruuviCaption2()
        xAxis.labelTextColor =
            (source == .mesurementDetails) ? RuuviColor.dashboardIndicator.color : UIColor.white
        xAxis.drawAxisLineEnabled = true
        xAxis.drawGridLinesEnabled = true
        xAxis.gridColor = xAxis.gridColor.withAlphaComponent(0.4)
        xAxis.centerAxisLabelsEnabled = false
        xAxis.setLabelCount(5, force: false)
        xAxis.valueFormatter = XAxisValueFormatter()

        leftAxis.labelPosition = .outsideChart
        leftAxis.labelAlignment = .right
        leftAxis.labelFont = UIFont.ruuviCaption2()
        leftAxis.setLabelCount(6, force: false)
        leftAxis.drawGridLinesEnabled = true
        leftAxis.gridColor = leftAxis.gridColor.withAlphaComponent(0.4)
        leftAxis.labelTextColor =
            (source == .mesurementDetails) ? RuuviColor.dashboardIndicator.color : UIColor.white
        leftAxis.minWidth = UIDevice.isTablet() ? 54.0 : 44.0
        leftAxis.maxWidth = UIDevice.isTablet() ? 54.0 : 44.0
        leftAxis.xOffset = 6
        leftAxis.granularityEnabled = true
        leftAxis.granularity = 1
        leftAxis.spaceBottom = 0.2

        rightAxis.enabled = false

        legend.form = .line
        scaleXEnabled = true
        scaleYEnabled = true
        viewPortHandler.setMaximumScaleX(5000)
        viewPortHandler.setMaximumScaleY(30)
        noDataTextColor = UIColor.clear

        drawMarkers = true
        markerView.chartView = self
        marker = markerView
        setExtraOffsets(left: 2, top: 4, right: 20, bottom: 2)

        // A first tap must not open the tutorial while a double-tap zoom is pending.
        for case let doubleTap as UITapGestureRecognizer in gestureRecognizers ?? []
            where doubleTap.numberOfTapsRequired == 2 {
            tapRecognizer.require(toFail: doubleTap)
        }
        tapRecognizer.require(toFail: longPressRecognizer)
        addGestureRecognizer(tapRecognizer)
        addGestureRecognizer(longPressRecognizer)
        for recognizer in gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer || recognizer is UIPinchGestureRecognizer {
            if let pan = recognizer as? UIPanGestureRecognizer {
                pan.allowedScrollTypesMask = .all
            }
            recognizer.addTarget(self, action: #selector(graphGestureChanged(_:)))
        }
        for case let recognizer as UIPinchGestureRecognizer in gestureRecognizers ?? [] {
            recognizer.addTarget(self, action: #selector(finishPinchGesture(_:)))
        }
    }

    private func reloadData() {
        data?.notifyDataChanged()
        notifyDataSetChanged()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            pinnedHighlight = nil
            guard highlightTouchPoint(
                point,
                pin: true,
                notifyDelegate: true
            ) != nil else { return }
            isLongPressActive = true
            beginMarkerInteractionIfNeeded()
        case .changed:
            guard isLongPressActive else { return }
            highlightTouchPoint(point, pin: true, notifyDelegate: true)
        case .ended, .cancelled, .failed:
            isLongPressActive = false
            endMarkerInteraction(clearHighlight: false)
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        if currentHighlight != nil,
           let markerView = marker as? CardsGraphMarkerView {
            let location = gesture.location(in: self)
            if markerView.lastDrawnRect.contains(location) {
                clearPinnedHighlight()
                return
            }
        }
        chartDelegate?.chartDidSingleTap(
            self,
            location: gesture.location(in: self)
        )
    }

    private func beginMarkerInteractionIfNeeded() {
        guard !markerInteractionActive else { return }
        markerInteractionActive = true
        dragWasEnabled = dragEnabled
        dragEnabled = false
        chartDelegate?.chartMarkerInteractionDidBegin(self)
    }

    private func endMarkerInteraction(clearHighlight: Bool) {
        if markerInteractionActive {
            markerInteractionActive = false
            chartDelegate?.chartMarkerInteractionDidEnd(self)
        }

        if let dragWasEnabled {
            dragEnabled = dragWasEnabled
        }

        if clearHighlight {
            clearPinnedHighlight()
        }

        dragWasEnabled = nil
    }

    private func clearPinnedHighlight() {
        pinnedHighlight = nil
        clearHighlight(notifyDelegate: true)
    }

    private func clearHighlight(notifyDelegate: Bool) {
        currentHighlight = nil
        suppressNextDeselectCallback = true
        highlightValue(nil)
        if notifyDelegate {
            chartDelegate?.chartValueDidDeselect(self)
        }
    }

    @discardableResult
    private func highlightTouchPoint(
        _ point: CGPoint,
        pin: Bool,
        notifyDelegate: Bool
    ) -> Highlight? {
        guard let highlight = getHighlightByTouchPoint(point) else { return nil }
        if pin {
            pinnedHighlight = highlight
        }
        applyHighlight(highlight, notifyDelegate: notifyDelegate)
        return highlight
    }

    private func applyHighlight(_ highlight: Highlight, notifyDelegate: Bool) {
        currentHighlight = highlight
        highlightValue(highlight)
        guard notifyDelegate,
              let entry = entry(for: highlight) else {
            return
        }
        chartDelegate?.chartValueDidSelect(
            self,
            entry: entry,
            highlight: highlight
        )
    }

    private func entry(for highlight: Highlight) -> ChartDataEntry? {
        guard let data else { return nil }
        let dataSetCount = data.dataSets.count
        guard dataSetCount > 0 else { return nil }
        let resolvedIndex = min(max(0, highlight.dataSetIndex), dataSetCount - 1)
        let dataSet = data.dataSets[resolvedIndex]
        return dataSet.entryForXValue(highlight.x, closestToY: highlight.y)
    }
}

extension CardsGraphInternalView: ChartViewDelegate {
    func chartTranslated(
        _: ChartViewBase,
        dX _: CGFloat,
        dY _: CGFloat
    ) {
        chartDelegate?.chartDidTranslate(self)
    }

    func chartScaled(
        _: ChartViewBase,
        scaleX _: CGFloat,
        scaleY _: CGFloat
    ) {
        chartDelegate?.chartDidTranslate(self)
    }

    func chartValueSelected(
        _: ChartViewBase,
        entry: ChartDataEntry,
        highlight: Highlight
    ) {
        chartDelegate?.chartValueDidSelect(
            self,
            entry: entry,
            highlight: highlight
        )
    }

    func chartValueNothingSelected(_: ChartViewBase) {
        if let pinnedHighlight {
            suppressNextDeselectCallback = false
            applyHighlight(pinnedHighlight, notifyDelegate: false)
            return
        }
        if suppressNextDeselectCallback {
            suppressNextDeselectCallback = false
            return
        }
        currentHighlight = nil
        chartDelegate?.chartValueDidDeselect(self)
    }
}

extension CardsGraphInternalView {
    func localize() {
        xAxis.valueFormatter = XAxisValueFormatter()
        leftAxis.valueFormatter = YAxisValueFormatter()
    }

    func clearChartData() {
        historyYAxis.clear()
        clearValues()
        resetCustomAxisMinMax()
        resetZoom()
        reloadData()
        fitScreen()
    }

    func setYAxisLimit(min: Double, max: Double) {
        if source == .mesurementDetails && graphType == .aqi {
            leftAxis.axisMinimum = 0
            leftAxis.axisMaximum = 100
            leftYAxisRenderer = AQIYAxisRenderer(
                viewPortHandler: viewPortHandler,
                axis: leftAxis,
                transformer: getTransformer(forAxis: .left)
            )
        } else {
            leftAxis.axisMinimum = min - 1
            leftAxis.axisMaximum = max + 1
            leftYAxisRenderer = CustomYAxisRenderer(
                viewPortHandler: viewPortHandler,
                axis: leftAxis,
                transformer: getTransformer(forAxis: .left)
            )
        }

        // Ensure entries are calculated
        leftAxis.calculate(min: leftAxis.axisMinimum, max: leftAxis.axisMaximum)

        // Set these values if entries greater than 0, otherwise the implementation of
        // YAxisRenderer within Charts lib could lead to crash in looping though the range as
        // the range of labels is modified by these below booleans and could end up in a state
        // where starting range could be greater than the ending range.
        let entriesNotZero = leftAxis.entries.count > 0
        leftAxis.drawTopYLabelEntryEnabled = !entriesNotZero
        leftAxis.drawBottomYLabelEntryEnabled = !entriesNotZero
    }

    func setXAxisRenderer(
        showAll: Bool,
        timelineRange: ClosedRange<Double>? = nil
    ) {
        let axisRenderer = xAxisRenderer as? CustomXAxisRenderer ?? CustomXAxisRenderer(
            from: 0,
            viewPortHandler: viewPortHandler,
            axis: xAxis,
            transformer: getTransformer(forAxis: .left)
        )
        xAxisRenderer = axisRenderer

        if showAll {
            if let timelineRange {
                applyXAxisRange(
                    min: timelineRange.lowerBound,
                    max: timelineRange.upperBound
                )
            } else if let dataTimelineRange = resolveDataTimelineRange() {
                applyXAxisRange(
                    min: dataTimelineRange.lowerBound,
                    max: dataTimelineRange.upperBound
                )
            } else {
                resetCustomAxisMinMax()
            }
            return
        } else {
            let from = RuuviHistoryWindow.start(
                limitHours: SensorHistoryRetention.localDays * 24,
                requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
            )
            xAxis.axisMinimum = from.timeIntervalSince1970
            xAxis.axisMaximum = Date().timeIntervalSince1970
        }
    }

    private func applyXAxisRange(min: Double, max: Double) {
        guard min.isFinite, max.isFinite else {
            return
        }
        let maximum = max > min ? max : min + 1
        let changed = xAxis.axisMinimum != min || xAxis.axisMaximum != maximum
        xAxis.axisMinimum = min
        xAxis.axisMaximum = maximum
        guard changed else { return }
        // Updating AxisBase alone leaves DGCharts' coordinate transform on the
        // previous data extent (for example a lone point's two-second range).
        // Rebuild it before visible-range statistics or gestures read it.
        notifyDataSetChanged()
    }

    private func resolveDataTimelineRange() -> ClosedRange<Double>? {
        guard let dataSet = data?.dataSets.first as? LineChartDataSet,
              !dataSet.entries.isEmpty else {
            return nil
        }

        let xValues = dataSet.entries.map(\.x)
        guard let minX = xValues.min(),
              let maxX = xValues.max(),
              minX.isFinite,
              maxX.isFinite else {
            return nil
        }

        return minX...maxX
    }

    func resetCustomAxisMinMax() {
        xAxis.resetCustomAxisMin()
        xAxis.resetCustomAxisMax()
    }

    func setSettings(settings: RuuviLocalSettings) {
        self.settings = settings
    }

    // MARK: - UpdateUI

    func updateDataSet(
        with newData: [ChartDataEntry],
        isFirstEntry: Bool,
        firstEntry: RuuviMeasurement?,
        showAlertRangeInGraph: Bool
    ) {
        if isFirstEntry {
            let emptyDataSet = LineChartData(
                dataSet: RuuviGraphDataSetFactory.newDataSet(
                    upperAlertValue: upperAlertValue,
                    lowerAlertValue: lowerAlertValue,
                    showAlertRangeInGraph: showAlertRangeInGraph
                )
            )
            data = emptyDataSet
        }

        if highestVisibleX >= data?.xMax ?? 0 {
            for point in newData {
                if let set = data?.dataSets.first as? LineChartDataSet,
                    let index = data?.index(
                    of: set
                ) {
                    data?.appendEntry(point, toDataSet: index)
                    setYAxisLimit(min: data?.yMin ?? 0, max: data?.yMax ?? 0)
                }
            }

            if !settings.chartShowAll {
                let from = RuuviHistoryWindow.start(
                    limitHours: SensorHistoryRetention.localDays * 24,
                    requestedHours: settings.chartShowAll ? nil : settings.chartDurationHours
                )
                xAxis.axisMinimum = from.timeIntervalSince1970
                xAxis.axisMaximum = Date().timeIntervalSince1970
            }

            reloadData()
        }
    }

    func setMarker(
        with type: MeasurementType,
        measurementService: RuuviServiceMeasurement,
        unit: String
    ) {
        if let marker = marker as? CardsGraphMarkerView {
            marker.initialise(
                with: unit,
                type: type,
                measurementService: measurementService,
                parentFrame: frame
            )
        }
    }

    func highlightEntry(
        atX xValue: Double,
        closestToY yValue: Double,
        dataSetIndex: Int
    ) {
        guard let data else {
            clearHighlight(notifyDelegate: false)
            return
        }

        let dataSetCount = data.dataSets.count
        guard dataSetCount > 0 else {
            clearHighlight(notifyDelegate: false)
            return
        }

        let resolvedIndex = min(max(0, dataSetIndex), dataSetCount - 1)
        let dataSet = data.dataSets[resolvedIndex]
        guard let entry = dataSet.entryForXValue(xValue, closestToY: yValue) else {
            clearHighlight(notifyDelegate: false)
            return
        }

        let highlight = Highlight(
            x: entry.x,
            y: entry.y,
            dataSetIndex: resolvedIndex
        )
        applyHighlight(highlight, notifyDelegate: false)
    }

    func clearMarker() {
        pinnedHighlight = nil
        clearHighlight(notifyDelegate: false)
    }

    /// The lowest y-index (value on the y-axis) that is still visible on he chart.
    var lowestVisibleY: Double {
        var pt = CGPoint(
            x: viewPortHandler.contentLeft,
            y: viewPortHandler.contentBottom
        )

        getTransformer(forAxis: .left).pixelToValues(&pt)

        return max(leftAxis.axisMinimum, Double(pt.y))
    }

    /// The highest y-index (value on the y-axis) that is still visible on the chart.
    var highestVisibleY: Double {
        var pt = CGPoint(
            x: viewPortHandler.contentLeft,
            y: viewPortHandler.contentTop
        )

        getTransformer(forAxis: .left).pixelToValues(&pt)

        return min(leftAxis.axisMaximum, Double(pt.y))
    }
}

// swiftlint:enable file_length


/// Keeps automatic Y fitting separate from data replacement and manual zoom.
final class HistoryYAxisController {
    private weak var chart: CardsGraphInternalView?
    private var exact: ClosedRange<Double>?
    private var drawn: ClosedRange<Double>?
    private var interacting = false
    private var pending: DispatchWorkItem?
    private var timer: Timer?
    private var destination: ClosedRange<Double>?

    init(chart: CardsGraphInternalView) { self.chart = chart }
    deinit { pending?.cancel(); timer?.invalidate() }

    func cancel() {
        pending?.cancel(); pending = nil
        timer?.invalidate(); timer = nil
        destination = nil
    }

    func clear() {
        cancel()
        exact = nil; drawn = nil; interacting = false
    }

    func setInteraction(_ active: Bool) {
        interacting = active
        if active { cancel() } else { fitWhenSettled() }
    }

    func update(exact: ClosedRange<Double>?, drawn: ClosedRange<Double>?, reset: Bool) {
        self.exact = exact
        self.drawn = drawn
        if reset {
            cancel()
            if let range = exact ?? drawn {
                chart?.setYAxisLimit(min: range.lowerBound, max: range.upperBound)
                chart?.notifyDataSetChanged()
            }
        } else { fitWhenSettled() }
    }

    private func fitWhenSettled() {
        guard let chart, !interacting, !chart.isGraphInteracting, chart.viewPortHandler.scaleY <= 1.001 else {
            cancel(); return
        }
        let current = chart.leftAxis.axisMinimum...chart.leftAxis.axisMaximum
        let target: ClosedRange<Double>
        if let exact {
            target = (exact.lowerBound - 1)...(exact.upperBound + 1)
        } else if let drawn {
            // Incomplete statistics may expand for new peaks, but must not shrink
            // to the sampled line and then snap back when exact totals return.
            target = min(current.lowerBound, drawn.lowerBound - 1)...max(current.upperBound, drawn.upperBound + 1)
        } else { cancel(); return }
        if target == destination { return }
        let span = current.upperBound - current.lowerBound
        if let raw = exact ?? drawn, span > 0,
           abs(target.lowerBound - current.lowerBound) <= span * 0.05,
           abs(target.upperBound - current.upperBound) <= span * 0.05,
           raw.lowerBound >= current.lowerBound, raw.upperBound <= current.upperBound {
            cancel(); return
        }
        cancel()
        destination = target
        let work = DispatchWorkItem { [weak self] in self?.animate(to: target) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func animate(to target: ClosedRange<Double>) {
        pending = nil
        guard let chart, chart.window != nil, !interacting,
              !chart.isGraphInteracting, chart.viewPortHandler.scaleY <= 1.001 else { cancel(); return }
        let start = chart.leftAxis.axisMinimum...chart.leftAxis.axisMaximum
        if UIAccessibility.isReduceMotionEnabled { apply(target); return }
        let began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, let chart = self.chart, chart.window != nil, !self.interacting,
                  !chart.isGraphInteracting, chart.viewPortHandler.scaleY <= 1.001,
                  (chart.data?.entryCount ?? 0) > 0 else { timer.invalidate(); self?.cancel(); return }
            let progress = min(1, (CACurrentMediaTime() - began) / 0.22)
            let eased = 1 - (1 - progress) * (1 - progress)
            let minimum = start.lowerBound + (target.lowerBound - start.lowerBound) * eased
            let maximum = start.upperBound + (target.upperBound - start.upperBound) * eased
            self.apply(minimum...maximum)
            if progress >= 1 { timer.invalidate(); self.timer = nil }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func apply(_ range: ClosedRange<Double>) {
        guard let chart else { return }
        chart.leftAxis.axisMinimum = range.lowerBound
        chart.leftAxis.axisMaximum = range.upperBound
        chart.notifyDataSetChanged()
        chart.setNeedsDisplay()
    }
}
