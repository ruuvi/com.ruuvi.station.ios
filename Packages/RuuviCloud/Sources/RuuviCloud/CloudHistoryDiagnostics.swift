import Foundation

/// A bounded, in-memory QA report. Disabled unless the Debug/Alpha app enables it.
/// Only typed diagnostics enter the report: never URLs, tokens, names or readings.
public final class CloudHistoryDiagnostics {
    public static let shared = CloudHistoryDiagnostics()
    public enum GraphEvent: String {
        case openedRolling, openedCustom, overview, detail, refresh, prefetch, completed, stopped, failed
    }
    public struct Request {
        let id: Int
        let generation: UUID
        let started: TimeInterval
    }
    public enum Result {
        case page(readings: Int, bytes: Int)
        case failure(Error)
    }

    private let lock = NSLock()
    private let maximumEntries: Int
    private let maximumBytes: Int
    private var enabled = false
    private var generation = UUID()
    private var nextRequest = 0
    private var aliases: [String: Int] = [:]
    private var entries: [String] = []
    private var byteCount = 0
    private var dropped = 0

    init(maximumEntries: Int = 400, maximumBytes: Int = 256 * 1024) {
        self.maximumEntries = max(1, maximumEntries)
        self.maximumBytes = max(1024, maximumBytes)
    }

    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    public func setEnabled(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard enabled != value else { return }
        enabled = value
        generation = UUID() // Ignore completions from a previous recording session.
        append(value ? "Recording started" : "Recording paused")
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        generation = UUID()
        entries.removeAll()
        aliases.removeAll()
        byteCount = 0
        dropped = 0
    }

    public func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        let state = enabled ? "on" : "paused"
        return "History Diagnostics\nRecording: \(state); older entries dropped: \(dropped)\n"
            + "In-memory events since launch/clear. Times are UTC; ranges are Unix seconds.\n"
            + "Sensor labels are anonymous within this report. Unknown server text is omitted.\n"
            + Self.calendarContext + "\n\n" + entries.joined(separator: "\n")
    }

    public func graph(_ event: GraphEvent, query: CloudGraphQuery, progress: CloudHistoryProgress? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return }
        var line = "graph=\(event.rawValue) \(alias(query.sensors.first ?? ""))"
            + " since=\(query.since) until=\(query.until) span_s=\(query.until - query.since)"
        if let progress {
            line += " pages=\(progress.networkPages) cached_pages=\(progress.cachedPages)"
                + " readings=\(progress.readings) complete=\(progress.complete)"
        }
        append(line)
    }

    public func begin(_ query: CloudHistoryPageQuery, wire: CloudHistoryPageQuery, baseURL: URL) -> Request? {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return nil }
        nextRequest += 1
        let request = Request(id: nextRequest, generation: generation, started: ProcessInfo.processInfo.systemUptime)
        let host = baseURL.host?.lowercased() ?? ""
        let server: String
        switch host {
        case "testnet.ruuvi.com": server = "test"
        case "network.ruuvi.com", "api.ruuvi.com": server = "production"
        default: server = "other"
        }
        append("request=\(request.id) GET /get server=\(server) \(alias(query.sensor))"
            + " since=\(wire.since) until=\(wire.until) mode=\(wire.mode.rawValue) limit=1500 sort=desc"
            + " requested_since=\(query.since) requested_until=\(query.until) " + Self.calendarContext)
        return request
    }

    public func finish(_ request: Request?, response: HTTPURLResponse?, errorBody: Data?, result: Result) {
        guard let request else { return }
        lock.lock()
        defer { lock.unlock() }
        guard enabled, request.generation == generation else { return }
        let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - request.started) * 1000)
        var line = "request=\(request.id) elapsed_ms=\(elapsed)"
        if let response {
            line += " http=\(response.statusCode)"
            if let date = Self.httpDate(response.value(forHTTPHeaderField: "Date")) {
                line += " server_epoch=\(Int64(date.timeIntervalSince1970))"
                    + " device_minus_server_s=\(Int(Date().timeIntervalSince(date)))"
            }
            if let id = response.value(forHTTPHeaderField: "x-amzn-requestid"), let uuid = UUID(uuidString: id) {
                line += " aws_request_id=\(uuid.uuidString)"
            }
        }
        switch result {
        case .page(let readings, let bytes): line += " result=success readings=\(readings) bytes=\(bytes)"
        case .failure(let error):
            line += " result=\(Self.failureCode(error))"
            if let errorBody { line += " " + HistoryDiagnosticServerError.describe(errorBody) }
        }
        append(line)
    }

    private static func failureCode(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let error = error as? URLError { return "url_error(\(error.code.rawValue))" }
        if let error = error as? CloudGraphError {
            switch error {
            case .http(let status, _): return "http_error(\(status))"
            case .invalid: return "invalid_response"
            case .unauthorized: return "unauthorized"
            case .unavailable: return "unavailable"
            }
        }
        return "other_error" // Error descriptions/userInfo can contain a URL or credentials.
    }

    private func alias(_ sensor: String) -> String {
        if let id = aliases[sensor] { return "Sensor \(id)" }
        guard aliases.count < 256 else { return "Sensor (alias limit)" }
        let id = aliases.count + 1
        aliases[sensor] = id
        return "Sensor \(id)"
    }

    private func append(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = timestamp + " " + String(message.prefix(1600))
        entries.append(line)
        byteCount += line.utf8.count
        while entries.count > maximumEntries || byteCount > maximumBytes {
            byteCount -= entries.removeFirst().utf8.count
            dropped += 1
        }
    }

    private static var calendarContext: String {
        "calendar=\(Calendar.current.identifier) locale=\(Locale.current.identifier)"
            + " timezone=\(TimeZone.current.identifier) utc_offset_s=\(TimeZone.current.secondsFromGMT())"
    }

    static func httpDate(_ value: String?) -> Date? {
        guard let value, value.count <= 64 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }
}
