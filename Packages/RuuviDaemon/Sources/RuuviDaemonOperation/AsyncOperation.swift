import Foundation

class AsyncOperation: Operation {
    enum State: String {
        case ready, executing, finished

        fileprivate var keyPath: String {
            "is" + rawValue.capitalized
        }
    }

    private let stateLock = NSRecursiveLock()
    private var storedState = State.ready

    var state: State {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storedState
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            let oldValue = storedState
            guard oldValue != newValue else { return }
            willChangeValue(forKey: newValue.keyPath)
            willChangeValue(forKey: oldValue.keyPath)
            storedState = newValue
            didChangeValue(forKey: oldValue.keyPath)
            didChangeValue(forKey: newValue.keyPath)
        }
    }

    private func beginExecution() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard state == .ready else { return false }
        guard !isCancelled else {
            state = .finished
            return false
        }
        state = .executing
        // KVO observers can cancel reentrantly during the state transition.
        guard !isCancelled else {
            state = .finished
            return false
        }
        return true
    }
}

extension AsyncOperation {
    override var isReady: Bool {
        super.isReady && state == .ready
    }

    override var isExecuting: Bool {
        state == .executing
    }

    override var isFinished: Bool {
        state == .finished
    }

    override var isAsynchronous: Bool {
        true
    }

    override func start() {
        guard beginExecution() else { return }
        // Do not hold the state lock while calling subclass code.
        main()
    }

    override func cancel() {
        stateLock.lock()
        defer { stateLock.unlock() }
        super.cancel()
        // Executing subclasses finish only after their work has stopped.
        if state == .ready { state = .finished }
    }
}
