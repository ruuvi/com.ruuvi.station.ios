import Foundation

public protocol BackgroundProcessService {
    func register()
    func schedule()
    func pruneIfNeeded()
}

public extension BackgroundProcessService {
    func pruneIfNeeded() {}
}
