import Foundation
import os
import RuuviCloud

/// Owns UI state only. GET, BLE decoding, cache I/O and summaries run off the main thread.
final class PaginatedCloudGraphLoader {
    private let load: CloudHistoryStream.Load
    private let scope: () -> String?
    private let changed: (CloudGraphViewport, Bool) -> Void
    private let progress: (Double?) -> Void
    private let failed: (Error, Bool) -> Void
    private let isVisible: () -> Bool
    private let cache: CloudHistoryPageCache
    private var query: CloudGraphQuery?
    private var decode: CloudHistoryStream.Decode?
    private var local: CloudHistoryLocalMerger.Load?
    private var currentScope: String?
    private var decoderRevision = ""
    private var generation = UUID()
    private var overviewTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var contextTask: Task<Void, Never>?
    private var contextID = UUID()
    private var contextNetwork = false
    private var contextWindow: CloudGraphViewport.Window?
    private var timer: Timer?
    private var interactionActive = false
    private var refreshAfterInteraction = false
    private var latestRange: ClosedRange<Double>?
    private var pendingDisplay = false
    private var overviewComplete = false
    private var detailComplete = false
    private let clock: () -> Date
    private var retryNotBefore = Date.distantPast
    private var refreshPolicy = CloudHistoryStream.Refresh()
    private var previewKey: String?
    private var holdingPreview = false
    private var selected: ClosedRange<Int64>?
    private(set) var viewport: CloudGraphViewport?

    init(
        load: @escaping CloudHistoryStream.Load, scope: @escaping () -> String?,
        cache: CloudHistoryPageCache = .shared, callbacks: Callbacks, clock: @escaping () -> Date = Date.init
    ) {
        self.clock = clock
        self.load = load
        self.scope = scope
        self.cache = cache
        changed = callbacks.changed
        progress = callbacks.progress
        failed = callbacks.failed
        isVisible = callbacks.isVisible
    }
    deinit { contextTask?.cancel(); overviewTask?.cancel(); detailTask?.cancel(); timer?.invalidate() }

    func stop(clear: Bool = false) {
        if let query { CloudHistoryDiagnostics.shared.graph(.stopped, query: query) }
        generation = UUID()
        contextID = UUID(); contextTask?.cancel(); contextTask = nil; contextWindow = nil
        overviewTask?.cancel(); overviewTask = nil
        detailTask?.cancel(); detailTask = nil
        timer?.invalidate(); timer = nil
        interactionActive = false; refreshAfterInteraction = false; pendingDisplay = false; latestRange = nil
        refreshPolicy = CloudHistoryStream.Refresh()
        progress(nil)
        if clear { previewKey = nil; holdingPreview = false; viewport = nil; query = nil; currentScope = nil; overviewComplete = false; detailComplete = false }
    }

    func start(sensor: String, hours: Int, metrics: [CloudGraphMetricName], revision: String = "",
               selected: ClosedRange<Int64>? = nil,
               local: CloudHistoryLocalMerger.Load? = nil, decode: @escaping CloudHistoryStream.Decode) {
        guard let scope = scope() else { stop(clear: true); failed(CloudGraphError.unauthorized, true); return }
        let metrics = Set(metrics).sorted { $0.rawValue < $1.rawValue }
        self.decode = decode
        self.local = local
        if let query, query.sensors == [sensor], self.selected == selected,
           (selected != nil || query.until - query.since == Int64(hours) * 3600),
           query.metrics == metrics, decoderRevision == revision, currentScope == scope, viewport != nil {
            if overviewTask == nil && detailTask == nil && timer?.isValid != true { refresh(silent: overviewComplete) }
            return
        }
        // Metric changes reuse the current drawing and zoom while raw
        // archived readings are decoded again. Changing sensor or duration still resets.
        let retained: CloudGraphViewport?
        if let query, query.sensors == [sensor], self.selected == selected, currentScope == scope,
           decoderRevision == revision, selected != nil || query.until - query.since == Int64(hours) * 3600 {
            retained = viewport
        } else { retained = nil }
        stop(clear: true)
        self.selected = selected
        refreshPolicy = .reopening(now: clock())
        decoderRevision = revision
        currentScope = scope
        let until = retained?.timeline.until ?? Int64(clock().timeIntervalSince1970)
        do {
            let query = try CloudGraphQuery(sensors: [sensor], since: selected?.lowerBound ?? max(0, until - Int64(hours) * 3600),
                                            until: selected?.upperBound ?? until, metrics: metrics)
            self.query = query
            CloudHistoryDiagnostics.shared.graph(selected == nil ? .openedRolling : .openedCustom, query: query)
            let selection = selected.map { "fixed:\($0.lowerBound):\($0.upperBound)" } ?? "rolling:\(hours)"
            let key = "plot-v1|\(revision)|\(metrics.map(\.rawValue).joined(separator: ","))|\(selection)"
            previewKey = key
            let saved = cache.previews.peek(scope: scope, key: key, query: query) ?? retained?.overview
            holdingPreview = saved != nil
            var viewport = CloudGraphViewport(overview: saved ?? CloudHistorySummary(query: query).series)
            viewport.historyLoading = true
            self.viewport = viewport
            // Returning to a sensor paints its ready plot synchronously, before file or network work.
            progress(nil)
            if let retained, retained.isZoomed {
                move(to: retained.visible.range)
                if let viewport = self.viewport { changed(viewport, true) }
            } else {
                changed(viewport, false)
                fetchOverview()
            }
        } catch { handle(error) }
    }

