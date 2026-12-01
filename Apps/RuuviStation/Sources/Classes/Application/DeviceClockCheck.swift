import Foundation

enum DeviceClockCheck {
    private static let warningThreshold: TimeInterval = 60
    private static let maximumRoundTrip: TimeInterval = 5

    static func isClockSkewed(session: URLSession = .shared) async -> Bool {
        guard let url = URL(string: AppAssemblyConstants.ruuviCloudUrl) else { return false }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: maximumRoundTrip
        )
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let clock = ContinuousClock()
        let start = clock.now
        guard let (_, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse,
              response.url?.scheme == url.scheme, response.url?.host == url.host,
              !Task.isCancelled else { return false }
        let deviceTime = Date()
        let roundTrip = start.duration(to: clock.now).components
        let roundTripSeconds = Double(roundTrip.seconds) + Double(roundTrip.attoseconds) / 1e18
        return confirmsSkew(response: response, deviceTime: deviceTime, roundTrip: roundTripSeconds)
    }

    static func confirmsSkew(response: HTTPURLResponse, deviceTime: Date, roundTrip: TimeInterval) -> Bool {
        // The Cloud API gateway also supplies its Date header on the root route's HTTP 404.
        guard (200..<300).contains(response.statusCode) || response.statusCode == 404,
              (0...maximumRoundTrip).contains(roundTrip),
              (response.value(forHTTPHeaderField: "Age") ?? "0") == "0",
              let dateHeader = response.value(forHTTPHeaderField: "Date") else { return false }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let serverTime = formatter.date(from: dateHeader) else { return false }

        // Allow for the full round trip and the Date header's one-second precision.
        return abs(deviceTime.timeIntervalSince(serverTime)) > warningThreshold + roundTrip + 1
    }
}
