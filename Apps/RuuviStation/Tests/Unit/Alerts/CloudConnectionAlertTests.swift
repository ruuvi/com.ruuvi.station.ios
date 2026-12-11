@testable import station
import RuuviCore
import RuuviLocal
import RuuviOntology
import RuuviService
import XCTest

/// Runs the saved alert through the real notifier, as a launch or a finished cloud sync does.
final class CloudConnectionAlertTests: XCTestCase {
    @MainActor func testSavedAlertAlreadyFiringAtLaunchShowsWithoutOpeningTheAlerts() async {
        let fixture = CloudConnectionAlertFixture()
        defer { fixture.cleanUp() }
        fixture.setCloud(measurementAge: 7200, syncAge: 60)
        // The sensor is in Bluetooth range: its displayed record is fresh.
        fixture.snapshot.latestRawRecord = fixture.record(source: .advertisement, age: 2)
        XCTAssertNil(fixture.snapshot.getAlertConfig(for: fixture.alert))

        fixture.load()
        await fixture.settle()

        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)
        XCTAssertTrue(fixture.snapshot.isCloudOfflineAlertTriggered)
        XCTAssertTrue(fixture.snapshot.shouldShowCloudOfflineWarningIcon())
    }

    @MainActor func testAlertFollowsAndroidRuleAtEachSync() async {
        let fixture = CloudConnectionAlertFixture()
        defer { fixture.cleanUp() }
        fixture.snapshot.latestRawRecord = fixture.record(source: .advertisement, age: 2)

        // 16 minutes old now, but only 14 minutes behind the sync: not offline yet.
        fixture.setCloud(measurementAge: 960, syncAge: 120)
        fixture.load()
        await fixture.settle()
        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, false)
        XCTAssertFalse(fixture.snapshot.isCloudOfflineAlertTriggered)

        // 70 minutes behind a sync that itself is 20 minutes old: still offline.
        fixture.setCloud(measurementAge: 5400, syncAge: 1200)
        fixture.process()
        await fixture.settle()
        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)
        XCTAssertTrue(fixture.snapshot.shouldShowCloudOfflineWarningIcon())

        // The gateway is back.
        fixture.setCloud(measurementAge: 30, syncAge: 10)
        fixture.process()
        await fixture.settle()
        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, false)
        XCTAssertFalse(fixture.snapshot.isCloudOfflineAlertTriggered)
    }

    @MainActor func testRemovingAnotherSensorOrClearingHistoryKeepsTheAlertFiring() async {
        let fixture = CloudConnectionAlertFixture()
        defer { fixture.cleanUp() }
        fixture.setCloud(measurementAge: 7200, syncAge: 60)
        fixture.snapshot.latestRawRecord = fixture.record(source: .advertisement, age: 2)
        fixture.load()
        await fixture.settle()
        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)

        // Both cleanups reset the app-wide sync date.
        fixture.syncState.setSyncDate(nil)
        fixture.process()
        await fixture.settle()

        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)
        XCTAssertTrue(fixture.snapshot.shouldShowCloudOfflineWarningIcon())
    }

    @MainActor func testAlertFiringBeforeAnAppUpdateSurvivesUntilTheFirstSync() async {
        let fixture = CloudConnectionAlertFixture()
        defer { fixture.cleanUp() }
        // The updated app has not synced yet: only the old sync date and the cached cloud record exist.
        fixture.setCloudBeforeFirstSync(legacySyncAge: 60)
        fixture.snapshot.latestRawRecord = fixture.record(source: .ruuviNetwork, age: 7200)

        fixture.load()
        await fixture.settle()
        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)
        XCTAssertTrue(fixture.snapshot.shouldShowCloudOfflineWarningIcon())

        // Bluetooth replaces the cached record and another sensor's history is cleared,
        // all before the first sync.
        fixture.snapshot.latestRawRecord = fixture.record(source: .advertisement, age: 2)
        fixture.syncState.setSyncDate(nil)
        fixture.process()
        await fixture.settle()

        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, true)
        XCTAssertTrue(fixture.snapshot.shouldShowCloudOfflineWarningIcon())
    }

    @MainActor func testSensorWithoutACloudMeasurementDoesNotInheritAnOldCloudRecord() async {
        let fixture = CloudConnectionAlertFixture()
        defer { fixture.cleanUp() }
        // A sync has run and stored no date for this sensor, as after it was removed and added again.
        fixture.setCloud(measurementAge: nil, syncAge: 60)
        fixture.snapshot.latestRawRecord = fixture.record(source: .ruuviNetwork, age: 7200)

        fixture.load()
        await fixture.settle()

        XCTAssertEqual(fixture.snapshot.getAlertConfig(for: fixture.alert)?.isFiring, false)
        XCTAssertFalse(fixture.snapshot.isCloudOfflineAlertTriggered)
        XCTAssertNil(fixture.syncState.getLatestCloudMeasurementDate(for: fixture.mac))
    }
}