    func refresh(silent: Bool = false, reportFailure: Bool = true) {
        let silent = silent && (viewport?.isZoomed == true ? detailComplete : overviewComplete)
        guard !interactionActive else { scheduleRefresh(); return }
        if let viewport, viewport.isZoomed { move(to: viewport.visible.range, force: true, silent: silent, reportFailure: reportFailure) }
        else { fetchOverview(silent: silent, reportFailure: reportFailure) }
    }

    /// Explicit sync must replay local rows even when the cloud archive is complete.
    /// Keep the current drawing/viewport while replacing only its prepared values.
    func refreshAfterSync() {
        guard !interactionActive else { refreshAfterInteraction = true; return }
        refreshAfterInteraction = false
        generation = UUID()
        contextID = UUID(); contextTask?.cancel(); contextTask = nil; contextWindow = nil
        overviewTask?.cancel(); overviewTask = nil
        detailTask?.cancel(); detailTask = nil
        timer?.invalidate(); timer = nil
        holdingPreview = false; pendingDisplay = false
        refreshPolicy = .init(recentHours: 1, now: clock())
        if selected == nil, viewport?.isZoomed != true, let query {
            let now = Int64(clock().timeIntervalSince1970)
            if now > query.until {
                self.query = try? CloudGraphQuery(sensors: query.sensors,
                    since: max(0, now - (query.until - query.since)), until: now, metrics: query.metrics)
            }
        }
        overviewComplete = false; detailComplete = false
        viewport?.invalidatePreparedContexts()
        refresh()
    }

    func setInteraction(active: Bool) {
        guard interactionActive != active else { return }
        interactionActive = active
        if active && contextNetwork { contextID = UUID(); contextTask?.cancel(); contextTask = nil; contextWindow = nil }
        // Keep the page producer and its progress alive. Only a changed horizontal
        // window invalidates a request; vertical scrolling does not restart it.
        if !active {
            if refreshAfterInteraction { refreshAfterSync(); return }
            if let range = latestRange {
                move(to: range, force: viewport?.pending != nil && detailTask == nil)
            } else if !overviewComplete { fetchOverview() }
            if pendingDisplay, let viewport { pendingDisplay = false; changed(viewport, true) }
            if overviewTask == nil, detailTask == nil, timer?.isValid != true { scheduleRefresh() }
            if detailTask == nil, detailComplete { prepareContext(network: true) }
        }
    }

    func clear() -> Task<Void, Error> {
        let scope = currentScope
        let sensor = query?.sensors.first
        let overview = overviewTask
        let detail = detailTask
        let context = contextTask
        stop(clear: true)
        let cache = cache
        return Task {
            await overview?.value
            await detail?.value
            await context?.value
            if let scope, let sensor { try await cache.remove(scope: scope, sensor: sensor) }
        }
    }

