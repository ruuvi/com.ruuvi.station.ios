import Foundation
import Future
import RuuviLocal
import RuuviPool
import RuuviStorage

public final class DataPruningOperationsManager {
    private let settings: RuuviLocalSettings
    private let ruuviStorage: RuuviStorage
    private let ruuviPool: RuuviPool

    public init(
        settings: RuuviLocalSettings,
        ruuviStorage: RuuviStorage,
        ruuviPool: RuuviPool
    ) {
        self.settings = settings
        self.ruuviStorage = ruuviStorage
        self.ruuviPool = ruuviPool
    }

    public func ruuviTagPruningOperations() -> Future<[Operation], RuuviDaemonError> {
        let promise = Promise<[Operation], RuuviDaemonError>()
        ruuviStorage.readAll().on(success: { [weak self] sensors in
            guard let self else { promise.succeed(value: []); return }
            let operations = sensors.map {
                RuuviTagDataPruningOperation(id: $0.id, ruuviPool: self.ruuviPool, storage: self.ruuviStorage)
            }
            promise.succeed(value: operations)
        }, failure: { error in
            promise.fail(error: .ruuviStorage(error))
        })
        return promise.future
    }
}