@MainActor private final class CloudConnectionAlertFixture {
    let alert = AlertType.cloudConnection(unseenDuration: 900)
    let mac: MACIdentifier
    let sensor: RuuviTagSensorStruct
    let snapshot: RuuviTagCardSnapshot
    let coordinator: RuuviTagServiceCoordinator
    let alerts: RuuviServiceAlert
    let syncState: RuuviLocalSyncState
    private let previousSyncDate: Date?
    private let previousCloudMeasurementSyncDate: Date?

    init() {
        mac = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).mac
        sensor = RuuviTagSensorStruct(
            version: 5, firmwareVersion: nil, luid: nil, macId: mac,
            serviceUUID: nil, isConnectable: true, name: "Test cloud sensor",
            isClaimed: false, isOwner: true, owner: nil, ownersPlan: nil,
            isCloudSensor: false, canShare: false, sharedTo: [], maxHistoryDays: nil
        )
        snapshot = RuuviTagCardSnapshot.create(
            id: sensor.id, name: sensor.name, luid: nil, mac: mac,
            serviceUUID: nil, isCloud: true, isOwner: true,
            isConnectable: true, version: sensor.version
        )
        let resolver = AppAssembly.shared.assembler.resolver
        alerts = resolver.resolve(RuuviServiceAlert.self)!
        syncState = resolver.resolve(RuuviLocalSyncState.self)!
        previousSyncDate = syncState.getSyncDate()
        previousCloudMeasurementSyncDate = syncState.getCloudMeasurementSyncDate()
        coordinator = RuuviTagCoordinatorFactory.createCoordinator(
            pushNotificationsManager: CloudConnectionTestPushNotifications()
        )
        coordinator.services.alert.delegate = nil
        // The stored sensor is local, so the alert is saved without a cloud request.
        alerts.register(type: alert, ruuviTag: sensor)
    }

    func cleanUp() {
        alerts.remove(type: alert, ruuviTag: sensor)
        syncState.setLatestCloudMeasurementDate(nil, for: mac)
        syncState.setSyncDate(previousSyncDate)
        syncState.setCloudMeasurementSyncDate(previousCloudMeasurementSyncDate)
    }

    func setCloud(measurementAge: TimeInterval?, syncAge: TimeInterval) {
        syncState.setLatestCloudMeasurementDate(
            measurementAge.map { Date().addingTimeInterval(-$0) }, for: mac
        )
        syncState.setCloudMeasurementSyncDate(Date().addingTimeInterval(-syncAge))
    }

    func setCloudBeforeFirstSync(legacySyncAge: TimeInterval) {
        syncState.setLatestCloudMeasurementDate(nil, for: mac)
        syncState.setCloudMeasurementSyncDate(nil)
        syncState.setSyncDate(Date().addingTimeInterval(-legacySyncAge))
    }

    func load() {
        coordinator.sensorDataService(
            coordinator.services.data, didUpdateSnapshots: [snapshot], withAnimation: false
        )
    }

    func process() {
        coordinator.services.alert.triggerAlertsIfNeeded(for: snapshot)
    }

    func record(source: RuuviTagSensorRecordSource, age: TimeInterval) -> RuuviTagSensorRecord {
        RuuviTagSensorRecordStruct(
            luid: nil, date: Date().addingTimeInterval(-age), source: source,
            macId: mac, rssi: nil, version: 5, temperature: nil, humidity: nil, pressure: nil,
            acceleration: nil, voltage: nil, movementCounter: nil,
            measurementSequenceNumber: nil, txPower: nil, pm1: nil, pm25: nil,
            pm4: nil, pm10: nil, co2: nil, voc: nil, nox: nil, luminance: nil,
            dbaInstant: nil, dbaAvg: nil, dbaPeak: nil,
            temperatureOffset: 0, humidityOffset: 0, pressureOffset: 0
        )
    }

    func settle() async {
        try? await Task.sleep(nanoseconds: 350_000_000)
    }
}

private final class CloudConnectionTestPushNotifications: RuuviCorePN {
    var pnTokenData: Data?
    var fcmToken: String?
    var fcmTokenId: Int?
    var fcmTokenAccount: String?
    var fcmTokenLanguage: String?
    var fcmTokenSound: String?
    var fcmTokenLastRefreshed: Date?

    func registerForRemoteNotifications() {}

    func getRemoteNotificationsAuthorizationStatus(completion: @escaping (PNAuthorizationStatus) -> Void) {
        completion(.denied)
    }
}