    func move(to range: ClosedRange<Double>, force: Bool = false, silent: Bool = false, reportFailure: Bool = true) {
        latestRange = range
        guard var viewport else { return }
        let previous = viewport.pending
        let wasZoomed = viewport.isZoomed
        let request = viewport.move(to: range, force: force)
        self.viewport = viewport
        if previous != viewport.pending {
            detailTask?.cancel(); detailTask = nil
            if contextNetwork { contextID = UUID(); contextTask?.cancel(); contextTask = nil; contextWindow = nil }
        }
        if !viewport.isZoomed {
            contextID = UUID(); contextTask?.cancel(); contextTask = nil; contextWindow = nil
            if overviewComplete {
                // A cancelled detail request must not leave the retained overview
                // looking unfinished or make a later metadata update restart it.
                viewport.historyLoading = false
                viewport.historyFailed = false
                self.viewport = viewport
            }
            if wasZoomed {
                if interactionActive { pendingDisplay = true } else { changed(viewport, true) }
            }
            // The complete overview remains in memory even if raw cache pages
            // were evicted. Reaching the zoom-out limit is not a refresh.
            if overviewComplete {
                progress(nil)
                if timer?.isValid != true { scheduleRefresh() }
            } else if !interactionActive { fetchOverview() }
            return
        }
        overviewTask?.cancel(); overviewTask = nil
        if viewport.hasCompleteVisibleDetail {
            if previous != nil || !detailComplete { restoreCompletedDetail(viewport) }
            return
        }
        prepareContext()
        guard !interactionActive, let request, let query else { return }
        do {
            let detail = try CloudGraphQuery(sensors: query.sensors, since: request.window.since,
                                            until: request.window.until, metrics: query.metrics)
            if !silent { detailComplete = false }
            detailTask = run(detail, request: request, silent: silent, reportFailure: reportFailure)
        } catch { handle(error) }
    }

    private func fetchOverview(silent: Bool = false, reportFailure: Bool = true) {
        guard overviewTask == nil, var query, !interactionActive else { return }
        let now = Int64(clock().timeIntervalSince1970)
        if selected == nil, overviewComplete, viewport?.isZoomed != true, now - query.until >= 60,
           let refreshed = try? CloudGraphQuery(sensors: query.sensors,
               since: now - (query.until - query.since), until: now, metrics: query.metrics) {
            query = refreshed
            self.query = refreshed
        }
        if !silent { overviewComplete = false; viewport?.historyLoading = true }
        overviewTask = run(query, request: nil, silent: silent, reportFailure: reportFailure)
    }

    private func run(_ query: CloudGraphQuery, request: CloudGraphViewport.Request?, silent: Bool = false, reportFailure: Bool = true) -> Task<Void, Never> {
        let generation = generation
        let scope = currentScope
        let decode = decode
        let previousSeries = request == nil ? viewport?.overview : viewport?.detail
        var policy = refreshPolicy
        if silent, let previousSeries {
            policy = .tail(after: previousSeries.until, now: clock())
        }
        return Task { @MainActor [weak self] in
            guard let self, let scope, let decode else { return }
            do {
                if request != nil { try await Task.sleep(nanoseconds: 200_000_000) }
                let delay = max(0, self.retryNotBefore.timeIntervalSinceNow)
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                try Task.checkCancellation()
                guard self.scope() == scope else { throw CloudGraphError.unauthorized }
                if !silent { self.progress(nil) }
                if silent {
                    CloudHistoryDiagnostics.shared.graph(.refresh, query: query)
                } else {
                    CloudHistoryDiagnostics.shared.graph(request == nil ? .overview : .detail, query: query)
                }
                let began = ProcessInfo.processInfo.systemUptime
                let stream = CloudHistoryStream.snapshots(
                    query: query, scope: scope,
                    options: .init(
                        cache: self.cache, now: self.clock(),
                        decoderKey: self.decoderRevision + "|"
                            + query.metrics.map(\.rawValue).sorted().joined(separator: ","), refresh: policy,
                        local: self.local, previewKey: request == nil ? self.previewKey : nil),
                    load: CloudHistoryStream.scopedLoad(
                        scope: scope,
                                                             currentScope: self.scope, load: self.load), decode: decode)
                for try await update in stream {
                    try Task.checkCancellation()
                    guard generation == self.generation else { return }
                    guard self.scope() == scope else { throw CloudGraphError.unauthorized }
                    guard self.apply(update, request: request, previous: previousSeries, silent: silent) else { return }
                    if update.complete {
                        CloudHistoryDiagnostics.shared.graph(.completed, query: query, progress: update)
                    }
                    let plotted = query.metrics.map { update.series.samples($0).count }.max() ?? 0
                    GraphInteractionDiagnostics.record("raw_history pages=\(update.networkPages) cached=\(update.cachedPages)"
                        + " readings=\(update.readings) points=\(plotted) complete=\(update.complete)"
                        + " elapsed_ms=\((ProcessInfo.processInfo.systemUptime - began) * 1000)")
                }
                // Cancellation can end the sequence without throwing. An old
                // task must not clear the replacement task or schedule a refresh.
                try Task.checkCancellation()
                guard generation == self.generation else { return }
                if request == nil { self.overviewTask = nil } else { self.detailTask = nil }
                self.scheduleRefresh()
                if request != nil { self.prepareContext(network: true) }
            } catch {
                guard generation == self.generation, !Task.isCancelled else { return }
                if let request { self.viewport?.fail(request); self.detailTask = nil }
                else { self.overviewTask = nil }
                self.viewport?.historyFailed = true
                self.viewport?.historyLoading = false
                if self.interactionActive { self.pendingDisplay = true }
                else if let viewport = self.viewport { self.changed(viewport, true) }
                self.handle(error, reportFailure: reportFailure && !silent)
            }
        }
    }

