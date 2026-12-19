import Foundation

public protocol BackgroundProcessService {
    func register()
    func schedule()
    func pruneIfNeeded()
}

public extension BackgroundProcessService {
    func pruneIfNeeded() {
        // Services without foreground pruning ignore this hook; BackgroundProcessServiceiOS13 implements it.
    }
}
