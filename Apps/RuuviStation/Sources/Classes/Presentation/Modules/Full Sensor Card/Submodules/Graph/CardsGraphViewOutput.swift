import Foundation

protocol CardsGraphViewOutput: AnyObject {
    func viewDidChangeGraphViewport(_ range: ClosedRange<Double>)
    func viewDidChangeGraphInteraction(active: Bool)
    func viewDidLoad()
    func viewWillAppear()
    func viewDidTransition()
    func viewDidStartScrolling()
    func viewDidEndScrolling()
    func viewDidTriggerSync(for snapshot: RuuviTagCardSnapshot?)
    func viewDidStartSync(for snapshot: RuuviTagCardSnapshot?)
    func viewDidTriggerDoNotShowSyncDialog()
    func viewDidAskGraphLongPressTutorialDialog()
    func viewDidTriggerDoNotShowGraphLongPressTutorialDialog()
    func viewDidTriggerStopSync(for snapshot: RuuviTagCardSnapshot?)
    func viewDidTriggerClear(for snapshot: RuuviTagCardSnapshot?)
    func viewDidConfirmToClear(for snapshot: RuuviTagCardSnapshot?)
    func viewDidConfirmAbortSync(source: GraphHistoryAbortSyncSource)
    func viewDidTapOnExportCSV()
    func viewDidTapOnExportXLSX()
    func viewDidSelectChartHistoryLength(hours: Int)
    func viewDidSelectCustomHistory(from: Date, through: Date)
    func viewDidSelectAllChartHistory()
    func viewDidSelectLongerHistory()
    func viewDidSelectTriggerChartStat(show: Bool)
    func viewDidSelectChartsPerScreen(_ count: Int)
}

extension CardsGraphViewOutput {
    func viewDidSelectCustomHistory(from _: Date, through _: Date) {
        // Outputs without custom history ignore this event; the graph presenter handles it.
    }
    func viewDidChangeGraphViewport(_ _: ClosedRange<Double>) {
        // Outputs without viewport loading need no action; the graph presenter handles it.
    }
    func viewDidChangeGraphInteraction(active _: Bool) {
        // Outputs without deferred graph updates need no action; the graph presenter handles it.
    }
}