    private func apply(_ update: CloudHistoryProgress, request: CloudGraphViewport.Request?,
                       previous: CloudGraphSeries?, silent: Bool) -> Bool {
        if silent && !update.complete { return true }
        if request == nil {
            if update.preview {
                if holdingPreview {
                    progress(update.downloading ? update.completedFraction : nil)
                    return true
                }
                holdingPreview = true
            } else if holdingPreview && !update.complete {
                progress(update.downloading ? update.completedFraction : nil)
                return true
            }
            if update.complete { holdingPreview = false }
        }
        let series = silent ? previous.map { update.series.preservingLoadedHistory($0) } ?? update.series : update.series
        if let request {
            if !update.complete, series.loadedRanges?.isEmpty == true {
                // A request-start notification has no replacement data yet.
                viewport?.historyLoading = true
                progress(update.downloading ? update.completedFraction : nil)
                return true
            }
            // Publish loaded detail ranges progressively. The viewport retains
            // overview data elsewhere, and gestures still defer chart replacement below.
            guard viewport?.accept(series, for: request, complete: update.complete) == true else { return false }
            detailComplete = update.complete
        } else {
            if viewport?.timeline.since == series.since && viewport?.timeline.until == series.until {
                viewport?.replaceOverview(series)
            } else {
                viewport = CloudGraphViewport(overview: series)
                latestRange = Double(series.since)...Double(series.until)
            }
            overviewComplete = update.complete
        }
        viewport?.historyLoading = !update.complete
        progress(update.downloading ? update.completedFraction : nil)
        if interactionActive { pendingDisplay = true }
        else if let viewport { changed(viewport, true) }
        return true
    }

    private func handle(_ error: Error, reportFailure: Bool = true) {
        if let query { CloudHistoryDiagnostics.shared.graph(.failed, query: query) }
        var lostAccess = false
        var retry: TimeInterval? = 60
        if let error = error as? CloudGraphError {
            switch error {
            case .unauthorized: lostAccess = true
            case .http(let status, let delay):
                Logger(subsystem: "com.ruuvi.station", category: "CloudHistory").error("History request failed: HTTP \(status, privacy: .public); automatic=\(!reportFailure, privacy: .public)")
                lostAccess = status == 401 || status == 403
                if [408, 429, 500, 502, 503, 504].contains(status) {
                    let suppliedDelay = delay.flatMap { $0.isFinite ? $0 : nil } ?? 60
                    // A pathological header must not overflow Task.sleep conversion
                    // or keep a graph task alive indefinitely. Do not retry it early.
                    retry = suppliedDelay > 86400 ? nil : max(60, suppliedDelay)
                    if let retry { retryNotBefore = Date().addingTimeInterval(retry) }
                } else { retry = nil }
            case .invalid, .unavailable: retry = nil
            }
        }
        progress(nil)
        if lostAccess {
            if let scope = currentScope, let sensor = query?.sensors.first {
                let cache = cache
                Task { try? await cache.remove(scope: scope, sensor: sensor) }
            }
            stop(clear: true)
        } else if let retry { scheduleRefresh(after: retry) }
        if reportFailure || lostAccess { failed(error, lostAccess) }
    }


}

private extension PaginatedCloudGraphLoader {
    func restoreCompletedDetail(_ retained: CloudGraphViewport) {
        var viewport = retained
        detailComplete = true
        viewport.historyLoading = false
        viewport.historyFailed = false
        self.viewport = viewport
        progress(nil)
        if interactionActive { pendingDisplay = true } else { changed(viewport, true) }
        if timer?.isValid != true { scheduleRefresh() }
        prepareContext(network: !interactionActive)
    }


