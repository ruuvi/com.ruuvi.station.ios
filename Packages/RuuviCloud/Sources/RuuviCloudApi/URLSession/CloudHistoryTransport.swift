import Foundation
import RuuviCloud

@available(iOS 15.0, macOS 12.0, *)
enum CloudHistoryTransport {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 35
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()
    private struct Envelope: Decodable { let result: String; let data: CloudHistoryPage }

    static func retryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value else { return nil }
        if let seconds = TimeInterval(value), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    static func load(_ query: CloudHistoryPageQuery, baseURL: URL, authorization: String,
                     session: URLSession? = nil) async throws -> CloudHistoryPage {
        // The legacy backend rejects equal since/until. Widen a single-second
        // cache hole for transport, validate that reply, then retain only the requested second.
        let wireQuery = query.since == query.until
            ? try CloudHistoryPageQuery(sensor: query.sensor, since: max(0, query.since - 1),
                                        until: max(1, query.until), mode: query.mode) : query
        var url = URLComponents(url: baseURL.appendingPathComponent("get"), resolvingAgainstBaseURL: false)!
        url.queryItems = ["sensor": query.sensor, "since": String(wireQuery.since), "until": String(wireQuery.until),
                          "limit": String(CloudHistoryPageQuery.pageSize), "sort": "desc", "mode": query.mode.rawValue,
        ]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let diagnostics = CloudHistoryDiagnostics.shared
        let trace = diagnostics.begin(query, wire: wireQuery, baseURL: baseURL)
        var httpResponse: HTTPURLResponse?
        var errorBody: Data?
        var outcome: CloudHistoryDiagnostics.Result = .failure(CancellationError())
        defer { diagnostics.finish(trace, response: httpResponse, errorBody: errorBody, result: outcome) }
        do {
            let (data, response) = try await (session ?? Self.session).data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                throw CloudGraphError.invalid("Missing HTTP response.")
            }
            httpResponse = http
            guard http.statusCode == 200 else {
                if trace != nil { errorBody = data }
                throw CloudGraphError.http(status: http.statusCode,
                    retryAfter: retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
            }
            guard data.count <= 4 * 1024 * 1024 else {
                throw CloudGraphError.invalid("History page exceeds byte limit.")
            }
            let envelope: Envelope
            do {
                envelope = try JSONDecoder().decode(Envelope.self, from: data)
            } catch {
                throw CloudGraphError.invalid("Malformed history page.")
            }
            guard envelope.result == "success" else { throw CloudGraphError.invalid("Unsuccessful history page.") }
            try wireQuery.validate(envelope.data)
            let page = CloudHistoryPage(sensor: envelope.data.sensor, measurements: envelope.data.measurements.filter {
                $0.timestamp >= query.since && $0.timestamp <= query.until
            })
            try query.validate(page)
            outcome = .page(readings: page.measurements.count, bytes: data.count)
            return page
        } catch {
            outcome = .failure(error)
            throw error
        }
    }
}
