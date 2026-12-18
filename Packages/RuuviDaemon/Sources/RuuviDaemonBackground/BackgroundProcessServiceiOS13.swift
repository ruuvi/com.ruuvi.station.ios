import BackgroundTasks
import Foundation
import Future

@available(iOS 13, *)
public final class BackgroundProcessServiceiOS13: BackgroundProcessService {
    private let dataPruningOperationsManager: DataPruningOperationsManager
    private var lastForegroundPrune = Date.distantPast
    private let foregroundQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private let dataPruning = "com.ruuvi.station.BackgroundProcessServiceiOS13.dataPruning"

    public init(dataPruningOperationsManager: DataPruningOperationsManager) {
        self.dataPruningOperationsManager = dataPruningOperationsManager
    }

    public func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: dataPruning, using: nil) { task in
            if let bgTask = task as? BGProcessingTask {
                self.handleDataPruning(task: bgTask)
            } else {
                fatalError()
            }
        }
    }

    public func schedule() {
        let request = BGProcessingTaskRequest(identifier: dataPruning)
        request.requiresExternalPower = false
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = Date().addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Main-thread lifecycle hook: background scheduling is not guaranteed to run promptly.
    public func pruneIfNeeded() {
        guard Date().timeIntervalSince(lastForegroundPrune) >= 3600,
              foregroundQueue.operationCount == 0 else { return }
        lastForegroundPrune = Date()
        dataPruningOperationsManager.ruuviTagPruningOperations().on(success: { [self] operations in
            foregroundQueue.addOperations(operations, waitUntilFinished: false)
        }, failure: { [weak self] _ in
            DispatchQueue.main.async { self?.lastForegroundPrune = .distantPast }
        })
    }

    private func handleDataPruning(task: BGProcessingTask) {
        schedule()

        let ruuviTags = dataPruningOperationsManager.ruuviTagPruningOperations()
        ruuviTags.on(success: { ruuviTagOperations in
            let operations = ruuviTagOperations
            if operations.count > 0 {
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let completion = PruningCompletion(count: operations.count) { success in
                    task.setTaskCompleted(success: success)
                }
                for operation in operations {
                    operation.completionBlock = { [weak operation] in
                        completion.finished(cancelled: operation?.isCancelled ?? true)
                    }
                }
                task.expirationHandler = { queue.cancelAllOperations() }
                queue.addOperations(operations, waitUntilFinished: false)
            } else {
                task.setTaskCompleted(success: true)
            }
        }, failure: { _ in
            task.setTaskCompleted(success: false)
        })
    }
}
