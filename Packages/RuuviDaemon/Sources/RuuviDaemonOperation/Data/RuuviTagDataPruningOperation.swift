import Foundation
import RuuviCloud
import RuuviOntology
import RuuviPool
import RuuviStorage

class RuuviTagDataPruningOperation: AsyncOperation {
    private let id: String
    private let ruuviPool: RuuviPool
    private let storage: RuuviStorage

    init(id: String, ruuviPool: RuuviPool, storage: RuuviStorage) {
        self.id = id
        self.ruuviPool = ruuviPool
        self.storage = storage
    }

    override func main() {
        guard !isCancelled else { state = .finished; return }
        // Resolve the current sensor/owner plan when the queued operation actually runs.
        storage.readOne(id).on(success: { [self] sensor in
            guard !isCancelled, let cutoff = SensorHistoryRetention.cutoff(
                isCloud: sensor.isCloud, maxHistoryDays: sensor.maxHistoryDays
            ) else { state = .finished; return }
            if #available(iOS 15.0, macOS 12.0, *) {
                Task {
                    try? await CloudHistoryPageCache.shared.prune(
                        sensor: id, before: Int64(cutoff.timeIntervalSince1970)
                    ) { [self] mutation in
                        guard !isCancelled,
                              let authorizer = storage as? HistoryPruningAuthorization else { return false }
                        return try authorizer.authorizeHistoryPruning(id, before: cutoff, mutation: mutation)
                    }
                    deleteRecords(before: cutoff)
                }
            } else { deleteRecords(before: cutoff) }
        }, failure: { [self] _ in state = .finished })
    }

    private func deleteRecords(before cutoff: Date) {
        guard !isCancelled else { state = .finished; return }
        ruuviPool.deleteAllRecords(id, before: cutoff).on(completion: { [self] in state = .finished })
    }
}
