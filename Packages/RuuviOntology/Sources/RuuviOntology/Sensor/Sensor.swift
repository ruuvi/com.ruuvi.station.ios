import Foundation

public protocol StringIdentifieable {
    var id: String { get }
}

public protocol BackgroundScanable {
    var serviceUUID: String? { get }
}

public protocol Connectable {
    var isConnectable: Bool { get }
}

public protocol Nameable {
    var name: String { get }
}

public protocol Versionable {
    var version: Int { get }
    var firmwareVersion: String? { get }
}

public protocol Locateable {
    var loc: Location? { get }
}

public protocol Claimable {
    var isClaimed: Bool { get }
    var isOwner: Bool { get }
    var owner: String? { get }
    var isCloudSensor: Bool? { get }
    var ownersPlan: String? { get }
    var lastUpdated: Date? { get }
}

public protocol Sensor: StringIdentifieable {}

public protocol HasRemotePicture {
    var picture: URL? { get }
}

public protocol Calibratable {
    var offsetTemperature: Double? { get } // in degrees
    var offsetHumidity: Double? { get } // in fraction of one
    var offsetPressure: Double? { get } // in hPa
}

public protocol CloudSensor: Sensor,
                             Nameable,
                             Claimable,
                             HasRemotePicture,
                             Calibratable,
                             Shareable,
                             HistoryFetchable,
                             BackgroundScanable {}

public protocol Shareable {
    var canShare: Bool { get }
    var sharedTo: [String] { get } // emails
    var sharedToPending: [String] { get } // emails
}

public protocol HistoryFetchable {
    var maxHistoryDays: Int? { get }
}

public protocol ShareableSensor: Sensor, Shareable {}

/// Storage retention is separate from the selected graph range. Unknown cloud plans authorize no deletion.
public enum SensorHistoryRetention {
    public static let localDays = 10
    public static func days(isCloud: Bool, maxHistoryDays: Int?) -> Int? {
        guard isCloud else { return localDays }
        guard let days = maxHistoryDays, days >= 0 else { return nil }
        return days == 0 ? localDays : days
    }
    public static func cutoff(isCloud: Bool, maxHistoryDays: Int?, now: Date = Date()) -> Date? {
        days(isCloud: isCloud, maxHistoryDays: maxHistoryDays).map {
            now.addingTimeInterval(-TimeInterval($0) * 86_400)
        }
    }
}