    func scheduleRefresh(after seconds: TimeInterval = 60) {
        timer?.invalidate()
        if let selected, selected.upperBound < Int64(Date().timeIntervalSince1970) - 300 { return }
        // Historical detail is only refreshed when revisited.
        if let viewport, viewport.isZoomed, viewport.visible.until < Int64(Date().timeIntervalSince1970) - 300 { return }
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, self.isVisible() else { return }
            if self.overviewComplete {
                let now = Date()
                self.refreshPolicy = CloudHistoryStream.Refresh(now: now)
            }
            self.refresh(silent: self.overviewComplete, reportFailure: false)
        }
    }

    /// At most one screen on each side, capped at one day per side. Cache
    /// preparation can update drawing vertices during a gesture without changing
    /// the viewport or Y scale. Network look-ahead always follows visible detail.
    func prepareContext(network: Bool = false) {
        guard let viewport, viewport.isZoomed, let query, let scope = currentScope, let decode else { return }
        if network && (interactionActive || !detailComplete || detailTask != nil ||
            viewport.detail?.since != viewport.visible.since || viewport.detail?.until != viewport.visible.until ||
            viewport.detail?.history?.samples.values.contains(where: { !$0.isEmpty }) != true) { return }
        let visible = viewport.visible
        let margin = min(86400, visible.until - visible.since + 1)
        let window = CloudGraphViewport.Window(since: max(viewport.timeline.since, visible.since - margin),
                                              until: min(viewport.timeline.until, visible.until + margin))
        if viewport.contexts.contains(where: { item in
            var ranges = CloudHistoryRanges()
            for range in item.loadedRanges ?? [] { ranges.insert(range) }
            return item.until - item.since <= (window.until - window.since) * 2 &&
                item.since <= window.since && item.until >= window.until && ranges.missing(in: window.since...window.until).isEmpty
        }) { return }
        if contextTask != nil {
            if !network || (contextNetwork && contextWindow == window) { return }
            contextTask?.cancel()
        }
        guard let contextQuery = try? CloudGraphQuery(sensors: query.sensors, since: window.since, until: window.until, metrics: query.metrics) else { return }
        contextID = UUID(); let id = contextID
        contextWindow = window; contextNetwork = network
        let generation = generation
        var policy = CloudHistoryStream.Refresh()
        policy.cacheOnly = !network; policy.renderPoints = 1200
        contextTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.contextID == id { self.contextTask = nil } }
            do {
                if !network { try await Task.sleep(nanoseconds: 80_000_000) }
                if network { CloudHistoryDiagnostics.shared.graph(.prefetch, query: contextQuery) }
                let stream = CloudHistoryStream.snapshots(
                    query: contextQuery, scope: scope,
                    options: .init(
                        cache: self.cache, now: self.clock(),
                        decoderKey: self.decoderRevision + "|"
                            + query.metrics.map(\.rawValue).sorted().joined(separator: ","), refresh: policy,
                        local: self.local),
                    load: CloudHistoryStream.scopedLoad(scope: scope, currentScope: self.scope, load: self.load),
                    decode: decode)
                for try await update in stream {
                    try Task.checkCancellation()
                    guard self.generation == generation, self.contextID == id, self.scope() == scope else { return }
                    guard update.complete, self.viewport?.isZoomed == true,
                          update.series.history?.samples.values.contains(where: { !$0.isEmpty }) == true else { continue }
                    self.viewport?.retainContext(update.series)
                    if let viewport = self.viewport { self.changed(viewport, true) }
                }
            } catch {
                guard !Task.isCancelled, self.generation == generation, self.contextID == id else { return }
                // Access revocation still clears history; ordinary speculative failures stay silent.
                if let error = error as? CloudGraphError {
                    switch error {
                    case .unauthorized, .http(401, _), .http(403, _):
                        self.handle(error, reportFailure: false)
                    default: break
                    }
                }
            }
        }
    }

}

extension PaginatedCloudGraphLoader {
    struct Callbacks {
        let changed: (CloudGraphViewport, Bool) -> Void
        let progress: (Double?) -> Void
        let failed: (Error, Bool) -> Void
        let isVisible: () -> Bool
    }
}
