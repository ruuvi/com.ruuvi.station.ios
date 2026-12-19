@testable import station
import LightRoute
import RuuviLocal
import RuuviOntology
import UIKit
import XCTest

final class UniversalLinkSensorCardTests: XCTestCase {
    private let mac = "AA:BB:CC:DD:EE:FF"

    func testPlainMacOpensMeasurementTab() {
        let link = makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF")

        XCTAssertEqual(link?.macId, mac)
        XCTAssertEqual(link?.activeMenu, .measurement)
    }

    func testPercentEncodedMacIsDecoded() {
        let link = makeLink("https://station.ruuvi.com/dashboard/AA%3ABB%3ACC%3ADD%3AEE%3AFF")

        XCTAssertEqual(link?.macId, mac)
        XCTAssertEqual(link?.activeMenu, .measurement)
    }

    func testAlertsSuffixOpensAlertsTab() {
        let link = makeLink("https://station.ruuvi.com/dashboard/AA%3ABB%3ACC%3ADD%3AEE%3AFF/alerts")

        XCTAssertEqual(link?.macId, mac)
        XCTAssertEqual(link?.activeMenu, .alerts)
    }

    func testTrailingSlashIsIgnored() {
        XCTAssertEqual(makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF/")?.activeMenu, .measurement)
        XCTAssertEqual(makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF/alerts/")?.activeMenu, .alerts)
        XCTAssertEqual(makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF/alerts/")?.macId, mac)
    }

    func testQueryIsIgnored() {
        let link = makeLink("https://station.ruuvi.com/dashboard/AA%3ABB%3ACC%3ADD%3AEE%3AFF/alerts?env=dev")

        XCTAssertEqual(link?.macId, mac)
        XCTAssertEqual(link?.activeMenu, .alerts)
        XCTAssertEqual(
            makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF?env=dev")?.activeMenu,
            .measurement
        )
    }

    func testHostIsNotChecked() {
        XCTAssertEqual(makeLink("https://devstation.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF/alerts")?.macId, mac)
    }

    func testMacMatchesInAnyLetterCase() {
        let lowercase = makeLink("https://station.ruuvi.com/dashboard/aa:bb:cc:dd:ee:ff")

        XCTAssertEqual(lowercase?.macId, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(lowercase?.matches(mac: mac), true)
        XCTAssertEqual(
            makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF")?.matches(mac: "aa:bb:cc:dd:ee:ff"),
            true
        )
        XCTAssertEqual(lowercase?.matches(mac: "AA:BB:CC:DD:EE:00"), false)
        XCTAssertEqual(lowercase?.matches(mac: nil), false)
    }

    func testLinkFindsItsSensorAmongTheDashboardSensors() throws {
        let other = makeSnapshot(id: "other", mac: "11:22:33:44:55:66")
        let sensor = makeSnapshot(id: "sensor", mac: mac)
        let withoutMac = RuuviTagCardSnapshot(id: mac, identifierData: .init(), lastUpdated: nil)
        let link = try XCTUnwrap(makeLink("https://station.ruuvi.com/dashboard/aa%3Abb%3Acc%3Add%3Aee%3Aff/alerts"))

        XCTAssertTrue(link.snapshot(in: [other, withoutMac, sensor]) === sensor)
        XCTAssertNil(link.snapshot(in: [other, withoutMac]))
        XCTAssertNil(link.snapshot(in: []))
    }

    func testEndingSelectsTheTab() {
        let tabs: [(String, CardsMenuType)] = [
            ("", .measurement),
            ("/measurements", .measurement),
            ("/history", .graph),
            ("/alerts", .alerts),
            ("/settings", .settings),
        ]

        for (ending, activeMenu) in tabs {
            let link = makeLink("https://station.ruuvi.com/dashboard/AA%3ABB%3ACC%3ADD%3AEE%3AFF\(ending)?env=dev")

            XCTAssertEqual(link?.macId, mac, ending)
            XCTAssertEqual(link?.activeMenu, activeMenu, ending)
        }
    }

    func testEndingIsMatchedInAnyLetterCase() {
        let tabs: [(String, CardsMenuType)] = [
            ("Measurements", .measurement),
            ("MEASUREMENTS", .measurement),
            ("History", .graph),
            ("HISTORY", .graph),
            ("Alerts", .alerts),
            ("ALERTS", .alerts),
            ("Settings", .settings),
            ("SETTINGS", .settings),
        ]

        for (ending, activeMenu) in tabs {
            let link = makeLink("https://station.ruuvi.com/dashboard/AA:BB:CC:DD:EE:FF/\(ending)")

            XCTAssertEqual(link?.activeMenu, activeMenu, ending)
        }
    }

    func testUnknownEndingOpensSensorOnMeasurementTab() {
        let endings = [
            "/something",
            "/measurement",
            "/measurements/extra",
            "/graph",
            "/remove",
            "/delete",
            "/unclaim",
            "/alerts/extra",
            "/settings/remove",
            "/history/alerts",
            "/a/b/c",
            "/%ZZ",
        ]

        for ending in endings {
            let link = UniversalLinkSensorCard(percentEncodedPath: "/dashboard/AA:BB:CC:DD:EE:FF\(ending)")

            XCTAssertEqual(link?.macId, mac, ending)
            XCTAssertEqual(link?.activeMenu, .measurement, ending)
        }
    }

    func testPathWithoutValidMacIsNotASensorCardLink() {
        let paths = [
            "/dashboard/alerts",
            "/dashboard/settings",
            "/dashboard/index.html",
            "/dashboard/AA:BB:CC:DD:EE",
            "/dashboard/AA:BB:CC:DD:EE:FF:00",
            "/dashboard/AABBCCDDEEFF",
            "/dashboard/AA-BB-CC-DD-EE-FF",
            "/dashboard/GG:BB:CC:DD:EE:FF",
            "/dashboard/AA:BB:CC:DD:EE:F",
            "/dashboard/AA:BB:CC:DD:EE:FFF",
            "/dashboard/:AA:BB:CC:DD:EE:FF",
            "/dashboard/AA:BB:CC:DD:EE:FF%20",
            "/dashboard/AA%2FBB/alerts",
            "/dashboard/%ZZ",
            "/dashboard/%ZZ/alerts",
            "/dashboard/alerts/AA:BB:CC:DD:EE:FF",
        ]

        for path in paths {
            XCTAssertNil(UniversalLinkSensorCard(percentEncodedPath: path), path)
        }
    }

    func testLinksThatAreNotSensorCardLinks() {
        let urls = [
            "https://station.ruuvi.com/dashboard",
            "https://station.ruuvi.com/dashboard/",
            "https://station.ruuvi.com/dashboard?env=dev",
            "https://station.ruuvi.com/Dashboard/AA:BB:CC:DD:EE:FF",
            "https://station.ruuvi.com/verify",
            "https://station.ruuvi.com/verify?token=ABCD",
            "https://station.ruuvi.com/verify/AA:BB:CC:DD:EE:FF",
            "https://station.ruuvi.com/AA:BB:CC:DD:EE:FF",
            "https://station.ruuvi.com/",
            "https://station.ruuvi.com",
        ]

        for url in urls {
            XCTAssertNil(makeLink(url), url)
        }
    }

    func testVerifyAndDashboardLinksKeepTheirOwnType() {
        XCTAssertEqual(UniversalLinkType(rawValue: "/verify"), .verify)
        XCTAssertEqual(UniversalLinkType(rawValue: "/dashboard"), .dashboard)
        XCTAssertNil(UniversalLinkType(rawValue: "/dashboard/AA:BB:CC:DD:EE:FF"))
        XCTAssertNil(UniversalLinkType(rawValue: "/dashboard/AA:BB:CC:DD:EE:FF/alerts"))
    }

    private func makeLink(_ string: String) -> UniversalLinkSensorCard? {
        URL(string: string).flatMap { UniversalLinkSensorCard(url: $0) }
    }
}

private func makeSnapshot(id: String, mac: String) -> RuuviTagCardSnapshot {
    RuuviTagCardSnapshot(
        id: id,
        identifierData: RuuviTagCardSnapshotIdentityData(mac: mac.mac),
        lastUpdated: nil
    )
}

final class UniversalLinkPendingSensorCardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testLinkStaysPendingUntilExpiry() throws {
        let pending = UniversalLinkPendingSensorCard()
        let link = try makeLink("/dashboard/AA:BB:CC:DD:EE:FF/alerts")
        let lastValidMoment = now.addingTimeInterval(UniversalLinkPendingSensorCard.lifetime - 1)
        pending.set(link, now: now)

        XCTAssertEqual(pending.current(now: now), link)
        XCTAssertEqual(pending.current(now: lastValidMoment), link)
        XCTAssertNil(pending.current(now: now.addingTimeInterval(UniversalLinkPendingSensorCard.lifetime)))
    }

    func testExpiredLinkIsForgotten() throws {
        let pending = UniversalLinkPendingSensorCard()
        pending.set(try makeLink("/dashboard/AA:BB:CC:DD:EE:FF"), now: now)

        XCTAssertNil(pending.current(now: now.addingTimeInterval(UniversalLinkPendingSensorCard.lifetime)))
        XCTAssertNil(pending.current(now: now))
    }

    func testClearedLinkIsForgotten() throws {
        let pending = UniversalLinkPendingSensorCard()
        pending.set(try makeLink("/dashboard/AA:BB:CC:DD:EE:FF"), now: now)
        pending.clear()

        XCTAssertNil(pending.current(now: now))
    }

    func testNewerLinkReplacesOlderLink() throws {
        let pending = UniversalLinkPendingSensorCard()
        let newer = try makeLink("/dashboard/11:22:33:44:55:66/alerts")
        pending.set(try makeLink("/dashboard/AA:BB:CC:DD:EE:FF"), now: now)
        pending.set(newer, now: now.addingTimeInterval(5))

        XCTAssertEqual(pending.current(now: now.addingTimeInterval(12)), newer)
    }

    func testNothingIsPendingAtStart() {
        XCTAssertNil(UniversalLinkPendingSensorCard().current(now: now))
    }

    private func makeLink(_ path: String) throws -> UniversalLinkSensorCard {
        try XCTUnwrap(UniversalLinkSensorCard(percentEncodedPath: path))
    }
}

@MainActor
final class UniversalLinkSensorCardRoutingTests: XCTestCase {
    private let alertsUrl = "https://station.ruuvi.com/dashboard/AA%3ABB%3ACC%3ADD%3AEE%3AFF/alerts?env=dev"

    func testLinkWaitsForSensorsThatAreNotLoadedYet() throws {
        let router = RouterSpy(result: .deferred)
        let pending = UniversalLinkPendingSensorCard()
        let coordinator = makeCoordinator(router: router, pending: pending)
        let expected = try XCTUnwrap(UniversalLinkSensorCard(percentEncodedPath: "/dashboard/AA:BB:CC:DD:EE:FF/alerts"))

        coordinator.processUniversalLink(url: try XCTUnwrap(URL(string: alertsUrl)))
        waitForMainQueue()

        XCTAssertEqual(router.sensorCardLinks, [expected])
        XCTAssertEqual(pending.current(), expected)

        // The app tries again when it becomes active.
        coordinator.processPendingSensorCardLink()
        waitForMainQueue()

        XCTAssertEqual(router.sensorCardLinks, [expected, expected])
        XCTAssertEqual(pending.current(), expected)
    }

    func testLinkWaitsUntilTheAppIsActive() throws {
        let router = RouterSpy(result: .opened)
        let pending = UniversalLinkPendingSensorCard()
        let coordinator = makeCoordinator(router: router, pending: pending)
        coordinator.topViewController = { nil }

        coordinator.processUniversalLink(url: try XCTUnwrap(URL(string: alertsUrl)))
        waitForMainQueue()

        XCTAssertTrue(router.sensorCardLinks.isEmpty)
        XCTAssertNotNil(pending.current())

        // The app has become active.
        coordinator.topViewController = { UIViewController() }
        coordinator.processPendingSensorCardLink()
        waitForMainQueue()

        XCTAssertEqual(router.sensorCardLinks.count, 1)
        XCTAssertNil(pending.current())
    }

    func testOpenedCardLeavesNothingPending() throws {
        let router = RouterSpy(result: .opened)
        let pending = UniversalLinkPendingSensorCard()
        let coordinator = makeCoordinator(router: router, pending: pending)

        coordinator.processUniversalLink(url: try XCTUnwrap(URL(string: alertsUrl)))
        waitForMainQueue()

        XCTAssertEqual(router.sensorCardLinks.count, 1)
        XCTAssertNil(pending.current())

        coordinator.processPendingSensorCardLink()
        waitForMainQueue()

        XCTAssertEqual(router.sensorCardLinks.count, 1, "An opened card is not opened again")
    }

    func testPartialDashboardRetriesUntilTheRequestedSensorArrives() throws {
        let opened = expectation(description: "Open the alerts tab once")
        var snapshots = [makeSnapshot(id: "cached", mac: "11:22:33:44:55:66")]
        let router = RouterSpy { link in
            guard let target = link.snapshot(in: snapshots) else { return .deferred }
            XCTAssertEqual(target.id, "synced")
            XCTAssertEqual(link.activeMenu, .alerts)
            opened.fulfill()
            return .opened
        }
        let pending = UniversalLinkPendingSensorCard()
        let coordinator = makeCoordinator(router: router, pending: pending)

        coordinator.processUniversalLink(url: try XCTUnwrap(URL(string: alertsUrl)))
        waitForMainQueue()
        XCTAssertEqual(router.sensorCardLinks.count, 1)
        let prompt = expectation(description: "Recheck the language after opening the card")
        XCTAssertTrue(pending.deferIfPending { prompt.fulfill() })

        snapshots.append(makeSnapshot(id: "synced", mac: "AA:BB:CC:DD:EE:FF"))
        wait(for: [opened, prompt], timeout: 2, enforceOrder: true)
        coordinator.processPendingSensorCardLink()
        waitForMainQueue()
        XCTAssertEqual(router.sensorCardLinks.count, 2)
        XCTAssertNil(pending.current())
    }

    func testOtherLinksDoNotOpenASensorCard() throws {
        let router = RouterSpy(result: .opened)
        let pending = UniversalLinkPendingSensorCard()
        let coordinator = makeCoordinator(router: router, pending: pending)

        for url in ["https://station.ruuvi.com/dashboard/", "https://station.ruuvi.com/AA:BB:CC:DD:EE:FF"] {
            coordinator.processUniversalLink(url: try XCTUnwrap(URL(string: url)))
        }
        waitForMainQueue()

        XCTAssertTrue(router.sensorCardLinks.isEmpty)
        XCTAssertTrue(router.otherCalls.isEmpty)
        XCTAssertNil(pending.current())
    }

    private func makeCoordinator(
        router: RouterSpy,
        pending: UniversalLinkPendingSensorCard
    ) -> UniversalLinkCoordinatorImpl {
        let coordinator = UniversalLinkCoordinatorImpl()
        coordinator.router = router
        coordinator.pendingSensorCard = pending
        coordinator.topViewController = { UIViewController() }
        return coordinator
    }

    private func waitForMainQueue() {
        let processed = expectation(description: "main queue")
        DispatchQueue.main.async { processed.fulfill() }
        wait(for: [processed], timeout: 5)
    }
}

private final class RouterSpy: UniversalLinkRouter {
    private let route: (UniversalLinkSensorCard) -> UniversalLinkSensorCardResult
    private(set) var sensorCardLinks: [UniversalLinkSensorCard] = []
    private(set) var otherCalls: [String] = []

    convenience init(result: UniversalLinkSensorCardResult) {
        self.init { _ in result }
    }

    init(route: @escaping (UniversalLinkSensorCard) -> UniversalLinkSensorCardResult) {
        self.route = route
    }

    func openSignInVerify(with _: String, from _: TransitionHandler) {
        otherCalls.append("verify")
    }

    func openSensorCard(with _: String, settings _: RuuviLocalSettings, from _: TransitionHandler) {
        otherCalls.append("widget")
    }

    func openSensorCard(
        for link: UniversalLinkSensorCard,
        from _: TransitionHandler
    ) -> UniversalLinkSensorCardResult {
        sensorCardLinks.append(link)
        return route(link)
    }
}
