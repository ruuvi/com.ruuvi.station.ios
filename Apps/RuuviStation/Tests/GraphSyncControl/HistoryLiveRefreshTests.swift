import Foundation
import XCTest
import RuuviCloud

// The hostless loader fixture has no app diagnostics, sensor services or live account.
enum GraphInteractionDiagnostics { static func record(_ message: String) {} }

@MainActor
final class HistoryLiveRefreshTests: XCTestCase {
    func testForegroundRefreshOnlyRequestsNewTailEvenAfterCacheEviction() async throws {
        var now = Date()
        let source = LiveRefreshSource()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var downloads = 0
        var firstCompleted = false
        let loader = PaginatedCloudGraphLoader(
            load: { await source.load($0) }, scope: { "synthetic-live" },
            cache: CloudHistoryPageCache(directory: root, maximumBytes: 0),
            callbacks: .init(
                changed: { _, _ in },
                progress: { if $0 != nil { downloads += 1 } else if downloads > 0 { firstCompleted = true } },
                failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 730 * 24, metrics: [.temperature], decode: { _, _ in [.temperature: 20] })
        for _ in 0..<100 {
            if firstCompleted { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let original = try XCTUnwrap(loader.viewport)
        XCTAssertTrue(original.isLoaded(original.timeline.range))
        let starts = downloads
        // The foreground sensor observer republishes unchanged metadata. It must
        // not restart a complete history stream or invalidate its refresh timer.
        await source.reset()
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 730 * 24, metrics: [.temperature], decode: { _, _ in [.temperature: 20] })
        try await Task.sleep(nanoseconds: 100_000_000)
        let repeatedStart = await source.requests
        XCTAssertTrue(repeatedStart.isEmpty)
        XCTAssertEqual(downloads, starts)
        var previousUntil = original.timeline.until
        for _ in 0..<3 {
            await source.reset()
            now = now.addingTimeInterval(61)
            loader.refresh(silent: true)
            for _ in 0..<100 {
                if loader.viewport?.timeline.until == Int64(now.timeIntervalSince1970) { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let requests = await source.requests
            XCTAssertFalse(requests.isEmpty)
            XCTAssertTrue(requests.allSatisfy { $0.since >= previousUntil - CloudHistoryStream.Refresh.liveOverlap && $0.until <= Int64(now.timeIntervalSince1970) })
            let updated = try XCTUnwrap(loader.viewport)
            XCTAssertEqual(updated.timeline.until, Int64(now.timeIntervalSince1970))
            XCTAssertTrue(updated.overview.samples(.temperature).contains { $0.timestamp <= previousUntil })
            XCTAssertTrue(updated.overview.samples(.temperature).contains { $0.timestamp > previousUntil })
            XCTAssertLessThanOrEqual(updated.overview.samples(.temperature).count, 400)
            XCTAssertTrue(updated.overview.history?.statisticsPartial == true)
            XCTAssertEqual(downloads, starts)
            previousUntil = updated.timeline.until
        }
    }
}

private actor LiveRefreshSource {
    var requests: [CloudHistoryPageQuery] = []
    func reset() { requests = [] }
    func load(_ query: CloudHistoryPageQuery) -> CloudHistoryPage {
        requests.append(query)
        let measurements = query.until > query.since ? [
            CloudHistoryPage.Reading(timestamp: query.until, data: "00", rssi: nil),
            CloudHistoryPage.Reading(timestamp: query.since, data: "00", rssi: nil)
        ] : [CloudHistoryPage.Reading(timestamp: query.until, data: "00", rssi: nil)]
        return CloudHistoryPage(sensor: query.sensor, measurements: measurements)
    }
}

extension HistoryLiveRefreshTests {
    func testThreeYearSensorNavigationAndRestartReuseArchiveThenOnlyRequestNewTail() async throws {
        var now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let duration: Int64 = 1096 * 86400
        let origin = Int64(now.timeIntervalSince1970) - duration
        let source = NavigationHistorySource(origin: origin)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var downloadStarts = 0
        func makeLoader() -> PaginatedCloudGraphLoader {
            PaginatedCloudGraphLoader(
                load: { await source.load($0) }, scope: { "synthetic-navigation" },
                cache: CloudHistoryPageCache(directory: root),
                callbacks: .init(
                    changed: { _, _ in }, progress: { if $0 != nil { downloadStarts += 1 } },
                    failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }), clock: { now })
        }
        var loader = makeLoader()
        defer { loader.stop(clear: true) }
        func open(_ sensor: String, immediate: Bool = false) async throws {
            let began = ProcessInfo.processInfo.systemUptime
            loader.start(sensor: sensor, hours: 1096 * 24, metrics: [.temperature], decode: { _, _ in [.temperature: 20] })
            if immediate {
                XCTAssertFalse(loader.viewport?.overview.samples(.temperature).isEmpty ?? true)
                print("Synthetic three-year first plotted state from memory: \((ProcessInfo.processInfo.systemUptime - began) * 1000)ms")
            }
            for _ in 0..<1500 {
                if let viewport = loader.viewport, !viewport.historyLoading, viewport.overview.history?.counts[.temperature] != nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let viewport = try XCTUnwrap(loader.viewport)
            XCTAssertFalse(viewport.historyLoading)
            XCTAssertEqual(viewport.overview.history?.counts[.temperature], Int(duration / 900 + 1))
        }
        try await open("AA:BB:CC:DD:EE:01")
        try await open("AA:BB:CC:DD:EE:02")
        await source.reset()
        let initialStarts = downloadStarts
        let began = ProcessInfo.processInfo.systemUptime
        try await open("AA:BB:CC:DD:EE:01", immediate: true)
        let warm = await source.requests
        XCTAssertTrue(warm.isEmpty)
        XCTAssertEqual(downloadStarts, initialStarts)
        print("Synthetic three-year A/B/A archive reopen: \((ProcessInfo.processInfo.systemUptime - began) * 1000)ms; readings=\(duration / 900 + 1); HTTP=0")
        loader.stop(clear: true); loader = makeLoader()
        try await open("AA:BB:CC:DD:EE:01")
        let restarted = await source.requests
        XCTAssertTrue(restarted.isEmpty)
        loader.stop(clear: true)
        let synced = Int64(now.timeIntervalSince1970)
        now = now.addingTimeInterval(2 * 86400) // Old dense pages must survive becoming historical.
        try await open("AA:BB:CC:DD:EE:01")
        let delta = await source.requests
        XCTAssertFalse(delta.isEmpty)
        XCTAssertTrue(delta.allSatisfy { $0.since > synced })
        loader.stop(clear: true); await source.reset()
        try await open("AA:BB:CC:DD:EE:01")
        let repeated = await source.requests
        XCTAssertTrue(repeated.isEmpty)
        var exported = 0
        let until = Int64(now.timeIntervalSince1970)
        try await CloudHistoryPageReader.read(query: .init(sensors: ["AA:BB:CC:DD:EE:01"], since: until - duration, until: until),
            scope: "synthetic-navigation", cache: .init(directory: root), now: now, refresh: .init(now: now),
            load: { await source.load($0) }, consume: { page, _ in exported += page.measurements.count })
        XCTAssertEqual(exported, Int(duration / 900 + 1))
        let exportRequests = await source.requests
        XCTAssertTrue(exportRequests.isEmpty)
    }
}

private actor NavigationHistorySource {
    let origin: Int64
    let spacing: Int64
    var requests: [CloudHistoryPageQuery] = []
    init(origin: Int64, spacing: Int64 = 900) { self.origin = origin; self.spacing = spacing }
    func reset() { requests = [] }
    func load(_ query: CloudHistoryPageQuery) async -> CloudHistoryPage {
        requests.append(query)
        try? await Task.sleep(nanoseconds: 2_000_000)
        let last = origin + (query.until - origin) / spacing * spacing
        let rows = stride(from: last, through: query.since, by: -Int(spacing)).prefix(1500).map {
            CloudHistoryPage.Reading(timestamp: $0, data: "00", rssi: nil)
        }
        return CloudHistoryPage(sensor: query.sensor, measurements: Array(rows))
    }
}


extension HistoryLiveRefreshTests {
    func testTenDayMemoryAndDiskPreviewAppearBeforeRawReplayAndStayUntilReady() async throws {
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let source = NavigationHistorySource(origin: Int64(now.timeIntervalSince1970) - 10 * 86400, spacing: 60)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var gate: HistoryPreviewGate?
        var cache = CloudHistoryPageCache(directory: root)
        var emitted: [CloudGraphViewport] = []
        func makeLoader() -> PaginatedCloudGraphLoader {
            PaginatedCloudGraphLoader(
                load: { await source.load($0) }, scope: { "preview-synthetic" }, cache: cache,
                callbacks: .init(
                    changed: { viewport, _ in emitted.append(viewport) }, progress: { _ in },
                    failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }), clock: { now })
        }
        var loader = makeLoader()
        defer { loader.stop(clear: true) }
        func start(_ sensor: String, revision: String = "v1") {
            loader.start(sensor: sensor, hours: 240, metrics: [.temperature], revision: revision,
                local: { _, _ in
                    if let gate { try await gate.wait() }
                    return CloudHistoryLocalMerger.Page(readings: [], next: nil)
                }, decode: { row, _ in [.temperature: Double(row.timestamp % 50)] })
        }
        func finish() async throws {
            for _ in 0..<1000 {
                if loader.viewport?.historyLoading == false { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("History did not complete")
        }
        start("AA:BB:CC:DD:EE:01"); try await finish()
        let expected = try XCTUnwrap(loader.viewport?.overview)
        XCTAssertEqual(expected.history?.counts[.temperature], 14_401)
        start("AA:BB:CC:DD:EE:02"); try await finish()
        await source.reset(); gate = HistoryPreviewGate(); emitted.removeAll()
        let began = ProcessInfo.processInfo.systemUptime
        start("AA:BB:CC:DD:EE:01")
        let warm = (ProcessInfo.processInfo.systemUptime - began) * 1000
        XCTAssertEqual(loader.viewport?.overview.samples(.temperature).map(\.value), expected.samples(.temperature).map(\.value))
        XCTAssertTrue(loader.viewport?.overview.history?.statisticsPartial == true)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(emitted.allSatisfy { $0.overview.samples(.temperature).count == expected.samples(.temperature).count })
        var requests = await source.requests
        XCTAssertTrue(requests.isEmpty)
        await gate?.release(); try await finish(); loader.stop(clear: true)
        cache = CloudHistoryPageCache(directory: root); loader = makeLoader()
        gate = HistoryPreviewGate(); emitted.removeAll()
        let coldStart = ProcessInfo.processInfo.systemUptime
        start("AA:BB:CC:DD:EE:01")
        for _ in 0..<500 {
            if loader.viewport?.overview.samples(.temperature).isEmpty == false { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let cold = (ProcessInfo.processInfo.systemUptime - coldStart) * 1000
        XCTAssertEqual(loader.viewport?.overview.samples(.temperature).map(\.value), expected.samples(.temperature).map(\.value))
        XCTAssertTrue(loader.viewport?.historyLoading == true)
        let released = await gate?.released
        XCTAssertFalse(released ?? true)
        requests = await source.requests; XCTAssertTrue(requests.isEmpty)
        await gate?.release(); try await finish()
        XCTAssertEqual(loader.viewport?.overview.history?.totals[.temperature]?.mean, expected.history?.totals[.temperature]?.mean)
        print("Synthetic ten-day first plotted state: memory=\(warm)ms disk=\(cold)ms; readings=14401; raw replay blocked")
        gate = HistoryPreviewGate()
        start("AA:BB:CC:DD:EE:01", revision: "changed-calibration")
        XCTAssertTrue(loader.viewport?.overview.samples(.temperature).isEmpty ?? false)
        await gate?.release(); try await finish()
    }
}

private actor HistoryPreviewGate {
    private(set) var released = false
    func release() { released = true }
    func wait() async throws {
        while !released { try await Task.sleep(nanoseconds: 10_000_000) }
    }
}

extension HistoryLiveRefreshTests {
    func testSyncReplaysNewLocalReadingsWithoutReloadingCachedCloudHistory() async throws {
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let end = Int64(now.timeIntervalSince1970)
        let source = LiveRefreshSource()
        let local = SyncedHistoryRecords()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(
            load: { await source.load($0) }, scope: { "sync" }, cache: .init(directory: root),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { error, _ in XCTFail("Unexpected \(error)") },
                isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        func start() {
            loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature],
                         local: { range, _ in await local.page(in: range) }, decode: { _, _ in [.temperature: 20] })
        }
        start()
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        await source.reset()
        await local.add(at: end - 10, value: 99)
        start()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(loader.viewport?.overview.samples(.temperature).contains { $0.value == 99 } ?? true,
                       "Passive metadata updates must keep the completed graph and timer")
        loader.refreshAfterSync()
        await waitForSyncRefresh { loader.viewport?.overview.samples(.temperature).contains { $0.value == 99 } == true }
        XCTAssertEqual(loader.viewport?.overview.history?.counts[.temperature], 3)
        var requests = await source.requests
        XCTAssertTrue(requests.isEmpty, "New Bluetooth rows must merge with the existing cloud archive")

        loader.move(to: Double(end - 120)...Double(end))
        await waitForSyncRefresh { loader.viewport?.detail != nil && loader.viewport?.historyLoading == false }
        let visible = loader.viewport?.visible
        loader.setInteraction(active: true)
        await local.add(at: end - 20, value: 88)
        loader.refreshAfterSync()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(loader.viewport?.detail?.samples(.temperature).contains { $0.value == 88 } ?? true)
        loader.setInteraction(active: false)
        await waitForSyncRefresh { loader.viewport?.detail?.samples(.temperature).contains { $0.value == 88 } == true }
        XCTAssertEqual(loader.viewport?.visible, visible, "Sync must preserve the zoomed window")
        requests = await source.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testExplicitSyncRechecksTheRecentHourWithoutWaitingForTheMinuteTimer() async throws {
        var now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let source = LiveRefreshSource()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(
            load: { await source.load($0) }, scope: { "sync" }, cache: .init(directory: root),
            callbacks: .init(
                changed: { _, _ in }, progress: { _ in }, failed: { error, _ in XCTFail("Unexpected \(error)") },
                isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature],
                     decode: { _, _ in [.temperature: 20] })
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        let previousUntil = try XCTUnwrap(loader.viewport?.timeline.until)
        await source.reset()
        now = now.addingTimeInterval(5)
        loader.refreshAfterSync()
        await waitForSyncRefresh {
            loader.viewport?.timeline.until == Int64(now.timeIntervalSince1970)
                && loader.viewport?.historyLoading == false
        }
        let requests = await source.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.since, previousUntil - 3600 + 5)
        XCTAssertEqual(requests.first?.until, previousUntil + 5)
    }

    private func waitForSyncRefresh(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("History sync refresh did not settle", file: file, line: line)
    }
}

private actor SyncedHistoryRecords {
    private var values: [Int64: Double] = [:]
    func add(at timestamp: Int64, value: Double) { values[timestamp] = value }
    func page(in range: ClosedRange<Int64>) -> CloudHistoryLocalMerger.Page {
        .init(readings: values.keys.filter { range.contains($0) }.sorted(by: >).map {
            ($0, [.temperature: values[$0]!])
        }, next: nil)
    }
}


extension HistoryLiveRefreshTests {
    func testEnablingAMetricRebuildsItsValuesFromSavedReadings() async throws {
        let source = LiveRefreshSource()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(load: { await source.load($0) }, scope: { "metrics" },
            cache: .init(directory: root), callbacks: .init(changed: { _, _ in }, progress: { _ in },
                failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }),
            clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature], selected: 100...200,
                     decode: { _, _ in [.temperature: 20] })
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        loader.move(to: 140...180)
        await waitForSyncRefresh { loader.viewport?.pending == nil }
        await source.reset()
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 1, metrics: [.temperature, .humidity], selected: 100...200,
                     decode: { _, _ in [.temperature: 20, .humidity: 50] })
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        XCTAssertEqual(loader.viewport?.visible, .init(since: 140, until: 180), "Changing metrics must preserve the zoom")
        loader.move(to: 100...200)
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        XCTAssertEqual(loader.viewport?.overview.samples(.humidity).map(\.value), [50, 50])
        let requests = await source.requests
        XCTAssertTrue(requests.isEmpty, "Adding a metric should reuse raw archived readings")
    }

    func testMinuteRefreshFindsLateUploadsWithoutDownloadingTheWholeHistory() async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let end = Int64(now.timeIntervalSince1970)
        let source = DelayedUploadHistorySource(times: [end - 60])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = PaginatedCloudGraphLoader(load: { await source.load($0) }, scope: { "late-upload" },
            cache: .init(directory: root), callbacks: .init(changed: { _, _ in }, progress: { _ in },
                failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 240, metrics: [.temperature], decode: { _, _ in [.temperature: 20] })
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        await source.append(end - 30)
        now = now.addingTimeInterval(61)
        loader.refresh(silent: true)
        await waitForSyncRefresh { loader.viewport?.timeline.until == end + 61 }
        XCTAssertTrue(loader.viewport?.overview.samples(.temperature).contains { $0.timestamp == end - 30 } == true)
        let requests = await source.requests
        XCTAssertFalse(requests.isEmpty)
        XCTAssertTrue(requests.allSatisfy { $0.since >= end - 300 }, "Only the unsettled recent tail should be checked")
    }
}

private actor DelayedUploadHistorySource {
    var times: [Int64]
    var requests: [CloudHistoryPageQuery] = []
    init(times: [Int64]) { self.times = times }
    func append(_ time: Int64) { times.append(time); requests.removeAll() }
    func load(_ query: CloudHistoryPageQuery) -> CloudHistoryPage {
        requests.append(query)
        return .init(sensor: query.sensor, measurements: times.filter { query.since...query.until ~= $0 }
            .sorted(by: >).map { .init(timestamp: $0, data: "00", rssi: nil) })
    }
}


extension HistoryLiveRefreshTests {
    func testReturningToCompleteDetailCancelsPendingPanAndRestoresIdleState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = LiveRefreshSource()
        var publications = 0
        var progress: Double?
        let loader = PaginatedCloudGraphLoader(load: { await source.load($0) }, scope: { "return-detail" },
            cache: .init(directory: root), callbacks: .init(changed: { _, _ in publications += 1 },
                progress: { progress = $0 }, failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }),
            clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        defer { loader.stop(clear: true) }
        loader.start(sensor: "AA:BB:CC:DD:EE:FF", hours: 10 * 24, metrics: [.temperature],
            selected: 100...10000, decode: { _, _ in [.temperature: 20] })
        await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        loader.move(to: 500...2000)
        await waitForSyncRefresh { loader.viewport?.hasCompleteVisibleDetail == true }
        let ready = publications
        loader.move(to: 5000...6500)
        XCTAssertNotNil(loader.viewport?.pending)
        loader.move(to: 500...2000) // Return before the debounced replacement publishes.
        XCTAssertNil(loader.viewport?.pending)
        XCTAssertTrue(loader.viewport?.hasCompleteVisibleDetail == true)
        XCTAssertFalse(loader.viewport?.historyLoading ?? true)
        XCTAssertNil(progress)
        XCTAssertGreaterThan(publications, ready, "The retained complete graph must publish its restored idle state")
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(loader.viewport?.visible, .init(since: 500, until: 2000))
    }

    func testQuickSensorReturnReusesRecentHourButOlderReturnRevalidatesIt() async throws {
        var now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let end = Int64(now.timeIntervalSince1970) - 600
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = LiveRefreshSource()
        let loader = PaginatedCloudGraphLoader(load: { await source.load($0) }, scope: { "reopening" },
            cache: .init(directory: root), callbacks: .init(changed: { _, _ in }, progress: { _ in },
                failed: { error, _ in XCTFail("Unexpected \(error)") }, isVisible: { true }), clock: { now })
        defer { loader.stop(clear: true) }
        func open(_ sensor: String) async {
            loader.start(sensor: sensor, hours: 1, metrics: [.temperature], selected: (end - 1800)...end,
                decode: { _, _ in [.temperature: 20] })
            await waitForSyncRefresh { loader.viewport?.historyLoading == false }
        }
        await open("AA:BB:CC:DD:EE:01")
        await open("AA:BB:CC:DD:EE:02")
        await source.reset()
        await open("AA:BB:CC:DD:EE:01")
        let quick = await source.requests
        XCTAssertTrue(quick.isEmpty)
        now = now.addingTimeInterval(61)
        await open("AA:BB:CC:DD:EE:02")
        await source.reset()
        await open("AA:BB:CC:DD:EE:01")
        let aged = await source.requests
        XCTAssertFalse(aged.isEmpty, "Late gateway uploads must still be found")
        XCTAssertTrue(aged.allSatisfy { $0.since >= Int64(now.timeIntervalSince1970) - 3600 })
    }
}
