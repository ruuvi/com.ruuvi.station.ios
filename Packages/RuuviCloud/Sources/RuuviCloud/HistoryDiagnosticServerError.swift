import Foundation

/// Fixed current-cloud contract strings only. A server may echo arbitrary input,
/// so redacting a few known patterns from a raw body is not sufficient.
enum HistoryDiagnosticServerError {
    private static let codes: Set<String> = [
        "ER_FORBIDDEN", "ER_UNAUTHORIZED", "ER_INTERNAL",
        "ER_INVALID_FORMAT", "ER_NOT_FOUND", "ER_USER_NOT_FOUND",
        "ER_SENSOR_NOT_FOUND", "ER_TOKEN_EXPIRED", "ER_THROTTLED",
        "ER_GATEWAY_NOT_FOUND", "ER_GATEWAY_ALREADY_WHITELISTED", "ER_GATEWAY_STATUS_REPORT_FAILED",
        "ER_CONFLICT", "ER_SUBSCRIPTION_NOT_FOUND", "ER_SHARE_COUNT_REACHED",
        "ER_CLAIM_COUNT_REACHED", "ER_SENSOR_SHARE_COUNT_REACHED", "ER_NO_DATA_TO_SHARE",
        "ER_SENSOR_ALREADY_SHARED", "ER_SENSOR_ALREADY_CLAIMED", "ER_SENSOR_ALREADY_REGISTERED",
        "ER_UNABLE_TO_SEND_EMAIL", "ER_SUBSCRIPTION_CODE_EXISTS", "ER_SUBSCRIPTION_CODE_USED",
        "ER_MISSING_ARGUMENT", "ER_INVALID_ARGUMENT", "ER_INVALID_DENSITY_MODE",
        "ER_INVALID_SORT_MODE", "ER_INVALID_TIME_RANGE", "ER_OLD_ENTRY",
        "ER_INVALID_EMAIL_ADDRESS", "ER_INVALID_MAC_ADDRESS", "ER_INVALID_ENUM_VALUE",
        "ER_INVALID_TYPE", "ER_SUB_DATA_STORAGE_ERROR", "ER_SUB_NO_USER",
        "ER_SUB_INVALID_CODE", "ER_SUB_CODE_EXPIRED", "ER_SUB_CODE_USED",
        "ER_SUB_TOO_MANY_ATTEMPTS",
    ]
    private static let messages: Set<String> = [
        "`since` is after `until` or in the future.",
        "Invalid sensor argument.", "Invalid sort argument.", "Invalid mode argument.",
        "No query string parameters provided", "Forbidden.", "Unauthorized.", "Throttled.",
        "Invalid time range.", "Invalid request parameters", "Internal server error.",
        "Missing Authentication Token", "Forbidden", "Internal server error", "Endpoint request timed out",
        "Too many anonymous sensor data fetches for this sensor. Please try later.",
    ]

    static func describe(_ data: Data) -> String {
        guard data.count <= 64 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "server_error_body=omitted"
        }
        var fields: [String] = []
        for key in ["code", "sub_code"] {
            if let value = object[key] as? String {
                fields.append("\(key)=\(codes.contains(value) ? value : "unrecognized")")
            }
        }
        // Current Cloud uses `error`; API Gateway can use `message`.
        // Apply the same allowlist to both instead of exporting arbitrary text.
        for key in ["error", "message"] {
            guard let message = object[key] as? String else { continue }
            let isNumericRangeError = message.range(
                of: #"^Requested data from -?[0-9]{1,15} to -?[0-9]{1,15}, since cannot be after until\.$"#,
                options: .regularExpression
            ) != nil
            fields.append(messages.contains(message) || isNumericRangeError
                ? "\(key)=\(message)" : "\(key)=omitted_unrecognized")
        }
        return fields.isEmpty ? "server_error_body=omitted" : fields.joined(separator: " ")
    }
}
