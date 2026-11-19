import Foundation

public struct HistoryRecordCursor: Codable {
    public let date: Date
    public let rowID: Int64
    public init(date: Date, rowID: Int64) { self.date = date; self.rowID = rowID }
}

public struct HistoryRecordPage {
    public let records: [AnyRuuviTagSensorRecord]
    public let next: HistoryRecordCursor?
    public init(records: [AnyRuuviTagSensorRecord], next: HistoryRecordCursor?) {
        self.records = records; self.next = next
    }
}

/// Bounded local history, newest first. The row ID breaks equal-date ties.
public protocol HistoryRecordReader {
    func historyPage(_ id: String, from: Date, to: Date, before: HistoryRecordCursor?, limit: Int) async throws -> HistoryRecordPage
}
