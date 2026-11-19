import DGCharts
import UIKit

/// Separate cached islands must retain the fork's small gap dot and vertical stem.
/// The fork's fill loop starts at the second entry, so an isolated one-entry
/// dataset needs that same decoration explicitly. Whole-chart singleton styling is unchanged.
final class HistoryLineChartRenderer: RuuviRawLineChartRenderer {
    override func drawDataSet(context: CGContext, dataSet: LineChartDataSetProtocol) {
        super.drawDataSet(context: context, dataSet: dataSet)
        guard let provider = dataProvider, (provider.lineData?.dataSetCount ?? 0) > 1,
              dataSet.entryCount == 1, dataSet.isDrawFilledEnabled, dataSet.showGapBetweenPoints,
              !dataSet.hasAlertRange,
              let entry = dataSet.entryForIndex(0),
              let baseline = dataSet.fillFormatter?.getFillLinePosition(dataSet: dataSet, dataProvider: provider)
        else { return }
        let transform = provider.getTransformer(forAxis: dataSet.axisDependency).valueToPixelMatrix
        let bottom = CGPoint(x: entry.x, y: Double(baseline)).applying(transform)
        let top = CGPoint(x: entry.x, y: entry.y * animator.phaseY).applying(transform)
        guard bottom.x.isFinite, bottom.y.isFinite, top.x.isFinite, top.y.isFinite else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineDash(phase: 0, lengths: [])
        context.setLineWidth(dataSet.gapLineWidth)
        context.setStrokeColor(dataSet.fillColor.withAlphaComponent(dataSet.fillAlpha).cgColor)
        context.strokeLineSegments(between: [bottom, top])
        context.setFillColor(dataSet.color(atIndex: 0).cgColor)
        let radius = dataSet.gapCircleRadius
        context.fillEllipse(in: CGRect(x: top.x - radius, y: top.y - radius, width: radius * 2, height: radius * 2))
    }
}
