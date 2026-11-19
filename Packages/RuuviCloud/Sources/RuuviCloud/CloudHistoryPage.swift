import Foundation

/// Raw history uses the existing GET endpoint. Separate modes prevent mixed-table
/// pagination from advancing past unread historical rows.
public struct CloudHistoryPageQuery: Sendable {
    public enum Mode: String, Codable, Sendable { case sparse, dense }
    public static let pageSize = 1500
    public let sensor: String
    public let since: Int64
    public let until: Int64
    public let mode: Mode

    public init(sensor: String, since: Int64, until: Int64, mode: Mode) throws {
        let sensor = sensor.uppercased()
        guard sensor.range(of: "^[0-9A-F]{2}(:[0-9A-F]{2}){5}$", options: .regularExpression) != nil,
              since >= 0, until >= since, until <= 253_402_300_799,
              until - since <= 1096 * 86400 else { throw CloudGraphError.invalid("Invalid history range.") }
        self.sensor = sensor
        self.since = since
        self.until = until
        self.mode = mode
    }

    public func validate(_ page: CloudHistoryPage) throws {
        guard page.sensor == sensor, page.measurements.count <= Self.pageSize else {
            throw CloudGraphError.invalid("Invalid history page.")
        }
        var previous = until + 1
        for row in page.measurements {
            guard row.timestamp >= since, row.timestamp <= until, row.timestamp < previous,
                  row.data.count <= 2048, !row.data.isEmpty,
                  row.data.count.isMultiple(of: 2), row.data.allSatisfy({ $0.isHexDigit }),
                  row.rssi.map({ (-128...127).contains($0) }) ?? true else {
                throw CloudGraphError.invalid("Invalid history reading.")
            }
            previous = row.timestamp
        }
    }
}

public struct CloudHistoryPage: Codable, Sendable {
    public struct Reading: Codable, Sendable {
        public let timestamp: Int64
        public let data: String
        public let rssi: Int?
        public init(timestamp: Int64, data: String, rssi: Int?) {
            self.timestamp = timestamp; self.data = data; self.rssi = rssi
        }
    }
    public let sensor: String
    public let measurements: [Reading]
    public init(sensor: String, measurements: [Reading]) {
        self.sensor = sensor; self.measurements = measurements
    }
}
