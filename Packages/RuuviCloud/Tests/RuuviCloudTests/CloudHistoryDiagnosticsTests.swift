@testable import RuuviCloud
import XCTest

final class CloudHistoryDiagnosticsTests: XCTestCase {
    private let sensor = "AA:BB:CC:DD:EE:FF"

    func testDisabledByDefaultAndClearingDiscardsInflightRequests() throws {
        let log = CloudHistoryDiagnostics()
        let query = try request()
        let base = URL(string: "https://testnet.ruuvi.com")!
        XCTAssertNil(log.begin(query, wire: query, baseURL: base))
        log.setEnabled(true)
        let trace = try XCTUnwrap(log.begin(query, wire: query, baseURL: base))
        log.clear()
        log.finish(trace, response: nil, errorBody: nil, result: .failure(URLError(.timedOut)))
        XCTAssertFalse(log.text().contains("request="))
        log.setEnabled(false)
        XCTAssertNil(log.begin(query, wire: query, baseURL: base))
    }

    func testServerErrorAndClockAreUsefulWithoutPrivateContent() throws {
        let log = CloudHistoryDiagnostics()
        log.setEnabled(true)
        let query = try request()
        let trace = log.begin(query, wire: query, baseURL: URL(string: "https://testnet.ruuvi.com/private-secret")!)
        let response = HTTPURLResponse(url: URL(string: "https://example.invalid/get?secret=private-token")!,
            statusCode: 400, httpVersion: nil, headerFields: [
                "Date": "Thu, 01 Jan 1970 00:01:00 GMT",
                "x-amzn-requestid": "01234567-89AB-CDEF-0123-456789ABCDEF",
                "Authorization": "private-token", "Set-Cookie": "private-cookie",
            ])!
        let body = try JSONSerialization.data(withJSONObject: [
            "code": "ER_INVALID_ARGUMENT", "sub_code": "ER_INVALID_TIME_RANGE",
            "error": "`since` is after `until` or in the future.",
            "sensor": sensor, "email": "private@example.invalid", "measurements": ["private-reading"],
        ])
        log.finish(trace, response: response, errorBody: body, result: .failure(CloudGraphError.http(
            status: 400, retryAfter: nil)))
        let text = log.text()
        for wanted in ["Sensor 1", "GET /get server=test", "since=100 until=200", "mode=sparse", "http=400",
                       "ER_INVALID_ARGUMENT", "ER_INVALID_TIME_RANGE",
                       "error=`since` is after `until` or in the future.",
                       "server_epoch=60", "device_minus_server_s=", "aws_request_id=01234567", "elapsed_ms=",
        ] {
            XCTAssertTrue(text.contains(wanted), wanted)
        }
        for privateValue in [sensor, "private-token", "private-cookie", "private-secret", "private@example.invalid",
                             "private-reading", "Authorization", "Set-Cookie", "https://",
        ] {
            XCTAssertFalse(text.contains(privateValue), privateValue)
        }
    }

    func testUnrecognizedErrorFieldsCannotLeakSecrets() throws {
        let secret = "private@example.invalid token=secret AA:BB:CC:DD:EE:FF"
        let data = try JSONSerialization.data(withJSONObject: [
            "code": secret, "sub_code": secret, "error": secret, "message": secret,
        ])
        let description = HistoryDiagnosticServerError.describe(data)
        XCTAssertEqual(description, "code=unrecognized sub_code=unrecognized "
                       + "error=omitted_unrecognized message=omitted_unrecognized")
        XCTAssertEqual(HistoryDiagnosticServerError.describe(Data("<html>private-token</html>".utf8)),
                       "server_error_body=omitted")
        XCTAssertEqual(HistoryDiagnosticServerError.describe(Data(repeating: 65, count: 65537)),
                       "server_error_body=omitted")
    }

