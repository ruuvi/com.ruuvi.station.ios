import Foundation
import RuuviCloud
import RuuviOntology
import RuuviStorage

class RuuviTagDataPruningOperation: AsyncOperation {
    typealias Work = (@escaping () -> Bool) async throws -> Void
    private let work: Work
    private let taskLock = NSLock()
    private var pruningTask: Task<Void, Never>?

    init(work: @escaping Work) { self.work = work }

    convenience init(id: String, storage: RuuviStorage) {
        self.init { cancelled in
            try await Self.prune(id: id, storage: storage, cancelled: cancelled)
        }
    }

    override func main() {
        taskLock.lock()
        defer { taskLock.unlock() }
        guard !isCancelled else { state = .finished; return }
        pruningTask = Task { await run() }
    }

    override func cancel() {
        super.cancel()
        taskLock.lock()
        pruningTask?.cancel()
        taskLock.unlock()
    }

    private func run() async {
        defer { finish() }
        do {
            try Task.checkCancellation()
            try await work { [self] in isCancelled }
        } catch {
            // Cleanup is best effort; cancelled or failed batches retry next run.
        }
    }

    private func finish() {
        taskLock.lock()
        pruningTask = nil
        taskLock.unlock()
        state = .finished
    }

    static func pruneStores(archive: () async throws -> Void, records: () async throws -> Void) async throws {
        do { try await archive() }
        catch is CancellationError { throw CancellationError() }
        catch { /* A damaged archive must not block independent SQLite retention. */ }
        try Task.checkCancellation()
        try await records()
    }

    private static func prune(id: String, storage: RuuviStorage, cancelled: @escaping () -> Bool) async throws {
        // Resolve the plan when this operation actually runs, not when queued.
        let sensor: AnyRuuviTagSensor = try await withCheckedThrowingContinuation { continuation in
            storage.readOne(id).on(
                success: { continuation.resume(returning: $0) },
                failure: { continuation.resume(throwing: $0) })
        }
        try Task.checkCancellation()
        guard
            let cutoff = SensorHistoryRetention.cutoff(
                isCloud: sensor.isCloud, maxHistoryDays: sensor.maxHistoryDays
            )
        else { return }
        try await pruneStores(archive: {
            if #available(iOS 15.0, macOS 12.0, *) {
                try await CloudHistoryPageCache.shared.prune(sensor: id, before: Int64(cutoff.timeIntervalSince1970)) {
                    mutation in
                    guard !cancelled(), let authorizer = storage as? HistoryPruningAuthorization else { return false }
                    return try authorizer.authorizeHistoryPruning(id, before: cutoff, mutation: mutation)
                }
            }
        }, records: {
            try await (storage as? HistoryRecordPruner)?.pruneHistory(id, before: cutoff, cancelled: cancelled)
        })
    }
}

/// Queued operations may cancel before the active operation has stopped.
final class PruningCompletion {
    private let lock = NSLock()
    private var remaining: Int
    private var succeeded = true
    private let completion: (Bool) -> Void

    init(count: Int, completion: @escaping (Bool) -> Void) {
        remaining = count
        self.completion = completion
    }

    func finished(cancelled: Bool) {
        lock.lock()
        succeeded = succeeded && !cancelled
        remaining -= 1
        let result = remaining == 0 ? succeeded : nil
        lock.unlock()
        if let result { completion(result) }
    }
}
