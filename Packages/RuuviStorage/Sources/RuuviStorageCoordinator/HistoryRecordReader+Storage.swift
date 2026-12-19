import Foundation
import RuuviOntology

extension RuuviStorageCoordinator: HistoryRecordReader {
    func historyPage(_ id: String, from: Date, to: Date, before: HistoryRecordCursor?, limit: Int) async throws -> HistoryRecordPage {
        guard let reader = historyRecordReader else { throw URLError(.unsupportedURL) }
        return try await reader.historyPage(id, from: from, to: to, before: before, limit: limit)
    }
}

extension RuuviStorageCoordinator: HistoryPruningAuthorization {
    func authorizeHistoryPruning(_ id: String, before cutoff: Date,
                                 mutation: () throws -> Void) throws -> Bool {
        guard let authorizer = historyPruningAuthorization else { return false }
        return try authorizer.authorizeHistoryPruning(id, before: cutoff, mutation: mutation)
    }
}

extension RuuviStorageCoordinator: HistoryRecordPruner {
    func pruneHistory(_ id: String, before: Date, cancelled: @escaping () -> Bool) async throws {
        guard let pruner = historyRecordPruner else { return }
        try await pruner.pruneHistory(id, before: before, cancelled: cancelled)
    }
}
