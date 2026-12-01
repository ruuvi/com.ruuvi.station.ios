@testable import station
import XCTest

final class DeviceClockCheckTests: XCTestCase {
    func testOfflineRequestDoesNotConfirmClockSkew() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let isClockSkewed = await DeviceClockCheck.isClockSkewed(session: session)

        XCTAssertFalse(isClockSkewed)
    }

    func testFutureReadingDisplaysItsRecordedDateAndTime() {
        let readingDate = Date().addingTimeInterval(3600)

        XCTAssertEqual(readingDate.ruuviAgo(), AppDateFormatter.shared.ruuviAgoString(from: readingDate))
    }
}

private final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
