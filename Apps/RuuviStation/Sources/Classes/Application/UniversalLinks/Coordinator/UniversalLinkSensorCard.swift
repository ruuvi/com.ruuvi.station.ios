import Foundation
import RuuviOntology

/// A link to one sensor's full card, as sent in alert emails. The ending
/// selects the tab and is matched in any letter case:
/// - `/dashboard/<MAC>/measurements` opens the measurement tab
/// - `/dashboard/<MAC>/history` opens the history (graph) tab
/// - `/dashboard/<MAC>/alerts` opens the alerts tab
/// - `/dashboard/<MAC>/settings` opens the settings tab
///
/// No ending, or any other ending after a valid MAC, opens the measurement
/// tab, so that a link with a tab this version does not know still lands on
/// the right sensor. A link only ever selects a tab; it never starts an action.
struct UniversalLinkSensorCard: Equatable {
    let macId: String
    let activeMenu: CardsMenuType

    init?(url: URL) {
        guard let urlComponents = URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ) else {
            return nil
        }
        self.init(percentEncodedPath: urlComponents.percentEncodedPath)
    }

    /// The query is not part of the path, so `?env=dev` is ignored.
    init?(percentEncodedPath: String) {
        // Split before decoding, so that an encoded "/" stays inside its segment.
        let segments = percentEncodedPath
            .split(separator: "/")
            .map { String($0).removingPercentEncoding }
        guard segments.count >= 2,
              segments[0] == Self.dashboardSegment,
              let macId = segments[1],
              Self.isMac(macId)
        else {
            return nil
        }
        self.macId = macId
        let tab = segments.count == 3 ? segments[2]?.lowercased() : nil
        self.activeMenu = tab.flatMap { Self.tabs[$0] } ?? .measurement
    }

    func matches(mac: String?) -> Bool {
        mac?.caseInsensitiveCompare(macId) == .orderedSame
    }

    func snapshot(in snapshots: [RuuviTagCardSnapshot]) -> RuuviTagCardSnapshot? {
        snapshots.first { matches(mac: $0.identifierData.mac?.value) }
    }

    private static let dashboardSegment = "dashboard"
    private static let tabs: [String: CardsMenuType] = [
        "measurements": .measurement,
        "history": .graph,
        "alerts": .alerts,
        "settings": .settings,
    ]

    /// Six two-digit hexadecimal bytes separated by colons.
    private static func isMac(_ value: String) -> Bool {
        let bytes = value.split(separator: ":", omittingEmptySubsequences: false)
        return bytes.count == 6 && bytes.allSatisfy { byte in
            byte.count == 2 && byte.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
    }
}

/// Keeps a sensor card link until its card can be opened: the app may not be
/// active yet, and on a cold start the dashboard has no sensors yet. It is held
/// in memory for a short time only, so a link to a sensor that is not in the
/// app is forgotten and never opens a card later. Use on the main thread.
final class UniversalLinkPendingSensorCard {
    static let lifetime: TimeInterval = 10

    private var link: UniversalLinkSensorCard?
    private var expiryDate = Date.distantPast
    private var onFinish: (() -> Void)?

    func set(_ link: UniversalLinkSensorCard, now: Date = Date()) {
        self.link = link
        expiryDate = now.addingTimeInterval(Self.lifetime)
    }

    /// The link, while it is still valid.
    func current(now: Date = Date()) -> UniversalLinkSensorCard? {
        if now >= expiryDate {
            clear()
        }
        return link
    }

    /// Multiple foreground and sync events only need one recheck after routing.
    func deferIfPending(_ action: @escaping () -> Void) -> Bool {
        guard current() != nil else { return false }
        onFinish = action
        return true
    }

    func clear() {
        link = nil
        guard let onFinish else { return }
        self.onFinish = nil
        DispatchQueue.main.async(execute: onFinish)
    }
}
