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

/// Runs a short archive mutation only while the current sensor plan permits its
/// cutoff. Implementations serialize this check/mutation with sensor plan writes.
/// Page preparation must happen before entering the mutation; it must not await.
public protocol HistoryPruningAuthorization {
    func authorizeHistoryPruning(_ id: String, before cutoff: Date,
                                 mutation: () throws -> Void) throws -> Bool
}

/// Bounded local history, newest first. The row ID breaks equal-date ties.
public protocol HistoryRecordReader {
    func historyPage(_ id: String, from: Date, to: Date, before: HistoryRecordCursor?, limit: Int) async throws -> HistoryRecordPage
}

/// Cancellation is checked between bounded database transactions. Returning means
/// the active batch has stopped, so an Operation can safely report completion.
public protocol HistoryRecordPruner {
    func pruneHistory(_ id: String, before: Date, cancelled: @escaping () -> Bool) async throws
}
