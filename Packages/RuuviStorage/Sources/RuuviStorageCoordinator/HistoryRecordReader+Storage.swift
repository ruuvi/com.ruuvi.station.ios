import Foundation
import RuuviOntology

extension RuuviStorageCoordinator: HistoryRecordReader {
    func historyPage(_ id: String, from: Date, to: Date, before: HistoryRecordCursor?, limit: Int) async throws -> HistoryRecordPage {
        guard let reader = historyRecordReader else { throw URLError(.unsupportedURL) }
        return try await reader.historyPage(id, from: from, to: to, before: before, limit: limit)
    }
}
