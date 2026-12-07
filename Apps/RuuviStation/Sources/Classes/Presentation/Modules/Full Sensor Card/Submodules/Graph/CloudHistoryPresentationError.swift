import Foundation
import RuuviCloud

/// Adds only a numeric diagnostic in development builds, never request URLs or payloads.
struct CloudHistoryPresentationError: LocalizedError {
    private let underlying: Error

    init(_ error: Error) {
        underlying = error
    }

    var errorDescription: String? {
        let message = underlying.localizedDescription
        #if DEBUG || ALPHA
        if let graphError = underlying as? CloudGraphError,
           case let .http(status, _) = graphError {
            return "\(message) (HTTP \(status))"
        }
        if let networkError = underlying as? URLError {
            return "\(message) (NSURLErrorDomain \(networkError.code.rawValue))"
        }
        #endif
        return message
    }

    var failureReason: String? {
        (underlying as? LocalizedError)?.failureReason
    }
}
