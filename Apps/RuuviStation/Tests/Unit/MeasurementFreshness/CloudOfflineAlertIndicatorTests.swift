@testable import RuuviLocal
@testable import station
import XCTest
import RuuviLocalization
import RuuviOntology

@MainActor
final class CloudOfflineAlertIndicatorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var window: UIWindow!

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    func testAlertMatchesAndroidRuleAsOfTheLastSync() {
        func triggered(cloudAge: TimeInterval?, syncAge: TimeInterval?) -> Bool {
            RuuviCloudConnectionAlert.isTriggered(
                latestCloudMeasurement: cloudAge.map { now.addingTimeInterval(-$0) },
                lastCloudSync: syncAge.map { now.addingTimeInterval(-$0) },
                unseenDuration: 900
            )
        }
        XCTAssertTrue(triggered(cloudAge: 911, syncAge: 10))
        XCTAssertFalse(triggered(cloudAge: 910, syncAge: 10))
        // 16 minutes old now, but only 14 minutes behind the sync.
        XCTAssertFalse(triggered(cloudAge: 960, syncAge: 120))
        // 70 minutes behind a sync that itself is 20 minutes old.
        XCTAssertTrue(triggered(cloudAge: 5400, syncAge: 1200))
        // Unknown is not offline.
        XCTAssertFalse(triggered(cloudAge: 7200, syncAge: nil))
        XCTAssertFalse(triggered(cloudAge: nil, syncAge: 10))
    }

    func testCachedCloudRecordIsCarriedOverOnlyUntilTheFirstSyncAfterAnUpdate() {
        let mac = "AA:BB:CC:DD:EE:03".mac
        let state = RuuviLocalSyncStateUserDefaults()
        let previousSync = state.getCloudMeasurementSyncDate()
        defer {
            state.setLatestCloudMeasurementDate(nil, for: mac)
            state.setCloudMeasurementSyncDate(previousSync)
        }
        state.setLatestCloudMeasurementDate(nil, for: mac)
        state.setCloudMeasurementSyncDate(nil)
        let cloud = record(source: .ruuviNetwork, date: now.addingTimeInterval(-7200))
        let bluetooth = record(source: .advertisement, date: now)

        state.carryOverCloudConnectionAlertState(from: nil, for: mac)
        state.carryOverCloudConnectionAlertState(from: bluetooth, for: mac)
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: mac))
        state.carryOverCloudConnectionAlertState(from: cloud, for: mac)
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: mac), cloud.date)
        // Bluetooth replacing the cached record no longer loses the cloud date.
        state.carryOverCloudConnectionAlertState(from: bluetooth, for: mac)
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: mac), cloud.date)
        // A sync that already delivered a newer date wins over the cached record.
        state.advanceLatestCloudMeasurementDate(to: now, for: mac)
        state.carryOverCloudConnectionAlertState(from: cloud, for: mac)
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: mac), now)

        // After a sync, a sensor without a stored date has no cloud measurement: a record left
        // behind by a removed sensor must not bring its old date back.
        state.setLatestCloudMeasurementDate(nil, for: mac)
        state.setCloudMeasurementSyncDate(now)
        state.carryOverCloudConnectionAlertState(from: cloud, for: mac)
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: mac))
    }

    func testCloudDateOnlyMovesForwardUnderConcurrentWrites() {
        let mac = "AA:BB:CC:DD:EE:04".mac
        let state = RuuviLocalSyncStateUserDefaults()
        let previousSync = state.getCloudMeasurementSyncDate()
        defer {
            state.setLatestCloudMeasurementDate(nil, for: mac)
            state.setCloudMeasurementSyncDate(previousSync)
        }
        state.setLatestCloudMeasurementDate(nil, for: mac)
        state.advanceLatestCloudMeasurementDate(to: now, for: mac)
        state.advanceLatestCloudMeasurementDate(to: now.addingTimeInterval(-7200), for: mac)
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: mac), now)

        // Sync responses and the carry-over race from separate instances, as in the app.
        state.setLatestCloudMeasurementDate(nil, for: mac)
        state.setCloudMeasurementSyncDate(nil)
        let dates = (0..<400).map { now.addingTimeInterval(TimeInterval($0)) }.shuffled()
        let old = record(source: .ruuviNetwork, date: now.addingTimeInterval(-7200))
        DispatchQueue.concurrentPerform(iterations: dates.count) { index in
            let racing = RuuviLocalSyncStateUserDefaults()
            if index.isMultiple(of: 2) {
                racing.carryOverCloudConnectionAlertState(from: old, for: mac)
            }
            racing.advanceLatestCloudMeasurementDate(to: dates[index], for: mac)
        }
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: mac), now.addingTimeInterval(399))
    }

    func testAlertSyncDateSurvivesRemovingASensorOrClearingHistory() {
        let state = RuuviLocalSyncStateUserDefaults()
        let previous = (state.getCloudMeasurementSyncDate(), state.getSyncDate())
        defer {
            state.setCloudMeasurementSyncDate(previous.0)
            state.setSyncDate(previous.1)
        }
        // An install that has not synced since the update only has the old sync date.
        state.setCloudMeasurementSyncDate(nil)
        state.setSyncDate(now.addingTimeInterval(-60))
        XCTAssertNil(state.getCloudMeasurementSyncDate())
        state.carryOverCloudConnectionAlertState(from: nil, for: nil)
        XCTAssertEqual(state.getCloudMeasurementSyncDate(), now.addingTimeInterval(-60))
        // Both cleanups reset the old sync date.
        state.setSyncDate(nil)
        state.carryOverCloudConnectionAlertState(from: nil, for: nil)
        XCTAssertEqual(state.getCloudMeasurementSyncDate(), now.addingTimeInterval(-60))
        // Once a sync has stored its own date, the old one is never copied again.
        state.setCloudMeasurementSyncDate(now)
        state.setSyncDate(now.addingTimeInterval(-3600))
        state.carryOverCloudConnectionAlertState(from: nil, for: nil)
        XCTAssertEqual(state.getCloudMeasurementSyncDate(), now)
    }

    func testLatestCloudMeasurementDatePersistsPerSensorAndCanBeCleared() {
        let first = "AA:BB:CC:DD:EE:01".mac
        let second = "AA:BB:CC:DD:EE:02".mac
        let state = RuuviLocalSyncStateUserDefaults()
        defer { [first, second].forEach { state.setLatestCloudMeasurementDate(nil, for: $0) } }
        state.setLatestCloudMeasurementDate(nil, for: first)
        state.setLatestCloudMeasurementDate(nil, for: second)
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: first))
        state.setLatestCloudMeasurementDate(now, for: first)
        XCTAssertEqual(RuuviLocalSyncStateUserDefaults().getLatestCloudMeasurementDate(for: first), now)
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: second))
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: nil))
        // Cloud and local MACs of one sensor are matched by their last three bytes.
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: "C5:11:22:DD:EE:01".mac), now)
        XCTAssertEqual(state.getLatestCloudMeasurementDate(for: "ddee01".mac), now)
        state.setLatestCloudMeasurementDate(nil, for: "DD:EE:01".mac)
        XCTAssertNil(state.getLatestCloudMeasurementDate(for: first))
    }

    func testAlertColourNeedsATriggeredOfflineAlertOnASensorTheCloudHasDelivered() {
        XCTAssertTrue(makeSnapshot(age: 600).isCloudOfflineAlertTriggered)
        XCTAssertFalse(makeSnapshot(age: 600, isCloud: false).isCloudOfflineAlertTriggered)
        XCTAssertFalse(makeSnapshot(age: 600, isFiring: false).isCloudOfflineAlertTriggered)
        XCTAssertFalse(makeSnapshot(age: 600, isActive: false).isCloudOfflineAlertTriggered)
        XCTAssertFalse(makeSnapshot(age: nil).isCloudOfflineAlertTriggered)
        // As on Android, a fresh Bluetooth measurement does not hide the cloud outage.
        XCTAssertTrue(makeSnapshot(age: 7200, recordAge: 2).isCloudOfflineAlertTriggered)
        XCTAssertTrue(makeSnapshot(age: 7200, recordAge: 2).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertFalse(makeSnapshot(age: 600, recordAge: 7200).shouldShowCloudOfflineWarningIcon(now: now))
        let otherAlert = makeSnapshot(age: 600, isFiring: false)
        otherAlert.updateAlertConfig(
            for: .connection,
            config: .init(alertType: .connection, isActive: true, isFiring: true, mutedTill: nil)
        )
        XCTAssertFalse(otherAlert.isCloudOfflineAlertTriggered)
    }

    func testWarningIconMatchesAndroidDelayAndIncludesExactBoundary() {
        XCTAssertEqual(RuuviTagCardSnapshot.cloudOfflineWarningIconDelay, 3600)
        XCTAssertFalse(makeSnapshot(age: 3599.9).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertTrue(makeSnapshot(age: 3600).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertTrue(makeSnapshot(age: 7200).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertFalse(makeSnapshot(age: 7200, isFiring: false).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertFalse(makeSnapshot(age: 7200, isCloud: false).shouldShowCloudOfflineWarningIcon(now: now))
        XCTAssertFalse(makeSnapshot(age: nil).shouldShowCloudOfflineWarningIcon(now: now))
    }

    func testButtonShowsGatewayWarningWithoutBecomingTappable() throws {
        let button = SensorDataSourceButton(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        let source = try XCTUnwrap(button.subviews.first { $0.accessibilityIdentifier == "measurement-source-icon" })
        let badge = try XCTUnwrap(button.subviews.first { $0.accessibilityIdentifier == "measurement-warning-badge" })
        button.update(source: .advertisement, isStale: false, showsCloudOfflineWarning: true)
        button.layoutIfNeeded()
        XCTAssertEqual(source.bounds.width, 22)
        XCTAssertFalse(badge.isHidden)
        XCTAssertFalse(button.isStale)
        XCTAssertFalse(button.isUserInteractionEnabled)
        XCTAssertTrue(button.isAccessibilityElement)
        XCTAssertFalse(button.accessibilityTraits.contains(.button))
        XCTAssertEqual(button.accessibilityLabel, RuuviLocalization.alertCloudConnectionTitle)

        button.update(source: .advertisement, isStale: true, showsCloudOfflineWarning: true)
        XCTAssertFalse(badge.isHidden)
        XCTAssertTrue(button.isUserInteractionEnabled)
        XCTAssertTrue(button.accessibilityTraits.contains(.button))
        XCTAssertEqual(button.accessibilityLabel, RuuviLocalization.sensorMeasurementsOutdated)

        button.update(source: .advertisement, isStale: false, showsCloudOfflineWarning: false)
        button.layoutIfNeeded()
        XCTAssertEqual(source.bounds.width, 16)
        XCTAssertTrue(badge.isHidden)
        XCTAssertFalse(button.isAccessibilityElement)
    }

    func testDashboardColoursTimestampAndAddsGatewayWarningAfterAnHour() throws {
        for style in [DashboardType.simple, .image] {
            let snapshot = makeSnapshot(age: 600, from: Date())
            let cell = DashboardCell(frame: CGRect(x: 0, y: 0, width: 340, height: 220))
            let button = try button(in: cell)
            let timestamp = try timestamp(in: cell)
            let normalColour = try XCTUnwrap(timestamp.textColor)
            // Still inside the startup grace period: the outdated measurement warning stays hidden.
            cell.freshnessService = graceService()
            cell.configure(with: snapshot, dashboardType: style)
            XCTAssertEqual(timestamp.textColor, RuuviColor.orangeColor.color)
            XCTAssertFalse(button.showsCloudOfflineWarning)

            snapshot.updateLatestCloudMeasurementDate(Date().addingTimeInterval(-3601))
            cell.updateTimestampLabel()
            XCTAssertEqual(timestamp.textColor, RuuviColor.orangeColor.color)
            XCTAssertTrue(button.showsCloudOfflineWarning)
            XCTAssertFalse(button.isStale)
            XCTAssertFalse(button.isUserInteractionEnabled)

            setOfflineAlert(on: snapshot, isFiring: false)
            cell.updateTimestampLabel()
            XCTAssertEqual(timestamp.textColor, normalColour)
            XCTAssertFalse(button.showsCloudOfflineWarning)

            setOfflineAlert(on: snapshot, isFiring: true)
            cell.updateTimestampLabel()
            XCTAssertTrue(button.showsCloudOfflineWarning)
            cell.prepareForReuse()
            XCTAssertEqual(timestamp.textColor, normalColour)
            XCTAssertFalse(button.showsCloudOfflineWarning)
        }
    }

    func testDashboardReactsToAlertChangesWithoutWaitingForTheTimestampTimer() throws {
        let snapshot = makeSnapshot(age: 7200, from: Date(), isFiring: false)
        let cell = DashboardCell(frame: CGRect(x: 0, y: 0, width: 340, height: 220))
        cell.freshnessService = graceService()
        cell.configure(with: snapshot, dashboardType: .simple)
        let button = try button(in: cell)
        let timestamp = try timestamp(in: cell)
        XCTAssertFalse(button.showsCloudOfflineWarning)

        setOfflineAlert(on: snapshot, isFiring: true)
        waitForMainQueue()
        XCTAssertTrue(button.showsCloudOfflineWarning)
        XCTAssertEqual(timestamp.textColor, RuuviColor.orangeColor.color)

        snapshot.updateLatestCloudMeasurementDate(Date())
        waitForMainQueue()
        XCTAssertFalse(button.showsCloudOfflineWarning)
        XCTAssertEqual(timestamp.textColor, RuuviColor.orangeColor.color)
    }

    func testFullCardShowsIndicatorsAndClearsThemWhenSwitchingSensors() throws {
        let card = CardsBaseViewController(tabs: [:], activeTab: .measurement, freshnessService: graceService())
        card.loadViewIfNeeded()
        let offline = makeSnapshot(id: "offline", age: 3601, from: Date())
        let online = makeSnapshot(id: "online", age: 0, from: Date(), isFiring: false)
        card.setSnapshots([offline, online])
        card.setActiveSnapshotIndex(0)
        host(card)
        card.viewDidAppear(false)
        let button = try button(in: card.view)
        let timestamp = try timestamp(in: card.view)
        XCTAssertEqual(timestamp.textColor, RuuviColor.orangeColor.color)
        XCTAssertTrue(button.showsCloudOfflineWarning)
        XCTAssertFalse(button.isStale)

        card.setActiveSnapshotIndex(1)
        XCTAssertNotEqual(timestamp.textColor, RuuviColor.orangeColor.color)
        XCTAssertFalse(button.showsCloudOfflineWarning)

        card.setActiveSnapshotIndex(0)
        XCTAssertTrue(button.showsCloudOfflineWarning)
        card.viewWillDisappear(false)
        XCTAssertFalse(button.showsCloudOfflineWarning)
    }

    func testVisibilityPreviewHasNoCloudOfflineIndicators() throws {
        let preview = DashboardCellPreviewContainerView(frame: CGRect(x: 0, y: 0, width: 340, height: 220))
        let cell = try XCTUnwrap(descendants(in: preview).compactMap { $0 as? DashboardCell }.first)
        preview.configure(with: makeSnapshot(age: 7200, from: Date()), dashboardType: .simple)
        XCTAssertNotEqual(try timestamp(in: cell).textColor, RuuviColor.orangeColor.color)
        XCTAssertFalse(try button(in: cell).showsCloudOfflineWarning)
    }
}

private extension CloudOfflineAlertIndicatorTests {
    var offlineAlert: AlertType { .cloudConnection(unseenDuration: 0) }

    func record(source: RuuviTagSensorRecordSource, date: Date) -> RuuviTagSensorRecord {
        RuuviTagSensorRecordStruct(
            luid: nil, date: date, source: source, macId: nil, rssi: nil, version: 5,
            temperature: nil, humidity: nil, pressure: nil, acceleration: nil, voltage: nil,
            movementCounter: nil, measurementSequenceNumber: nil, txPower: nil, pm1: nil, pm25: nil,
            pm4: nil, pm10: nil, co2: nil, voc: nil, nox: nil, luminance: nil,
            dbaInstant: nil, dbaAvg: nil, dbaPeak: nil,
            temperatureOffset: 0, humidityOffset: 0, pressureOffset: 0
        )
    }

    func waitForMainQueue() {
        let delivered = expectation(description: "main queue turn")
        DispatchQueue.main.async { delivered.fulfill() }
        wait(for: [delivered], timeout: 1)
    }

    /// `age` is the age of the latest cloud measurement; the displayed record is `recordAge` old.
    func makeSnapshot(
        id: String = "sensor", age: TimeInterval?, recordAge: TimeInterval? = nil, from reference: Date? = nil,
        isCloud: Bool = true, isActive: Bool = true, isFiring: Bool = true
    ) -> RuuviTagCardSnapshot {
        var display = RuuviTagCardSnapshotDisplayData()
        display.name = "Living room"
        display.source = .advertisement
        display.indicatorGrid = .init(indicators: [
            .init(variant: .init(type: .temperature), value: "22.5", unit: "°C", isProminent: true,
                  showSubscript: false, tintColor: nil, qualityState: nil),
        ])
        var metadata = RuuviTagCardSnapshotMetadata()
        metadata.isCloud = isCloud
        metadata.isAlertAvailable = isCloud
        let reference = reference ?? now
        let snapshot = RuuviTagCardSnapshot(
            id: id, identifierData: .init(), displayData: display, metadata: metadata,
            lastUpdated: (recordAge ?? age).map { reference.addingTimeInterval(-$0) }
        )
        snapshot.updateLatestCloudMeasurementDate(age.map { reference.addingTimeInterval(-$0) })
        setOfflineAlert(on: snapshot, isActive: isActive, isFiring: isFiring)
        return snapshot
    }

    func setOfflineAlert(on snapshot: RuuviTagCardSnapshot, isActive: Bool = true, isFiring: Bool) {
        snapshot.updateAlertConfig(
            for: offlineAlert,
            config: .init(alertType: offlineAlert, isActive: isActive, isFiring: isFiring, mutedTill: nil)
        )
    }

    /// The gate never leaves its startup grace period, so only the cloud offline indicators can show.
    func graceService() -> MeasurementFreshnessService {
        let gate = MeasurementFreshnessGate(notificationCenter: NotificationCenter(), uptime: { 0 })
        return MeasurementFreshnessService(gate: gate)
    }

    func button(in view: UIView) throws -> SensorDataSourceButton {
        try XCTUnwrap(descendants(in: view).compactMap { $0 as? SensorDataSourceButton }.first)
    }

    func timestamp(in view: UIView) throws -> UILabel {
        try XCTUnwrap(descendants(in: view).first {
            $0.accessibilityIdentifier == "measurement-timestamp"
        } as? UILabel)
    }

    func descendants(in view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(in: $0) }
    }

    func host(_ controller: UIViewController) {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
    }
}