    func testCurrentCloudErrorAndGatewayMessageShapesAreRetained() throws {
        let cloud = Data(#"""
        {"result":"error","code":"ER_INVALID_ARGUMENT","sub_code":null,
         "error":"`since` is after `until` or in the future."}
        """#.utf8)
        XCTAssertEqual(HistoryDiagnosticServerError.describe(cloud),
                       "code=ER_INVALID_ARGUMENT error=`since` is after `until` or in the future.")
        let gateway = Data(#"{"message":"Endpoint request timed out"}"#.utf8)
        XCTAssertEqual(HistoryDiagnosticServerError.describe(gateway), "message=Endpoint request timed out")
    }

    func testNumericRangeErrorIsRetainedButInjectedTextIsOmitted() throws {
        let message = "Requested data from 1796000000 to 1796000000, since cannot be after until."
        for key in ["error", "message"] {
            let valid = try JSONSerialization.data(withJSONObject: [key: message])
            XCTAssertEqual(HistoryDiagnosticServerError.describe(valid), "\(key)=\(message)")
            let injected = try JSONSerialization.data(withJSONObject: [key: message + " token=private-secret"])
            XCTAssertEqual(HistoryDiagnosticServerError.describe(injected), "\(key)=omitted_unrecognized")
        }
    }

    func testWireBoundsAndRequestIdentityArePreservedWithoutSensorAddresses() throws {
        let log = CloudHistoryDiagnostics()
        log.setEnabled(true)
        let query = try CloudHistoryPageQuery(sensor: sensor, since: 150, until: 150, mode: .dense)
        let wire = try CloudHistoryPageQuery(sensor: sensor, since: 149, until: 150, mode: .dense)
        let first = log.begin(query, wire: wire, baseURL: URL(string: "https://network.ruuvi.com")!)
        let second = log.begin(query, wire: wire, baseURL: URL(string: "https://network.ruuvi.com")!)
        log.finish(second, response: nil, errorBody: nil, result: .failure(URLError(.timedOut)))
        log.finish(first, response: nil, errorBody: nil, result: .failure(CancellationError()))
        let text = log.text()
        XCTAssertTrue(text.contains("since=149 until=150 mode=dense"))
        XCTAssertTrue(text.contains("requested_since=150 requested_until=150"))
        XCTAssertTrue(text.contains("url_error(-1001)"))
        XCTAssertTrue(text.contains("result=cancelled"))
        XCTAssertEqual(text.components(separatedBy: "Sensor 1").count - 1, 2)
        XCTAssertFalse(text.contains(sensor))
    }

    func testCaptureIsBoundedEvenWithConcurrentRequests() throws {
        let log = CloudHistoryDiagnostics(maximumEntries: 20, maximumBytes: 4096)
        log.setEnabled(true)
        let query = try request()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            let trace = log.begin(query, wire: query, baseURL: URL(string: "https://example.invalid")!)
            log.finish(trace, response: nil, errorBody: nil, result: .page(readings: 1500, bytes: 300000))
        }
        let text = log.text()
        XCTAssertLessThanOrEqual(text.components(separatedBy: "\n").filter { $0.contains("request=") }.count, 20)
        XCTAssertLessThan(text.utf8.count, 5100)
        XCTAssertFalse(text.contains("older entries dropped: 0"))
    }

    func testGraphEventsIncludeCacheCoverageButNoMeasurements() throws {
        let log = CloudHistoryDiagnostics()
        log.setEnabled(true)
        let query = try CloudGraphQuery(sensors: [sensor], since: 100, until: 200, metrics: [.temperature])
        log.graph(.openedCustom, query: query)
        log.graph(.detail, query: query)
        let progress = CloudHistoryProgress(series: CloudHistorySummary(query: query).series, completedFraction: 1,
            complete: true, readings: 1500, networkPages: 1, cachedPages: 2, downloading: false)
        log.graph(.completed, query: query, progress: progress)
        let text = log.text()
        XCTAssertTrue(text.contains("graph=openedCustom Sensor 1 since=100 until=200"))
        XCTAssertTrue(text.contains("graph=detail"))
        XCTAssertTrue(text.contains("pages=1 cached_pages=2 readings=1500 complete=true"))
        XCTAssertFalse(text.contains(sensor))
    }

    private func request() throws -> CloudHistoryPageQuery {
        try CloudHistoryPageQuery(sensor: sensor, since: 100, until: 200, mode: .sparse)
    }
}
